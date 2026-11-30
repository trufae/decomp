// Copyright (c) 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
// fd-opt/src/simplify/compare.rs: range comparisons and flag truth tables.
module ir

fn simplify_comparison(mut f Function, id int) Inst {
	i := f.insts[id]
	a := i.a
	b := i.b
	w := f.insts[a].bits
	if i.op in [.add_carry, .sub_borrow, .add_overflow, .sub_overflow] {
		if i.op in [.add_carry, .add_overflow] && f.insts[a].op == .constant && f.insts[b].op != .constant {
			return Inst{ ...i, a: b, b: a }
		}
		carry := konst(f, i.c) or { return i }
		if i.op == .sub_borrow {
			return rewrite_binary(i, if carry == 0 { .ult } else { .ule }, a, b)
		}
		if carry == 0 && ((i.op == .sub_overflow && (is_const(f, b, 0) || a == b)) || (i.op == .add_overflow && is_const(f, b, 0))) {
			return as_constant(i, 0)
		}
		if i.op == .add_carry {
			if k := konst(f, b) {
				bound := rewrite_constant(mut f, id, w, ~k)
				return rewrite_binary(i, if carry == 0 { .ugt } else { .uge }, a, bound)
			}
		}
		return i
	}
	if a == b { return as_constant(i, u64(i.op in [.eq, .ule, .uge, .sle, .sge])) }
	if f.insts[a].op == .constant && f.insts[b].op != .constant {
		return rewrite_binary(i, swapped_comparison(i.op), b, a)
	}
	if w == 1 && i.op in [.eq, .ne] {
		if c := konst(f, b) {
			if (i.op == .ne && c == 0) || (i.op == .eq && c == 1) { return as_copy(i, a) }
			return rewrite_unary(i, .bit_not, a)
		}
		if i.op == .ne { return rewrite_binary(i, .bxor, a, b) }
		differ := rewrite_make(mut f, id, Inst{ op: .bxor, bits: 1, a: a, b: b })
		return rewrite_unary(i, .bit_not, differ)
	}
	for extension in [Op.zext, .sext] {
		if x := unary_source(f, a, extension) {
			if y := unary_source(f, b, extension) {
				if f.insts[x].bits == f.insts[y].bits {
					return rewrite_binary(i, if extension == .zext {
						unsigned_comparison(i.op)
					} else {
						i.op
					}, x, y)
				}
			}
		}
	}
	equality := i.op in [.eq, .ne]
	if equality && is_const(f, b, 0) {
		for op in [Op.sub, .bxor] {
			if x, y := binary_sources(f, a, op) { return rewrite_binary(i, i.op, x, y) }
		}
	}
	if c := konst(f, b) {
		m := width_mask(w)
		sign := u64(1) << (w - 1)
		if (i.op in [.ult, .uge] && c == 0) || (i.op in [.ugt, .ule] && c == m) || (i.op in [
			.slt,
			.sge,
		] && c == sign) || (i.op in [.sgt, .sle] && c == sign - 1) {
			return as_constant(i, u64(i.op in [.uge, .ule, .sge, .sle]))
		}
		if i.op in [.ule, .uge, .sle, .sge] {
			plus := i.op in [.ule, .sle]
			bound := rewrite_constant(mut f, id, w, if plus { c + 1 } else { c - 1 })
			cc := match i.op {
				.ule { Op.ult }
				.uge { Op.ugt }
				.sle { Op.slt }
				else { Op.sgt }
			}
			return rewrite_binary(i, cc, a, bound)
		}
		if i.op == .ult && c == 1 {
			zero := rewrite_constant(mut f, id, w, 0)
			return rewrite_binary(i, .eq, a, zero)
		}
		if i.op == .ugt && c == 0 { return rewrite_binary(i, .ne, a, b) }
		if equality {
			if x, k := binary_constant(f, a, .add) {
				moved := rewrite_constant(mut f, id, w, c - k)
				return rewrite_binary(i, i.op, x, moved)
			}
			if x, k := binary_constant(f, a, .bxor) {
				moved := rewrite_constant(mut f, id, w, c ^ k)
				return rewrite_binary(i, i.op, x, moved)
			}
			if c == 0 {
				if x, k := binary_constant(f, a, .band) {
					if k == sign {
						return rewrite_binary(i, if i.op == .eq { .sge } else { .slt }, x, b)
					}
				}
			}
		}
		if x := unary_source(f, a, .zext) {
			n := f.insts[x].bits
			if c <= width_mask(n) {
				narrow := rewrite_constant(mut f, id, n, c)
				return rewrite_binary(i, unsigned_comparison(i.op), x, narrow)
			}
			negative := sign_extend(c, w) < 0
			result := match i.op {
				.eq, .ugt, .uge { false }
				.ne, .ult, .ule { true }
				.slt, .sle { !negative }
				else { negative }
			}
			return as_constant(i, u64(result))
		}
		if x := unary_source(f, a, .sext) {
			n := f.insts[x].bits
			narrow := c & width_mask(n)
			if sign_extend(narrow, n) == sign_extend(c, w) {
				k := rewrite_constant(mut f, id, n, narrow)
				return rewrite_binary(i, i.op, x, k)
			}
			if equality { return as_constant(i, u64(i.op == .ne)) }
		}
	}
	ka := known_bits(f, a)
	kb := known_bits(f, b)
	if equality {
		if (ka.zero & kb.one) | (ka.one & kb.zero) != 0 { return as_constant(i, u64(i.op == .ne)) }
		return i
	}
	sign := u64(1) << (w - 1)
	mut amin := ka.one
	mut amax := ~ka.zero
	mut bmin := kb.one
	mut bmax := ~kb.zero
	if i.op in [.slt, .sle, .sgt, .sge] {
		if (ka.zero | ka.one) & (kb.zero | kb.one) & sign == 0 { return i }
		amin ^= sign
		amax ^= sign
		bmin ^= sign
		bmax ^= sign
	}
	op := unsigned_comparison(i.op)
	if (op == .ult && amax < bmin) || (op == .ule && amax <= bmin) || (op == .ugt && amin > bmax) || (op == .uge && amin >= bmax) {
		return as_constant(i, 1)
	}
	if (op == .ult && amin >= bmax) || (op == .ule && amin > bmax) || (op == .ugt && amax <= bmin) || (op == .uge && amax < bmin) {
		return as_constant(i, 0)
	}
	return i
}

