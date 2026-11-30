// Copyright (c) 2026 Dimitri Fourny and contributors. SPDX-License-Identifier: MIT
// fd-structure/src/resolve.rs: lexical transfer classification is independent
// of placement. A bad layout can add a goto, but cannot discard a CFG edge.
module ir

struct RegionScope {
	node            int
	break_target    int = -1
	continue_target int = -1
	is_loop         bool
}

fn resolve_regions(f &Function, mut tree RegionTree) ! {
	mut scopes := []RegionScope{}
	resolve_region_body(f, tree.root, -1, 0, mut scopes, mut tree)!
	resolve_region_body(f, tree.unreachable, -1, 0, mut scopes, mut tree)!
	region_loop_forms(f, mut tree)
}

fn classify_region_transfer(f &Function, edge int, continuation int, scopes &[]RegionScope, mut tree RegionTree) {
	target := region_edge_target(f, edge)
	mut result := RegionTransfer{ kind: .goto_node, target: target }
	if target == continuation {
		result.kind = .next
	} else {
		for i := scopes.len - 1; i >= 0; i-- {
			scope := scopes[i]
			if target == scope.break_target {
				result.kind = .break_node
				result.scope = scope.node
				if i != scopes.len - 1 { tree.labels[target] = true }
				break
			}
			if scope.is_loop && target == scope.continue_target {
				result.kind = .continue_node
				result.scope = scope.node
				mut nearest := -1
				for j := scopes.len - 1; j >= 0; j-- {
					if scopes[j].is_loop {
						nearest = j
						break
					}
				}
				if i != nearest { tree.labels[target] = true }
				break
			}
		}
		if result.kind == .goto_node { tree.labels[target] = true }
	}
	tree.transfers[edge] = result
}

fn resolve_region_body(f &Function, first int, after int, depth int, mut scopes []RegionScope, mut tree RegionTree) ! {
	if depth > 514 { return error('region tree exceeds recursion bound') }
	mut at := first
	mut visits := 0
	for at >= 0 {
		if at >= tree.nodes.len || visits > tree.nodes.len {
			return error('invalid or cyclic region list')
		}
		visits++
		node := tree.nodes[at]
		continuation := if node.next >= 0 { tree.entry(node.next) } else { after }
		match node.kind {
			.block {
				if f.blocks[node.block].term.kind == .jump {
					classify_region_transfer(f, node.block * 2, continuation, &scopes, mut tree)
				}
			}
			.if_node {
				mut exits := []ConditionExit{}
				condition_exits(&tree, node.condition, ConditionExit{ kind: 0 }, ConditionExit{ kind: 1 }, mut exits)
				for exit in exits {
					if exit.kind == 2 {
						tree.transfers[exit.edge] = RegionTransfer{ kind: .operand, target: exit.block }
					} else {
						body := if exit.kind == 0 { node.then_body } else { node.else_body }
						follow := if body >= 0 { tree.entry(body) } else { continuation }
						classify_region_transfer(f, exit.edge, follow, &scopes, mut tree)
					}
				}
				resolve_region_body(f, node.then_body, continuation, depth + 1, mut scopes, mut tree)!
				resolve_region_body(f, node.else_body, continuation, depth + 1, mut scopes, mut tree)!
			}
			.loop_node {
				header := tree.loops[node.loop_index].header
				scopes << RegionScope{ node: at, break_target: continuation, continue_target: header, is_loop: true }
				resolve_region_body(f, node.body, header, depth + 1, mut scopes, mut tree)!
				scopes.pop()
			}
			.switch_node {
				for i in node.first_test .. node.first_test + node.num_tests - 1 {
					test := tree.switch_tests[i]
					tree.transfers[test.next_edge] = RegionTransfer{ kind: .operand, target: tree.switch_tests[i + 1].block }
				}
				scopes << RegionScope{ node: at, break_target: continuation }
				for i in node.first_case .. node.first_case + node.num_cases {
					body := tree.cases[i].body
					falls := tree.cases[i].falls_through && i + 1 < node.first_case + node.num_cases
					case_after := if falls {
						tree.entry(tree.cases[i + 1].body)
					} else {
						continuation
					}
					for edge in tree.cases[i].edges {
						follow := if body >= 0 { tree.entry(body) } else { case_after }
						classify_region_transfer(f, edge, follow, &scopes, mut tree)
					}
					resolve_region_body(f, body, case_after, depth + 1, mut scopes, mut tree)!
				}
				scopes.pop()
			}
		}
		at = node.next
	}
}

