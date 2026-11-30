// Copyright (c) 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
// Epoch/stamp/cone scheduling from fd-opt/src/simplify/mod.rs. Bulk CFG and phi
// edits are observed at phase boundaries; local rewrites update their use lists.
module ir

struct SimplifyClock {
mut:
	edits        u64 = 1
	epoch        []u64
	stamp        []u64
	previous     []Inst
	dependencies []u64
	counts       []int
	terms        []Term
	cfg_dirty    bool = true
	params_dirty bool = true
	cse_clean    bool
	cse_at       u64
	sink_at      u64
	memory_at    u64
	dce_at       u64
}

fn new_simplify_clock(f &Function) SimplifyClock {
	mut clock := SimplifyClock{}
	clock.observe(f)
	return clock
}

fn (mut clock SimplifyClock) touch(id int) {
	for id >= clock.epoch.len {
		clock.epoch << 0
		clock.stamp << 0
	}
	clock.epoch[id] = clock.edits
}

fn variable_dependencies(f &Function, id int) u64 {
	i := f.insts[id]
	if i.op !in [.phi, .call, .intrinsic, .unknown] { return 0 }
	mut hash := u64(0x517cc1b727220a95)
	for operand in f.value_operands(id) { hash = mix_cse(hash, u64(operand + 1)) }
	if i.op == .phi {
		for input in f.phis[int(i.imm)].inputs { hash = mix_cse(hash, u64(input.pred + 1)) }
	}
	return hash
}

fn use_sensitive(op Op) bool {
	return op in [.bit_not, .add, .sub, .mul, .band, .bor, .bxor, .shl]
}

fn (mut clock SimplifyClock) observe(f &Function) {
	users := f.value_uses()
	mut deps := []u64{len: f.insts.len}
	mut counts := []int{len: f.insts.len}
	for id, inst in f.insts {
		deps[id] = variable_dependencies(f, id)
		counts[id] = users[id].len
		content_changed := id >= clock.previous.len || inst != clock.previous[id]
		arguments_changed := id >= clock.dependencies.len || deps[id] != clock.dependencies[id]
		if content_changed || arguments_changed {
			clock.edits++
			clock.touch(id)
			if inst.op == .nop {
				clock.cfg_dirty = true
			} else {
				clock.cse_clean = false
			}
			if inst.op == .phi { clock.params_dirty = true }
			if inst.op == .trap_if { clock.cfg_dirty = true }
		}
		if id < clock.counts.len && counts[id] < clock.counts[id] && (counts[id] == 0 || (counts[id] == 1 && use_sensitive(inst.op))) {
			clock.edits++
			clock.touch(id)
			for user in users[id] { if user >= 0 { clock.touch(user) } }
			if inst.op == .phi { clock.params_dirty = true }
		}
	}
	mut terms := []Term{cap: f.blocks.len}
	for bid, block in f.blocks {
		terms << block.term
		if bid >= clock.terms.len || clock.terms[bid] != block.term {
			clock.edits++
			clock.cfg_dirty = true
			clock.params_dirty = true
			clock.cse_clean = false
		}
		if block.term.kind == .branch {
			condition := f.insts[block.term.cond]
			if condition.op in [.constant, .bit_not, .copy] { clock.cfg_dirty = true }
		}
	}
	clock.previous = f.insts.clone()
	clock.dependencies = deps
	clock.counts = counts
	clock.terms = terms
}

fn (mut clock SimplifyClock) seed(f &Function, cfg &Cfg, all bool) []int {
	for clock.epoch.len < f.insts.len {
		clock.epoch << clock.edits
		clock.stamp << 0
	}
	mut cone := []u64{len: f.insts.len}
	mut queue := []int{}
	for block in cfg.order {
		for id in f.blocks[block].instructions {
			i := f.insts[id]
			if i.op == .nop { continue }
			mut latest := clock.epoch[id]
			// Phi inputs are edge values, not definitions computed in this block.
			// Their substitutions touch the phi at the phase boundary above.
			if i.op != .phi {
				for operand in f.value_operands(id) {
					if cone[operand] > latest { latest = cone[operand] }
				}
			}
			cone[id] = latest
			neighbours := i.op in [.udiv, .sdiv, .urem, .srem, .udiv_wide, .sdiv_wide, .urem_wide,
				.srem_wide, .trap_if]
			if all || neighbours || latest > clock.stamp[id] { queue << id }
		}
	}
	queue.reverse_in_place()
	return queue
}
