// Copyright (c) 2026 Dimitri Fourny and contributors. SPDX-License-Identifier: MIT
// fd-structure placement: natural loops, compound tests, bounded tail copies,
// dominator-owned arms, and deferred regions. Transfers are resolved from the
// completed tree, independently of the layout heuristics.
module ir

pub fn regions(f &Function) !RegionTree {
	return regions_with(f, &RegionOptions{})
}

pub fn regions_with(f &Function, options &RegionOptions) !RegionTree {
	verify(f)!
	if options.max_depth < 0 || options.max_depth > 512 || options.max_blocks < 0 {
		return error('invalid region limits')
	}
	mut tree := RegionTree{
		transfers:       []RegionTransfer{len: f.blocks.len * 2}
		labels:          []bool{len: f.blocks.len}
		block_node:      []int{len: f.blocks.len, init: -1}
		condition_owner: []int{len: f.blocks.len, init: -1}
		max_depth:       options.max_depth
	}
	build_region_tree(f, options, mut tree)!
	return tree
}

fn build_region_tree(f &Function, options &RegionOptions, mut tree RegionTree) ! {
	cfg := control_flow(f)
	forest := loop_forest(f, &cfg)
	mut build := RegionBuild{
		claimed:         []bool{len: f.blocks.len}
		conditions:      []ConditionState{len: f.blocks.len}
		pure_conditions: condition_blocks(f)
		postdom:         region_postdominators(f, &cfg)
		loop_follows:    []int{len: forest.loops.len, init: -1}
		copyable:        []bool{len: f.blocks.len}
		copy_cost:       []int{len: f.blocks.len}
		copy_budget:     cfg.order.len
		edge_counts:     []int{len: f.blocks.len}
	}
	for block in cfg.order {
		for edge in region_edges(f, block) {
			target := region_edge_target(f, edge)
			if !cfg.dominates(target, block) { build.edge_counts[target]++ }
		}
	}
	tree.flat = cfg.order.len > options.max_blocks || options.max_depth == 0
	if !tree.flat {
		merge_region_conditions(f, &cfg, options, mut build, mut tree)
		if options.tail_copies { region_find_tails(f, &cfg, mut build) }
		for i in 0 .. forest.loops.len {
			build.loop_follows[i] = region_loop_follow(f, &cfg, &forest, &build, i)
		}
	}
	mut last := -1
	for block in cfg.order {
		if build.claimed[block] || tree.condition_owner[block] >= 0 { continue }
		first := region_build_body(f, &cfg, &forest, options, block, -1, -1, -1, 0, false, mut build, mut tree)
		if first < 0 { continue }
		if tree.root < 0 { tree.root = first } else { tree.nodes[last].next = first }
		last = region_last(&tree, first)
	}
	// Unreachable blocks retain their own flat list, including unreachable loops.
	last = -1
	for block in 0 .. f.blocks.len {
		if cfg.rank[block] >= 0 { continue }
		id := region_flat_node(f, block, -1, false, mut build, mut tree)
		if tree.unreachable < 0 { tree.unreachable = id } else { tree.nodes[last].next = id }
		last = id
	}
	resolve_regions(f, mut tree)!
	verify_regions(f, &tree)!
}

fn region_last(tree &RegionTree, first int) int {
	mut at := first
	for at >= 0 && tree.nodes[at].next >= 0 { at = tree.nodes[at].next }
	return at
}

fn region_flat_node(f &Function, block int, parent int, copied bool, mut build RegionBuild, mut tree RegionTree) int {
	if f.blocks[block].term.kind == .branch {
		mut cond := build.conditions[block].condition
		if cond < 0 {
			cond = tree.append_condition(ConditionNode{ kind: .leaf, block: block })
			build.conditions[block] = ConditionState{ condition: cond, left: f.blocks[block].term.target, right: f.blocks[block].term.other }
		}
		return tree.append_node(TreeNode{ kind: .if_node, block: block, condition: cond, parent: parent, copy: copied })
	}
	return tree.append_node(TreeNode{ kind: .block, block: block, parent: parent, copy: copied })
}

