// Copyright (c) 2026 Dimitri Fourny and contributors. SPDX-License-Identifier: MIT
// Switch grouping and case fallthrough from fd-structure/build.rs. The V
// lifter expresses jump tables as guarded equality edges; recognize that same
// switch relation without assuming the table's contents are immutable.
module ir

fn region_switch_test(f &Function, block int) ?SwitchTest {
	term := f.blocks[block].term
	if term.kind != .branch { return none }
	id := f.resolve_value(term.cond)
	inst := f.insts[id]
	if inst.op !in [.eq, .ne] { return none }
	left := f.resolve_value(inst.a)
	right := f.resolve_value(inst.b)
	mut selector := left
	mut constant := right
	if f.insts[left].op == .constant && f.insts[right].op != .constant {
		selector = right
		constant = left
	}
	if f.insts[constant].op != .constant || f.insts[selector].op == .constant { return none }
	return SwitchTest{ block: block, selector: selector, value: f.insts[constant].imm & width_mask(f.insts[selector].bits), case_edge: block * 2 + int(inst.op == .ne), next_edge: block * 2 + int(inst.op == .eq) }
}

fn region_same_selector(f &Function, a int, b int) bool {
	if a == b { return true }
	left := f.insts[a]
	right := f.insts[b]
	return left.op == .get_reg && right.op == .get_reg && left.reg == right.reg && left.bits == right.bits
}

fn region_switch_chain(f &Function, cfg &Cfg, build &RegionBuild, tree &RegionTree, head int) []SwitchTest {
	mut result := []SwitchTest{}
	first := region_switch_test(f, head) or { return result }
	mut test := first
	mut used := map[u64]bool{}
	for result.len < 4096 {
		// A compound condition already owns its absorbed branch blocks. Replacing
		// just its head with a switch test would orphan those blocks and their
		// edges. Keep it as the switch's default continuation instead.
		condition := build.conditions[test.block].condition
		if condition >= 0 && tree.conditions[condition].kind != .leaf { break }
		if test.value in used { break }
		used[test.value] = true
		result << test
		next := region_edge_target(f, test.next_edge)
		if next == head || cfg.rank[next] <= cfg.rank[test.block] || build.claimed[next] || tree.condition_owner[next] >= 0 || !build.pure_conditions[next] || cfg.predecessors[next].len != 1 {
			break
		}
		mut safe := true
		for id in f.blocks[next].instructions {
			inst := f.insts[id]
			if inst.op == .load || inst.op == .phi || inst.op.may_trap() { safe = false }
		}
		if !safe { break }
		candidate := region_switch_test(f, next) or { break }
		if !region_same_selector(f, first.selector, candidate.selector) { break }
		test = candidate
	}
	if result.len < 3 { return []SwitchTest{} }
	return result
}

fn build_region_switch(f &Function, cfg &Cfg, forest &LoopForest, options &RegionOptions, tests &[]SwitchTest, stop int, scope_loop int, parent int, depth int, mut build RegionBuild, mut tree RegionTree) int {
	head := tests[0].block
	first_test := tree.switch_tests.len
	tree.switch_tests << *tests
	first_case := tree.cases.len
	mut groups := map[int]int{}
	for test in *tests {
		target := region_edge_target(f, test.case_edge)
		if index := groups[target] {
			tree.cases[index].values << test.value
			tree.cases[index].edges << test.case_edge
		} else {
			groups[target] = tree.cases.len
			tree.cases << RegionCase{ values: [test.value], edges: [test.case_edge], target: target }
		}
		build.claimed[test.block] = true
		if test.block != head { tree.condition_owner[test.block] = head }
	}
	last := tests[tests.len - 1]
	default_target := region_edge_target(f, last.next_edge)
	if index := groups[default_target] {
		tree.cases[index].is_default = true
		tree.cases[index].edges << last.next_edge
	} else {
		tree.cases << RegionCase{ edges: [last.next_edge], target: default_target, is_default: true }
	}
	count := tree.cases.len - first_case
	id := tree.append_node(TreeNode{ kind: .switch_node, block: head, switch_value: tests[0].selector, first_test: first_test, num_tests: tests.len, first_case: first_case, num_cases: count, parent: parent })
	mut join := build.postdom[head]
	if join == head || (scope_loop >= 0 && join >= 0 && !forest.contains(scope_loop, join)) {
		join = stop
	}
	for i in first_case .. first_case + count {
		target := tree.cases[i].target
		if target == join || target == stop || build.claimed[target] || (scope_loop >= 0 && !forest.contains(scope_loop, target)) {
			continue
		}
		if !cfg.dominates(head, target) { continue }
		if depth >= options.max_depth { continue }
		// Keep a case's continuation out of its body when it is another case.
		mut case_stop := join
		if i + 1 < first_case + count {
			next := tree.cases[i + 1].target
			if f.blocks[target].term.kind == .jump && f.blocks[target].term.target == next {
				case_stop = next
				tree.cases[i].falls_through = true
			}
		}
		body := region_build_body(f, cfg, forest, options, target, case_stop, scope_loop, id, depth + 1, false, mut build, mut tree)
		tree.cases[i].body = body
	}
	return id
}
