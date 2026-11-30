// SPDX-License-Identifier: MIT
module ir

// optimize keeps register writes, loads, calls, unknown effects and possible
// arithmetic traps observable. It forwards values within blocks, folds through
// the interpreter's arithmetic, simplifies identities, and removes dead pure IR.
// Cross-block register state remains explicit until a merge is proved.
pub fn optimize(mut f Function) ! {
	verify(f)!
	forward_registers(mut f)
	mut changed := true
	for changed {
		changed = false
		for id in 0 .. f.insts.len {
			if f.insts[id].op == .nop { continue }
			mut inst := f.insts[id]
			if inst.op == .constant { inst.imm &= width_mask(inst.bits) }
			if inst.a >= 0 { inst.a = resolve_copy(f, inst.a) }
			if inst.b >= 0 { inst.b = resolve_copy(f, inst.b) }
			if inst.c >= 0 { inst.c = resolve_copy(f, inst.c) }
			if inst.op.is_pure() && !inst.op.is_float() && inst.op !in [.constant, .undef] {
				mut all_constants := inst.op.arity() > 0
				for j in 0 .. inst.op.arity() {
					if f.insts[inst.operand(j)].op != .constant { all_constants = false }
				}
				if all_constants {
					a := if inst.a >= 0 { f.insts[inst.a].imm } else { u64(0) }
					b := if inst.b >= 0 { f.insts[inst.b].imm } else { u64(0) }
					c := if inst.c >= 0 { f.insts[inst.c].imm } else { u64(0) }
					a_bits := if inst.a >= 0 { f.insts[inst.a].bits } else { inst.bits }
					b_bits := if inst.b >= 0 { f.insts[inst.b].bits } else { inst.bits }
					if value := eval_scalar(inst.op, inst.bits, a, b, c, a_bits, b_bits, inst.imm) {
						inst = as_constant(inst, value)
					}
				} else {
					inst = simplify_identity(f, inst)
				}
			}
			if inst != f.insts[id] {
				f.insts[id] = inst
				changed = true
			}
		}
	}
	for bid in 0 .. f.blocks.len {
		mut term := f.blocks[bid].term
		if term.cond >= 0 { term.cond = resolve_copy(f, term.cond) }
		if term.value >= 0 { term.value = resolve_copy(f, term.value) }
		if term.kind == .branch && f.insts[term.cond].op == .constant {
			term.target = if f.insts[term.cond].imm & 1 != 0 { term.target } else { term.other }
			term.kind = .jump
			term.cond = -1
			term.other = -1
		}
		f.blocks[bid].term = term
	}
	for sid in 0 .. f.calls.len {
		for ai in 0 .. f.calls[sid].args.len {
			old := f.calls[sid].args[ai]
			f.calls[sid].args[ai] = resolve_copy(f, old)
		}
		if f.calls[sid].indirect >= 0 {
			old := f.calls[sid].indirect
			f.calls[sid].indirect = resolve_copy(f, old)
		}
	}
	remove_dead_values(mut f)
	f.infer_parameters()
	verify(f)!
}

fn resolve_copy(f &Function, value int) int {
	mut id := value
	for _ in 0 .. f.insts.len {
		if id < 0 || id >= f.insts.len || f.insts[id].op != .copy { break }
		id = f.insts[id].a
	}
	return id
}

fn forward_registers(mut f Function) {
	for bid in 0 .. f.blocks.len {
		mut values := []int{len: register_count, init: -1}
		mut writes := []int{len: register_count, init: -1}
		for pos in 0 .. f.blocks[bid].instructions.len {
			id := f.blocks[bid].instructions[pos]
			inst := f.insts[id]
			if inst.op == .get_reg && values[inst.reg] >= 0 {
				source := values[inst.reg]
				if f.insts[source].bits == inst.bits {
					f.insts[id] = as_copy(inst, source)
				} else if f.insts[source].bits > inst.bits {
					f.insts[id] = Inst{ ...inst, op: .trunc, a: source }
				}
			} else if inst.op == .get_reg {
				values[inst.reg] = id
			} else if inst.op == .set_reg {
				if writes[inst.reg] >= 0 { f.insts[writes[inst.reg]].op = .nop }
				values[inst.reg] = inst.a
				writes[inst.reg] = id
			} else if inst.op == .unknown {
				for reg in f.effects[int(inst.imm)].writes { values[reg] = -1 }
				for reg in 0 .. register_count { writes[reg] = -1 }
			} else if inst.op == .call {
				// A missing write summary means the calling convention's volatile set.
				if f.calls[int(inst.imm)].writes.len > 0 {
					for reg in f.calls[int(inst.imm)].writes { values[reg] = -1 }
				} else {
					for reg in caller_saved_registers(f.abi) { values[reg] = -1 }
				}
				for reg in 0 .. register_count { writes[reg] = -1 }
			} else if inst.op.may_trap() {
				for reg in 0 .. register_count { writes[reg] = -1 }
			}
		}
	}
}