fn region_condition_transfers(tree &RegionTree, condition int) (RegionTransfer, RegionTransfer) {
	mut exits := []ConditionExit{}
	condition_exits(tree, condition, ConditionExit{ kind: 0 }, ConditionExit{ kind: 1 }, mut exits)
	mut left := RegionTransfer{}
	mut right := RegionTransfer{}
	for exit in exits {
		if exit.kind == 0 {
			value := tree.transfers[exit.edge]
			if left.kind != .unset && left != value { return RegionTransfer{}, RegionTransfer{} }
			left = value
		} else if exit.kind == 1 {
			value := tree.transfers[exit.edge]
			if right.kind != .unset && right != value { return RegionTransfer{}, RegionTransfer{} }
			right = value
		}
	}
	return left, right
}

fn region_loop_forms(f &Function, mut tree RegionTree) {
	for i in 0 .. tree.loops.len {
		info := tree.loops[i]
		body := tree.nodes[info.node].body
		if body < 0 { continue }
		first := tree.nodes[body]
		if first.kind == .if_node && first.block == info.header && while_condition_safe(f, info.header) {
			left, right := region_condition_transfers(&tree, first.condition)
			left_leaves := left.kind == .break_node && left.scope == info.node
			right_leaves := right.kind == .break_node && right.scope == info.node
			if (left_leaves && right.kind == .next) || (right_leaves && left.kind == .next) {
				tree.loops[i].form = .while_loop
			}
		}
		tail := region_last(&tree, body)
		last := tree.nodes[tail]
		if last.kind != .if_node { continue }
		mut all_back_from_tail := true
		for block in 0 .. f.blocks.len {
			for edge in region_edges(f, block) {
				if region_edge_target(f, edge) == info.header && block != last.block {
					// The edge entering the loop from outside is not a back edge.
					mut owner := block
					for tree.condition_owner[owner] >= 0 { owner = tree.condition_owner[owner] }
					if owner == last.block { continue }
					mut ancestor := tree.block_node[owner]
					for ancestor >= 0 && ancestor != info.node {
						ancestor = tree.nodes[ancestor].parent
					}
					if ancestor == info.node { all_back_from_tail = false }
				}
			}
		}
		if !all_back_from_tail { continue }
		left, right := region_condition_transfers(&tree, last.condition)
		left_repeats := left.target == info.header && left.kind in [.next, .continue_node]
		right_repeats := right.target == info.header && right.kind in [.next, .continue_node]
		left_leaves := left.kind == .break_node && left.scope == info.node
		right_leaves := right.kind == .break_node && right.scope == info.node
		if tree.loops[i].form == .endless && ((left_repeats && right_leaves) || (right_repeats && left_leaves)) {
			tree.loops[i].form = .do_while
		}
	}
}

fn while_condition_safe(f &Function, block int) bool {
	// Comma assignments remain in the loop header, so body uses are safe.
	// Short-circuit absorption needs the stricter nonescaping block check.
	for id in f.blocks[block].instructions {
		op := f.insts[id].op
		if op == .nop { continue }
		if !op.has_value() || op == .phi || (op !in [.copy_in, .get_reg, .load] && (!op.is_pure() || op.may_trap())) {
			return false
		}
	}
	return true
}
