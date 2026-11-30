// Copyright (c) 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
// fd-opt/src/simplify/control.rs, adapted to predecessor-labelled phis.
module ir

fn prune_unreachable(mut f Function) bool {
	cfg := control_flow(f)
	mut changed := false
	for bid in 0 .. f.blocks.len {
		if cfg.rank[bid] >= 0 { continue }
		for id in f.blocks[bid].instructions {
			if f.insts[id].op != .nop {
				changed = true
				f.insts[id].op = .nop
			}
		}
		if f.blocks[bid].term.kind != .unreachable { changed = true }
		f.blocks[bid].term = Term{ kind: .unreachable }
		f.blocks[bid].register_out.clear()
	}
	for id in 0 .. f.insts.len {
		i := f.insts[id]
		if i.op != .phi { continue }
		pi := int(i.imm)
		block := f.phis[pi].block
		mut inputs := []PhiInput{}
		for input in f.phis[pi].inputs {
			if cfg.rank[input.pred] >= 0 && input.pred in cfg.predecessors[block] {
				inputs << input
			}
		}
		if inputs.len != f.phis[pi].inputs.len {
			changed = true
			f.phis[pi].inputs = inputs
		}
	}
	return changed
}

fn simplify_terminators(mut f Function) bool {
	mut changed := false
	for bid in 0 .. f.blocks.len {
		mut term := f.blocks[bid].term
		if term.kind != .branch { continue }
		term.cond = f.resolve_value(term.cond)
		if k := konst(f, term.cond) {
			term.target = if k & 1 != 0 { term.target } else { term.other }
			term.kind = .jump
			term.cond = -1
			term.other = -1
		} else if term.target == term.other {
			term.kind = .jump
			term.cond = -1
			term.other = -1
		} else if inverse := unary_source(f, term.cond, .bit_not) {
			term.cond = inverse
			old_target := term.target
			term.target = term.other
			term.other = old_target
		}
		if term != f.blocks[bid].term {
			f.blocks[bid].term = term
			changed = true
		}
	}
	return changed
}

fn simplify_traps(mut f Function) bool {
	mut changed := false
	for bid in 0 .. f.blocks.len {
		mut trapped := false
		for id in f.blocks[bid].instructions {
			if trapped {
				if f.insts[id].op != .nop { f.insts[id].op = .nop }
				continue
			}
			i := f.insts[id]
			if i.op != .trap_if { continue }
			k := konst(f, i.a) or { continue }
			changed = true
			f.insts[id].op = .nop
			if k & 1 != 0 {
				f.blocks[bid].term = Term{ kind: .trap, address: i.address, note: i.note }
				trapped = true
			}
		}
	}
	return changed
}

fn relabel_predecessor(mut f Function, old int, replacement int) {
	for id in 0 .. f.insts.len {
		i := f.insts[id]
		if i.op != .phi { continue }
		pi := int(i.imm)
		for j, input in f.phis[pi].inputs {
			if input.pred == old { f.phis[pi].inputs[j] = PhiInput{replacement, input.value} }
		}
	}
}

fn merge_linear_blocks(mut f Function) bool {
	cfg := control_flow(f)
	mut changed := false
	for block in cfg.order {
		for f.blocks[block].term.kind == .jump {
			next := f.blocks[block].term.target
			if next == block || next == f.entry || cfg.predecessors[next].len != 1 || f.blocks[next].term.kind == .unreachable {
				break
			}
			for id in f.blocks[next].instructions {
				i := f.insts[id]
				if i.op == .phi {
					inputs := &f.phis[int(i.imm)].inputs
					if inputs.len == 1 { f.insts[id] = as_copy(i, (*inputs)[0].value) }
				}
			}
			f.blocks[block].instructions << f.blocks[next].instructions
			f.blocks[next].instructions.clear()
			f.blocks[block].term = f.blocks[next].term
			f.blocks[next].term = Term{ kind: .unreachable }
			f.blocks[block].register_out = f.blocks[next].register_out.clone()
			f.blocks[next].register_out.clear()
			relabel_predecessor(mut f, next, block)
			changed = true
		}
	}
	return changed
}

fn skip_forwarders(mut f Function) bool {
	cfg := control_flow(f)
	mut changed := false
	for index := cfg.order.len - 1; index >= 0; index-- {
		block := cfg.order[index]
		term := f.blocks[block].term
		if block == f.entry || term.kind != .jump || term.target == block { continue }
		mut empty := true
		for id in f.blocks[block].instructions {
			if f.insts[id].op != .nop {
				empty = false
				break
			}
		}
		if !empty { continue }
		target := term.target
		for pred in cfg.predecessors[block] {
			mut valid := true
			for id in f.blocks[target].instructions {
				i := f.insts[id]
				if i.op != .phi { continue }
				mut incoming := -1
				mut existing := -1
				for input in f.phis[int(i.imm)].inputs {
					if input.pred == block { incoming = f.resolve_value(input.value) }
					if input.pred == pred { existing = f.resolve_value(input.value) }
				}
				if incoming < 0 || (existing >= 0 && existing != incoming) {
					valid = false
					break
				}
			}
			if !valid { continue }
			mut incoming_term := f.blocks[pred].term
			if incoming_term.target == block { incoming_term.target = target }
			if incoming_term.kind == .branch && incoming_term.other == block {
				incoming_term.other = target
			}
			f.blocks[pred].term = incoming_term
			for id in f.blocks[target].instructions {
				i := f.insts[id]
				if i.op != .phi { continue }
				pi := int(i.imm)
				mut value := -1
				mut exists := false
				for input in f.phis[pi].inputs {
					if input.pred == block { value = input.value }
					if input.pred == pred { exists = true }
				}
				if !exists { f.phis[pi].inputs << PhiInput{pred, value} }
			}
			changed = true
		}
	}
	return changed
}

fn simplify_control_flow(mut f Function) bool {
	mut changed := false
	for {
		mut round := simplify_traps(mut f)
		round = simplify_terminators(mut f) || round
		round = prune_unreachable(mut f) || round
		round = merge_linear_blocks(mut f) || round
		resolve_all_copies(mut f)
		round = skip_forwarders(mut f) || round
		if !round { break }
		changed = true
	}
	return changed
}