fn simplify_select(mut f Function, id int) Inst {
	i := f.insts[id]
	cond := i.a
	x := i.b
	y := i.c
	if x == y { return as_copy(i, x) }
	if k := konst(f, cond) { return as_copy(i, if k & 1 != 0 { x } else { y }) }
	if inverse := unary_source(f, cond, .bit_not) { return Inst{ ...i, a: inverse, b: y, c: x } }
	if is_const(f, x, 1) && is_const(f, y, 0) {
		return if i.bits == 1 { as_copy(i, cond) } else { rewrite_unary(i, .zext, cond) }
	}
	if is_const(f, x, 0) && is_const(f, y, 1) {
		inverse := rewrite_make(mut f, id, Inst{ op: .bit_not, bits: 1, a: cond })
		return if i.bits == 1 { as_copy(i, inverse) } else { rewrite_unary(i, .zext, inverse) }
	}
	if i.bits == 1 && is_const(f, y, 0) { return rewrite_binary(i, .band, cond, x) }
	if i.bits == 1 && is_const(f, x, 1) { return rewrite_binary(i, .bor, cond, y) }
	return i
}

struct RewriteBudget {
mut:
	remaining int
}

struct ConditionSubject {
	a           int
	b           int
	constant    u64
	is_constant bool
	is_float    bool
	bits        int
}

fn condition_subject(f &Function, a int, b int, is_float bool) ConditionSubject {
	if k := konst(f, b) {
		return ConditionSubject{ a: a, b: -1, constant: k, is_constant: true, is_float: is_float, bits: f.insts[a].bits }
	}
	return ConditionSubject{ a: a, b: b, is_float: is_float, bits: f.insts[a].bits }
}

fn subject_rhs(f &Function, value int, s ConditionSubject) bool {
	return if s.is_constant { is_const(f, value, s.constant) } else { value == s.b }
}

fn difference_subject(f &Function, value int) ?ConditionSubject {
	if a, b := binary_sources(f, value, .sub) { return condition_subject(f, a, b, false) }
	if a, k := binary_constant(f, value, .add) {
		return ConditionSubject{ a: a, b: -1, constant: (u64(0) - k) & width_mask(f.insts[a].bits), is_constant: true, bits: f.insts[a].bits }
	}
	return none
}

fn bit_logic(f &Function, id int) bool {
	i := f.insts[id]
	return i.bits == 1 && (i.op in [.band, .bor, .bxor, .bit_not, .select] || (i.op in [
		.eq,
		.ne,
	] && f.insts[i.a].bits == 1))
}

fn candidate_subjects(f &Function, value int, mut subjects []ConditionSubject, mut budget RewriteBudget, root bool) {
	if budget.remaining <= 0 || subjects.len >= 4 { return }
	budget.remaining--
	i := f.insts[value]
	if bit_logic(f, value) {
		for j in 0 .. i.op.arity() {
			candidate_subjects(f, i.operand(j), mut subjects, mut budget, false)
		}
	} else if !root {
		if integer_comparison(i.op) {
			if is_const(f, i.b, 0) && i.op in [.eq, .ne, .slt, .sge] {
				if s := difference_subject(f, i.a) {
					if s !in subjects && subjects.len < 4 { subjects << s }
				}
			}
			s := condition_subject(f, i.a, i.b, false)
			if s !in subjects && subjects.len < 4 { subjects << s }
		} else if i.op in [.sub_borrow, .sub_overflow, .feq, .flt, .fle, .funordered] {
			s := condition_subject(f, i.a, i.b, i.op.is_float())
			if s !in subjects && subjects.len < 4 { subjects << s }
		}
	}
}