fn as_constant(inst Inst, value u64) Inst {
	return Inst{ ...inst, op: .constant, imm: value & width_mask(inst.bits), a: -1, b: -1, c: -1, reg: -1 }
}

fn as_copy(inst Inst, source int) Inst {
	return Inst{ ...inst, op: .copy, a: source, b: -1, c: -1, imm: 0, reg: -1 }
}

fn simplify_identity(f &Function, inst Inst) Inst {
	a_const := inst.a >= 0 && f.insts[inst.a].op == .constant
	b_const := inst.b >= 0 && f.insts[inst.b].op == .constant
	a := if a_const { f.insts[inst.a].imm } else { u64(0) }
	b := if b_const { f.insts[inst.b].imm } else { u64(0) }
	if inst.op in [.add, .bor, .bxor] {
		if b_const && b == 0 { return as_copy(inst, inst.a) }
		if a_const && a == 0 { return as_copy(inst, inst.b) }
	}
	if inst.op in [.sub, .shl, .lshr, .ashr, .rol, .ror] && b_const && b == 0 {
		return as_copy(inst, inst.a)
	}
	if inst.op == .mul {
		if (a_const && a == 0) || (b_const && b == 0) { return as_constant(inst, 0) }
		if a_const && a == 1 { return as_copy(inst, inst.b) }
		if b_const && b == 1 { return as_copy(inst, inst.a) }
	}
	if inst.op == .band {
		if (a_const && a == 0) || (b_const && b == 0) { return as_constant(inst, 0) }
		if a_const && a == width_mask(inst.bits) { return as_copy(inst, inst.b) }
		if b_const && b == width_mask(inst.bits) { return as_copy(inst, inst.a) }
	}
	if inst.a >= 0 && inst.a == inst.b {
		if inst.op in [.sub, .bxor, .ne, .ult, .ugt, .slt, .sgt] { return as_constant(inst, 0) }
		if inst.op in [.eq, .ule, .uge, .sle, .sge] { return as_constant(inst, 1) }
		if inst.op in [.band, .bor, .umin, .umax, .smin, .smax] { return as_copy(inst, inst.a) }
	}
	if inst.op == .select {
		if a_const { return as_copy(inst, if a & 1 != 0 { inst.b } else { inst.c }) }
		if inst.b == inst.c { return as_copy(inst, inst.b) }
	}
	if inst.op in [.zext, .sext, .trunc] && f.insts[inst.a].bits == inst.bits {
		return as_copy(inst, inst.a)
	}
	if (inst.op == .udiv || (inst.op == .sdiv && inst.bits > 1)) && b_const && b == 1 {
		return as_copy(inst, inst.a)
	}
	if (inst.op == .urem || (inst.op == .srem && inst.bits > 1)) && b_const && b == 1 {
		return as_constant(inst, 0)
	}
	return inst
}

fn remove_dead_values(mut f Function) {
	mut needed := []bool{len: f.insts.len}
	mut pending := []int{}
	for id, inst in f.insts {
		if inst.op != .nop && ((!inst.op.is_pure() && inst.op != .get_reg) || inst.op.may_trap()) {
			pending << id
		}
	}
	for block in f.blocks {
		if block.term.cond >= 0 { pending << block.term.cond }
		if block.term.value >= 0 { pending << block.term.value }
	}
	for pending.len > 0 {
		id := pending.pop()
		if needed[id] { continue }
		needed[id] = true
		inst := f.insts[id]
		for j in 0 .. inst.op.arity() { pending << inst.operand(j) }
		if inst.op == .call {
			for arg in f.calls[int(inst.imm)].args { pending << arg }
			if f.calls[int(inst.imm)].indirect >= 0 { pending << f.calls[int(inst.imm)].indirect }
		}
	}
	for id in 0 .. f.insts.len {
		if !needed[id] { f.insts[id].op = .nop }
	}
}
