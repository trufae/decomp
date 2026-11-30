// SPDX-License-Identifier: MIT
module ir

fn konst(f &Function, value int) ?u64 {
	if value >= 0 && value < f.insts.len {
		i := f.insts[f.resolve_value(value)]
		if i.op == .constant { return i.imm & width_mask(i.bits) }
	}
	return none
}

fn is_const(f &Function, value int, constant u64) bool {
	if k := konst(f, value) { return k == constant }
	return false
}

fn unary_source(f &Function, value int, op Op) ?int {
	if value >= 0 && value < f.insts.len && f.insts[value].op == op { return f.insts[value].a }
	return none
}

fn binary_sources(f &Function, value int, op Op) ?(int, int) {
	if value >= 0 && value < f.insts.len && f.insts[value].op == op {
		return f.insts[value].a, f.insts[value].b
	}
	return none
}

fn binary_constant(f &Function, value int, op Op) ?(int, u64) {
	x, c := binary_sources(f, value, op)?
	return x, konst(f, c)?
}

fn rewrite_unary(inst Inst, op Op, a int) Inst {
	return Inst{ ...inst, op: op, a: a, b: -1, c: -1, imm: 0, reg: -1 }
}

fn rewrite_binary(inst Inst, op Op, a int, b int) Inst {
	return Inst{ ...inst, op: op, a: a, b: b, c: -1, imm: 0, reg: -1 }
}

fn rewrite_constant(mut f Function, at int, bits int, value u64) int {
	return f.insert_before(at, Inst{ op: .constant, bits: bits, imm: value & width_mask(bits), address: f.insts[at].address })
}

fn rewrite_make(mut f Function, at int, inst Inst) int {
	return f.insert_before(at, Inst{ ...inst, address: f.insts[at].address, note: f.insts[at].note })
}

fn is_power_two(value u64) bool { return value != 0 && value & (value - 1) == 0 }

fn commutative(op Op) bool {
	return op in [.add, .mul, .mul_hi_u, .mul_hi_s, .band, .bor, .bxor, .umin, .umax, .smin, .smax,
		.eq, .ne]
}

fn integer_comparison(op Op) bool {
	return op in [.eq, .ne, .ult, .ule, .ugt, .uge, .slt, .sle, .sgt, .sge]
}

fn inverse_comparison(op Op) Op {
	return match op {
		.eq { Op.ne }
		.ne { Op.eq }
		.ult { Op.uge }
		.ule { Op.ugt }
		.ugt { Op.ule }
		.uge { Op.ult }
		.slt { Op.sge }
		.sle { Op.sgt }
		.sgt { Op.sle }
		.sge { Op.slt }
		else { op }
	}
}

fn swapped_comparison(op Op) Op {
	return match op {
		.ult { Op.ugt }
		.ule { Op.uge }
		.ugt { Op.ult }
		.uge { Op.ule }
		.slt { Op.sgt }
		.sle { Op.sge }
		.sgt { Op.slt }
		.sge { Op.sle }
		else { op }
	}
}

fn unsigned_comparison(op Op) Op {
	return match op {
		.slt { Op.ult }
		.sle { Op.ule }
		.sgt { Op.ugt }
		.sge { Op.uge }
		else { op }
	}
}