fn integer_truth(op Op) u16 {
	return match op {
		.eq { u16(1) }
		.ne { u16(0x1fe) }
		.ult { u16(0x154) }
		.uge { u16(0xab) }
		.ule { u16(0x155) }
		.ugt { u16(0xaa) }
		.slt { u16(0x198) }
		.sge { u16(0x67) }
		.sle { u16(0x199) }
		.sgt { u16(0x66) }
		else { u16(0) }
	}
}

fn condition_table(f &Function, value int, s ConditionSubject, mut budget RewriteBudget, root bool) ?u16 {
	if budget.remaining <= 0 { return none }
	budget.remaining--
	i := f.insts[value]
	if i.bits != 1 { return none }
	all := if s.is_float { u16(0xf) } else { u16(0x1ff) }
	if i.op == .constant { return if i.imm & 1 != 0 { all } else { u16(0) } }
	if bit_logic(f, value) {
		a := condition_table(f, i.a, s, mut budget, false)?
		if i.op == .bit_not { return ~a & all }
		b := condition_table(f, i.b, s, mut budget, false)?
		if i.op == .select {
			c := condition_table(f, i.c, s, mut budget, false)?
			return (a & b) | (~a & c)
		}
		return match i.op {
			.band { a & b }
			.bor { a | b }
			.bxor, .ne { a ^ b }
			else { ~(a ^ b) & all }
		}
	}
	if root { return none }
	if integer_comparison(i.op) && !s.is_float && f.insts[i.a].bits == s.bits {
		if i.a == s.a && subject_rhs(f, i.b, s) { return integer_truth(i.op) }
		if subject_rhs(f, i.a, s) && i.b == s.a { return integer_truth(swapped_comparison(i.op)) }
		if is_const(f, i.b, 0) {
			if difference := difference_subject(f, i.a) {
				if difference == s {
					return match i.op {
						.eq { u16(1) }
						.ne { all & ~u16(1) }
						.slt { u16(0x1e0) }
						.sge { all & ~u16(0x1e0) }
						else { return none }
					}
				}
			}
		}
	} else if i.op in [.sub_borrow, .sub_overflow] && !s.is_float && f.insts[i.a].bits == s.bits {
		carry := konst(f, i.c)?
		direct := i.a == s.a && subject_rhs(f, i.b, s)
		swapped := subject_rhs(f, i.a, s) && i.b == s.a
		if i.op == .sub_overflow && carry == 0 && direct { return u16(0x1e0 ^ 0x198) }
		if i.op == .sub_borrow && direct { return if carry == 0 { u16(0x154) } else { u16(0x155) } }
		if i.op == .sub_borrow && swapped { return if carry == 0 { u16(0xaa) } else { u16(0xab) } }
	} else if i.op in [.feq, .flt, .fle, .funordered] && s.is_float {
		table := match i.op {
			.feq { u16(2) }
			.flt { u16(1) }
			.fle { u16(3) }
			else { u16(8) }
		}
		if i.a == s.a && subject_rhs(f, i.b, s) { return table }
		if i.b == s.a && subject_rhs(f, i.a, s) {
			return (table & 10) | (table & 1) << 2 | (table & 4) >> 2
		}
	}
	return none
}

fn simplify_condition(mut f Function, id int) Inst {
	i := f.insts[id]
	if !bit_logic(f, id) { return i }
	mut subjects := []ConditionSubject{}
	mut budget := RewriteBudget{ remaining: 24 }
	candidate_subjects(f, id, mut subjects, mut budget, true)
	for s in subjects {
		budget.remaining = 24
		table := condition_table(f, id, s, mut budget, true) or { continue }
		possible := if s.is_float {
			u16(15)
		} else if s.is_constant && s.constant == 0 {
			u16(0x83)
		} else {
			u16(0x1ff)
		}
		if table & possible == 0 { return as_constant(i, 0) }
		if table & possible == possible { return as_constant(i, 1) }
		ops := if s.is_float {
			[Op.feq, .flt, .fle, .funordered]
		} else {
			[Op.eq, .ne, .ult, .uge, .ugt, .ule, .slt, .sge, .sgt, .sle]
		}
		for op in ops {
			expected := if s.is_float {
				match op {
					.feq { u16(2) }
					.flt { u16(1) }
					.fle { u16(3) }
					else { u16(8) }
				}
			} else {
				integer_truth(op)
			}
			if (expected ^ table) & possible != 0 { continue }
			b := if s.is_constant { rewrite_constant(mut f, id, s.bits, s.constant) } else { s.b }
			return rewrite_binary(i, op, s.a, b)
		}
	}
	return i
}