fn region_build_body(f &Function, cfg &Cfg, forest &LoopForest, options &RegionOptions, start int, stop int, scope_loop int, parent int, depth int, copying bool, mut build RegionBuild, mut tree RegionTree) int {
	mut block := start
	mut first := -1
	mut last := -1
	for block >= 0 && block != stop {
		if build.claimed[block] && !copying { break }
		if tree.condition_owner[block] >= 0 { break }
		if scope_loop >= 0 && !forest.contains(scope_loop, block) { break }
		if depth > options.max_depth { break }
		loop_id := forest.headed_by(block)
		if !tree.flat && loop_id >= 0 && loop_id != scope_loop && depth < options.max_depth {
			index := tree.loops.len
			id := tree.append_node(TreeNode{ kind: .loop_node, loop_index: index, parent: parent })
			tree.loops << RegionLoop{ node: id, header: block, continue_target: block, forest_loop: loop_id }
			if first < 0 { first = id } else { tree.nodes[last].next = id }
			last = id
			follow := build.loop_follows[loop_id]
			body := region_build_body(f, cfg, forest, options, block, follow, loop_id, id, depth + 1, false, mut build, mut tree)
			tree.nodes[id].body = body
			// Place every unclaimed member inside the loop, even when no single
			// branch owns it. This retains irreducible subregions as labelled nodes.
			mut tail := region_last(&tree, body)
			for member in forest.members(loop_id) {
				if build.claimed[member] || tree.condition_owner[member] >= 0 { continue }
				extra := region_build_body(f, cfg, forest, options, member, follow, loop_id, id, depth + 1, false, mut build, mut tree)
				if extra >= 0 {
					if tail >= 0 {
						tree.nodes[tail].next = extra
					} else {
						tree.nodes[id].body = extra
					}
					tail = region_last(&tree, extra)
				}
			}
			block = follow
			continue
		}
		if !tree.flat && !copying {
			tests := region_switch_chain(f, cfg, &build, &tree, block)
			if tests.len > 0 {
				id := build_region_switch(f, cfg, forest, options, &tests, stop, scope_loop, parent, depth, mut build, mut tree)
				if first < 0 { first = id } else { tree.nodes[last].next = id }
				last = id
				join := build.postdom[block]
				if join < 0 || join == stop || build.claimed[join] || !cfg.dominates(block, join) {
					break
				}
				block = join
				continue
			}
		}
		copied := copying && build.claimed[block]
		build.claimed[block] = true
		id := region_flat_node(f, block, parent, copied, mut build, mut tree)
		if first < 0 { first = id } else { tree.nodes[last].next = id }
		last = id
		term := f.blocks[block].term
		if tree.flat { break }
		if term.kind == .branch {
			state := build.conditions[block]
			mut join := build.postdom[block]
			if join == block || (scope_loop >= 0 && join >= 0 && !forest.contains(scope_loop, join)) {
				join = stop
			}
			if stop >= 0 && (join < 0 || !cfg.dominates(block, join)) { join = stop }
			for side in 0 .. 2 {
				target := if side == 0 { state.left } else { state.right }
				count := if side == 0 { state.left_count } else { state.right_count }
				if target == join || target == block || target == stop { continue }
				if scope_loop >= 0 && !forest.contains(scope_loop, target) { continue }
				owned := !build.claimed[target] && cfg.dominates(block, target) && build.edge_counts[target] == count
				copy := options.tail_copies && build.copyable[target] && build.copy_budget >= build.copy_cost[target]
				if !owned && !copy { continue }
				if depth >= options.max_depth { continue }
				if copy && !owned { build.copy_budget -= build.copy_cost[target] }
				body := region_build_body(f, cfg, forest, options, target, join, scope_loop, id, depth + 1, copying || (copy && !owned), mut build, mut tree)
				if side == 0 {
					tree.nodes[id].then_body = body
				} else {
					tree.nodes[id].else_body = body
				}
			}
			if join < 0 || join == stop || build.claimed[join] || !cfg.dominates(block, join) {
				break
			}
			block = join
		} else if term.kind == .jump {
			target := term.target
			if target == block || target == stop || (build.claimed[target] && !copying) || cfg.rank[target] <= cfg.rank[block] {
				break
			}
			if !copying && !cfg.dominates(block, target) { break }
			block = target
		} else {
			break
		}
	}
	return first
}

