// Copyright (c) 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
// fd-opt/src/unthread.rs: bounded rounds and structure-guided commit/rollback.
module ir

pub struct ControlRecoveryStats implements IClone {
pub mut:
	redirected int
	conflicts  int
	dropped    int
	refused    int
	merged     int
	rounds     int
	split      int
	reverted   bool
	copies     []ValueCopy
}

struct ControlScore {
	gotos   int
	labels  int
	printed int
}

fn (score ControlScore) better_than(other ControlScore) bool {
	if score.gotos != other.gotos { return score.gotos < other.gotos }
	if score.labels != other.labels { return score.labels < other.labels }
	return score.printed < other.printed
}

fn control_score(f &Function, tree &RegionTree) ControlScore {
	mut labels := 0
	mut printed := 0
	for label in tree.labels { if label { labels++ } }
	for block in f.blocks {
		for id in block.instructions { if f.insts[id].op !in [.nop, .phi] { printed++ } }
		if block.term.kind !in [.unreachable, .jump] { printed++ }
	}
	for node in tree.nodes {
		if !node.copy { continue }
		for id in f.blocks[node.block].instructions {
			if f.insts[id].op !in [.nop, .phi] { printed++ }
		}
		if f.blocks[node.block].term.kind != .jump { printed++ }
	}
	mut gotos := 0
	for transfer in tree.transfers {
		if transfer.kind == .goto_node || (transfer.kind in [.break_node, .continue_node] && transfer.target >= 0 && tree.labels[transfer.target]) {
			gotos++
		}
	}
	return ControlScore{gotos, labels, printed}
}

fn recovery_rounds(mut f Function, rounds int, focus &[]bool, mut log ControlUndo, mut stats ControlRecoveryStats) {
	for _ in 0 .. rounds {
		redirected := redirect_skipped_tests(mut f, focus, mut log, mut stats)
		merged := merge_duplicated_tests(mut f, focus, mut log)
		stats.redirected += redirected
		stats.merged += merged
		stats.rounds++
		if redirected == 0 && merged == 0 { break }
	}
}

// recover_control_flow directly applies the proven reverse-threading and test
// factoring transformations; useful to inspect and validate the CFG pass alone.
pub fn recover_control_flow(mut f Function) !ControlRecoveryStats {
	if f.form == .registers { build_ssa(mut f)! }
	verify(f)!
	mut log := control_checkpoint(f)
	mut stats := ControlRecoveryStats{}
	focus := []bool{}
	recovery_rounds(mut f, 8, &focus, mut log, mut stats)
	verify(f) or {
		log.rollback(mut f)
		return err
	}
	return stats
}

fn crossed_joins(f &Function, tree &RegionTree) []int {
	mut entered := []bool{len: f.blocks.len}
	for edge, transfer in tree.transfers {
		if transfer.kind == .goto_node || (transfer.kind in [.break_node, .continue_node] && transfer.target >= 0 && tree.labels[transfer.target]) {
			target := edge_target(f, edge)
			if target >= 0 { entered[target] = true }
		}
	}
	mut joins := []int{}
	for block, data in f.blocks {
		if data.term.kind != .jump { continue }
		transfer := tree.transfers[block * 2]
		is_goto := transfer.kind == .goto_node || (transfer.kind in [.break_node, .continue_node] && transfer.target >= 0 && tree.labels[transfer.target])
		skipped := tree.labels[data.term.target] && !is_goto
		if skipped || entered[block] { joins << block }
	}
	return joins
}

// prepare_structure runs the fd-opt control-recovery phases against the actual
// region builder. A transaction is kept only if its goto/label/printed-size tuple
// improves, and no formerly reachable block can become unreachable.
pub fn prepare_structure(mut f Function) !ControlRecoveryStats {
	if f.form == .registers { build_ssa(mut f)! }
	verify(f)!
	if f.form == .unthreaded { return ControlRecoveryStats{} }
	mut tree := regions(f)!
	mut best := control_score(f, &tree)
	before_cfg := control_flow(f)
	mut stats := ControlRecoveryStats{}
	mut log := control_checkpoint(f)
	if best.gotos == 0 {
		focus := []bool{}
		stats.merged = merge_duplicated_tests(mut f, &focus, mut log)
	} else {
		focus := tree.labels.clone()
		recovery_rounds(mut f, 1, &focus, mut log, mut stats)
	}
	if stats.merged > 0 || stats.redirected > 0 {
		mut valid := true
		verify(f) or { valid = false }
		if valid {
			candidate := regions(f) or {
				log.rollback(mut f)
				return err
			}
			score := control_score(f, &candidate)
			if score.better_than(best) {
				tree = candidate
				best = score
			} else {
				valid = false
			}
		}
		if !valid {
			log.rollback(mut f)
			stats.merged = 0
			stats.redirected = 0
			stats.reverted = true
		}
	}
	if best.gotos > 0 {
		mut budget := live_instruction_count(f) / 4
		for _ in 0 .. 2 {
			joins := crossed_joins(f, &tree)
			mut trial := control_checkpoint(f)
			mut remaining := budget
			mut copied := 0
			mut pairs := []ValueCopy{}
			for block in joins {
				count, next_budget := split_join(mut f, block, remaining, mut trial, mut pairs)
				copied += count
				remaining = next_budget
			}
			if copied == 0 { break }
			mut valid := true
			verify(f) or { valid = false }
			if valid {
				candidate := regions(f) or {
					trial.rollback(mut f)
					log.rollback(mut f)
					return err
				}
				score := control_score(f, &candidate)
				if score.better_than(best) {
					tree = candidate
					best = score
				} else {
					valid = false
				}
			}
			if !valid {
				trial.rollback(mut f)
				break
			}
			log.absorb(&trial)
			stats.split += copied
			stats.copies << pairs
			budget = remaining
		}
	}
	after_cfg := control_flow(f)
	for block in before_cfg.order {
		if after_cfg.rank[block] < 0 {
			log.rollback(mut f)
			return error('control recovery lost reachable block ${block}')
		}
	}
	verify(f) or {
		log.rollback(mut f)
		return err
	}
	return stats
}
