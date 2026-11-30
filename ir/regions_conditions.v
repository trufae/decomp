// Copyright (c) 2026 Dimitri Fourny and contributors. SPDX-License-Identifier: MIT
// fd-structure/src/purity.rs and build.rs::merge_conditions/absorb.
module ir

pub fn condition_blocks(f &Function) []bool {
	mut home := []int{len: f.insts.len, init: -1}
	for bid, block in f.blocks {
		for id in block.instructions { home[id] = bid }
	}
	mut pure := []bool{len: f.blocks.len}
	mut escaped := []bool{len: f.blocks.len}
	for bid, block in f.blocks {
		mut candidate := block.term.kind == .branch
		for id in block.instructions {
			inst := f.insts[id]
			candidate = candidate && inst.op != .phi && (inst.op in [.nop, .get_reg, .load] || (inst.op.is_pure() && !inst.op.may_trap()))
			for value in f.value_operands(id) {
				if value >= 0 && home[value] >= 0 && home[value] != bid {
					escaped[home[value]] = true
				}
			}
		}
		for value in [block.term.cond, block.term.value] {
			if value >= 0 && home[value] >= 0 && home[value] != bid { escaped[home[value]] = true }
		}
		if block.term.kind == .tail_call && block.term.site >= 0 && block.term.site < f.calls.len {
			for value in f.calls[block.term.site].args {
				if value >= 0 && home[value] >= 0 && home[value] != bid {
					escaped[home[value]] = true
				}
			}
		}
		pure[bid] = candidate
	}
	for bid in 0 .. pure.len { pure[bid] = pure[bid] && !escaped[bid] }
	return pure
}

fn merge_region_conditions(f &Function, cfg &Cfg, options &RegionOptions, mut build RegionBuild, mut tree RegionTree) {
	for position := cfg.order.len - 1; position >= 0; position-- {
		block := cfg.order[position]
		term := f.blocks[block].term
		if term.kind != .branch { continue }
		leaf := tree.append_condition(ConditionNode{ kind: .leaf, block: block })
		mut state := ConditionState{ condition: leaf, left: term.target, right: term.other }
		if options.short_circuit {
			for {
				mut merged := false
				for side in 0 .. 2 {
					operand := if side == 0 { state.left } else { state.right }
					shared := if side == 0 { state.right } else { state.left }
					count := if side == 0 { state.left_count } else { state.right_count }
					mut incoming := 0
					for predecessor in cfg.predecessors[operand] {
						for edge in region_edges(f, predecessor) {
							if region_edge_target(f, edge) == operand { incoming++ }
						}
					}
					if operand == shared || operand == block || cfg.rank[operand] <= cfg.rank[block] || tree.condition_owner[operand] >= 0 || !build.pure_conditions[operand] || incoming != count {
						continue
					}
					inner := build.conditions[operand]
					if inner.condition < 0 || inner.left == inner.right { continue }
					to_shared := if inner.left == shared {
						0
					} else if inner.right == shared {
						1
					} else {
						-1
					}
					if to_shared < 0 { continue }
					onward := 1 - to_shared
					negated := if side == 0 { onward == 1 } else { to_shared == 1 }
					wrap := negated && tree.conditions[inner.condition].kind in [
						.and_node,
						.or_node,
					]
					inner_depth := inner.depth + int(wrap)
					depth := if state.depth > inner_depth {
						state.depth + 1
					} else {
						inner_depth + 1
					}
					if depth > 24 { continue }
					second := if negated {
						tree.negate_condition(inner.condition)
					} else {
						inner.condition
					}
					state.condition = tree.append_condition(ConditionNode{
						kind:  if side == 0 {
							ConditionKind.and_node
						} else {
							ConditionKind.or_node
						}
						left:  state.condition
						right: second
					})
					state.depth = depth
					if side == 0 {
						state.left = if onward == 0 { inner.left } else { inner.right }
						state.left_count = if onward == 0 {
							inner.left_count
						} else {
							inner.right_count
						}
						state.right_count += if to_shared == 0 {
							inner.left_count
						} else {
							inner.right_count
						}
					} else {
						state.right = if onward == 0 { inner.left } else { inner.right }
						state.right_count = if onward == 0 {
							inner.left_count
						} else {
							inner.right_count
						}
						state.left_count += if to_shared == 0 {
							inner.left_count
						} else {
							inner.right_count
						}
					}
					tree.condition_owner[operand] = block
					merged = true
					break
				}
				if !merged { break }
			}
		}
		build.conditions[block] = state
	}
}

// Each leaf retains both machine edges. Compound conditions merely classify
// those edges as another operand, the true arm, or the false arm.
struct ConditionExit {
	edge int
	// 0 true, 1 false, 2 next condition operand.
	kind  int
	block int = -1
}

fn (tree &RegionTree) condition_head(condition int) int {
	mut at := condition
	for _ in 0 .. 25 {
		if at < 0 || at >= tree.conditions.len { return -1 }
		node := tree.conditions[at]
		if node.kind == .leaf { return node.block }
		at = node.left
	}
	return -1
}

fn condition_exits(tree &RegionTree, condition int, true_exit ConditionExit, false_exit ConditionExit, mut out []ConditionExit) {
	node := tree.conditions[condition]
	match node.kind {
		.leaf {
			left := if node.negated { false_exit } else { true_exit }
			right := if node.negated { true_exit } else { false_exit }
			out << ConditionExit{ ...left, edge: node.block * 2 }
			out << ConditionExit{ ...right, edge: node.block * 2 + 1 }
		}
		.not_node { condition_exits(tree, node.left, false_exit, true_exit, mut out) }
		.and_node {
			condition_exits(tree, node.left, ConditionExit{ kind: 2, block: tree.condition_head(node.right) }, false_exit, mut out)
			condition_exits(tree, node.right, true_exit, false_exit, mut out)
		}
		.or_node {
			condition_exits(tree, node.left, true_exit, ConditionExit{ kind: 2, block: tree.condition_head(node.right) }, mut out)
			condition_exits(tree, node.right, true_exit, false_exit, mut out)
		}
	}
}