// Postdominators use the same Cooper-Harvey-Kennedy intersection as dominators,
// on the reversed graph with a synthetic exit. Non-terminating SCCs have none.
fn region_postdominators(f &Function, cfg &Cfg) []int {
	n := f.blocks.len
	mut reverse := cfg.predecessors.clone()
	mut exits := []int{}
	for block in cfg.order { if cfg.successors[block].len == 0 { exits << block } }
	reverse << exits.clone()
	mut visited := []bool{len: n + 1}
	mut cursor := []int{len: n + 1}
	mut stack := [n]
	mut order := []int{}
	visited[n] = true
	for stack.len > 0 {
		at := stack.last()
		if cursor[at] < reverse[at].len {
			next := reverse[at][cursor[at]]
			cursor[at]++
			if !visited[next] && cfg.rank[next] >= 0 {
				visited[next] = true
				stack << next
			}
		} else {
			order << stack.pop()
		}
	}
	order.reverse_in_place()
	mut rank := []int{len: n + 1, init: -1}
	for i, block in order { rank[block] = i }
	mut parent := []int{len: n + 1, init: -1}
	parent[n] = n
	mut changed := true
	for changed {
		changed = false
		for block in order {
			if block == n { continue }
			mut immediate := if cfg.successors[block].len == 0 { n } else { -1 }
			for successor in cfg.successors[block] {
				if parent[successor] < 0 { continue }
				immediate = if immediate < 0 {
					successor
				} else {
					intersect_dominators(immediate, successor, &rank, &parent)
				}
			}
			if parent[block] != immediate {
				parent[block] = immediate
				changed = true
			}
		}
	}
	mut result := []int{len: n, init: -1}
	for block in 0 .. n { if parent[block] < n { result[block] = parent[block] } }
	return result
}

fn region_find_tails(f &Function, cfg &Cfg, mut build RegionBuild) {
	mut effects := []int{len: f.blocks.len}
	mut instructions := []int{len: f.blocks.len}
	for position := cfg.order.len - 1; position >= 0; position-- {
		block := cfg.order[position]
		term := f.blocks[block].term
		mut count := 1
		mut effect := 0
		mut insts := 0
		if term.kind == .jump {
			next := term.target
			if cfg.rank[next] <= position || build.copy_cost[next] == 0 { continue }
			count += build.copy_cost[next]
			effect += effects[next]
			insts += instructions[next]
		} else if term.kind !in [.ret, .tail_call, .trap, .unreachable, .indirect_jump] {
			continue
		}
		for id in f.blocks[block].instructions {
			op := f.insts[id].op
			if op == .nop { continue }
			insts++
			if op != .load && (!op.is_pure() || op.may_trap()) { effect++ }
		}
		if count <= 6 && effect <= 1 && insts <= 40 {
			build.copy_cost[block] = count
			build.copyable[block] = true
			effects[block] = effect
			instructions[block] = insts
		}
	}
}

fn region_loop_follow(f &Function, cfg &Cfg, forest &LoopForest, build &RegionBuild, loop_id int) int {
	header := forest.loops[loop_id].header
	mut targets := map[int]int{}
	for edge in forest.exit_edges(f, loop_id) {
		target := region_edge_target(f, edge)
		if cfg.dominates(header, target) { targets[target]++ }
	}
	mut best := -1
	mut best_score := i64(-0x7fffffffffffffff)
	for target, incoming in targets {
		test_exit := f.blocks[header].term.kind == .branch && target in [
			build.conditions[header].left,
			build.conditions[header].right,
		]
		leads_on := cfg.successors[target].len > 0
		// Upstream's follow ordering: plain breaks, test exits, continuation,
		// then RPO position. Stable tie-breaking never depends on map order.
		score := i64(incoming) * 1000000000 + i64(int(test_exit)) * 1000000 + i64(int(leads_on)) * 100000 + i64(cfg.rank[target])
		if score > best_score || (score == best_score && target < best) {
			best = target
			best_score = score
		}
	}
	return best
}
