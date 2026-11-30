// Copyright (c) 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
// fd-opt/src/simplify/divide.rs: identities, narrowing and trap equivalence.
module ir

fn excludes_signed_overflow(f &Function, x int, y int) bool {
	n := f.insts[x].bits
	m := f.insts[y].bits
	if m > n { return false }
	kx := known_bits(f, x)
	ky := known_bits(f, y)
	minimum := u64(1) << (n - 1)
	return kx.zero & minimum != 0 || kx.one & (width_mask(n) & ~minimum) != 0 || ky.zero & width_mask(m) != 0
}

fn preceding_narrow_division(f &Function, id int, x int, y int) bool {
	block := f.instruction_block(id)
	if block < 0 { return false }
	position := f.blocks[block].instructions.index(id)
	mut seen := 0
	for at := position - 1; at >= 0 && seen < 32; at-- {
		i := f.insts[f.blocks[block].instructions[at]]
		if i.op == .nop { continue }
		seen++
		if i.op in [.sdiv, .srem] && i.a == x && (i.b == y || (f.insts[i.b].op == .sext && f.insts[i.b].a == y)) {
			return true
		}
	}
	return false
}

fn division_cannot_trap(f &Function, id int) bool {
	i := f.insts[id]
	if i.op !in [.udiv, .urem, .sdiv, .srem] { return false }
	if known_bits(f, i.b).one == 0 { return false }
	return i.op in [.udiv, .urem] || excludes_signed_overflow(f, i.a, i.b)
}

fn repeated_division_trap(f &Function, id int) bool {
	i := f.insts[id]
	if i.op !in [.udiv, .urem, .sdiv, .srem] { return false }
	block := f.instruction_block(id)
	if block < 0 { return false }
	position := f.blocks[block].instructions.index(id)
	unsigned := i.op in [.udiv, .urem]
	for direction in [-1, 1] {
		mut at := position + direction
		mut seen := 0
		for at >= 0 && at < f.blocks[block].instructions.len && seen < 32 {
			j := f.insts[f.blocks[block].instructions[at]]
			at += direction
			if j.op == .nop { continue }
			seen++
			same_kind := if unsigned { j.op in [.udiv, .urem] } else { j.op in [.sdiv, .srem] }
			if same_kind && j.a == i.a && j.b == i.b && j.bits == i.bits { return true }
			// This port preserves load traps, unlike upstream's memory premise.
			if direction == 1 && (!j.op.is_pure() || j.op.may_trap()) { break }
		}
	}
	return false
}

fn simplify_division(mut f Function, id int) Inst {
	i := f.insts[id]
	a := i.a
	b := i.b
	w := i.bits
	if i.op in [.udiv_wide, .urem_wide, .sdiv_wide, .srem_wide] {
		unsigned := i.op in [.udiv_wide, .urem_wide]
		mut narrow := unsigned && is_const(f, a, 0)
		if !unsigned {
			if x, count := binary_constant(f, a, .ashr) { narrow = x == b && count >= u64(w - 1) }
			if high := konst(f, a) {
				kb := known_bits(f, b)
				sign := u64(1) << (w - 1)
				narrow = narrow || (high == 0 && kb.zero & sign != 0) || (high == width_mask(w) && kb.one & sign != 0)
			}
		}
		if narrow {
			op := match i.op {
				.udiv_wide { Op.udiv }
				.urem_wide { Op.urem }
				.sdiv_wide { Op.sdiv }
				else { Op.srem }
			}
			return rewrite_binary(i, op, b, i.c)
		}
		return i
	}
	quotient := i.op in [.udiv, .sdiv]
	unsigned := i.op in [.udiv, .urem]
	if c := konst(f, b) {
		if c == 1 && (unsigned || w > 1) {
			return if quotient { as_copy(i, a) } else { as_constant(i, 0) }
		}
		if unsigned && is_power_two(c) {
			k := rewrite_constant(mut f, id, if quotient { 8 } else { w }, if quotient {
				u64(bit_length(c) - 1)
			} else {
				c - 1
			})
			return rewrite_binary(i, if quotient { .lshr } else { .band }, a, k)
		}
		if i.op == .udiv && c != 0 {
			if x, c1 := binary_constant(f, a, .udiv) {
				if c1 != 0 {
					if c1 > width_mask(w) / c { return as_constant(i, 0) }
					divisor := rewrite_constant(mut f, id, w, c1 * c)
					return rewrite_binary(i, .udiv, x, divisor)
				}
			}
		}
	}
	extension := if unsigned { Op.zext } else { Op.sext }
	x := unary_source(f, a, extension) or { return i }
	n := f.insts[x].bits
	if n >= w { return i }
	if !unsigned {
		if y := unary_source(f, b, .zext) {
			if f.insts[y].bits < n {
				narrow_y := rewrite_make(mut f, id, Inst{ op: .zext, bits: n, a: y })
				result := rewrite_make(mut f, id, Inst{ op: i.op, bits: n, a: x, b: narrow_y })
				return rewrite_unary(i, extension, result)
			}
		}
	}
	mut y := -1
	mut constant := u64(0)
	if inner := unary_source(f, b, extension) {
		if f.insts[inner].bits > n { return i }
		y = inner
	} else if c := konst(f, b) {
		constant = c & width_mask(n)
		if c == 0 || (unsigned && c != constant) || (!unsigned && sign_extend(c, w) != sign_extend(constant, n)) {
			return i
		}
	} else {
		return i
	}
	if !unsigned {
		safe := if y < 0 {
			constant != width_mask(n)
		} else {
			excludes_signed_overflow(f, x, y) || preceding_narrow_division(f, id, x, y)
		}
		if !safe { return i }
	}
	if y < 0 {
		y = rewrite_constant(mut f, id, n, constant)
	} else if f.insts[y].bits != n {
		y = rewrite_make(mut f, id, Inst{ op: extension, bits: n, a: y })
	}
	result := rewrite_make(mut f, id, Inst{ op: i.op, bits: n, a: x, b: y })
	return rewrite_unary(i, extension, result)
}

fn sign_bias(f &Function, value int, x int, k int) bool {
	w := f.insts[x].bits
	if inner, count := binary_constant(f, value, .lshr) {
		if k == 1 && inner == x && count == u64(w - 1) { return true }
		if source, sign_count := binary_constant(f, inner, .ashr) {
			return count == u64(w - k) && source == x && sign_count == u64(w - 1)
		}
	}
	if inner, low := binary_constant(f, value, .band) {
		if source, sign_count := binary_constant(f, inner, .ashr) {
			return low == width_mask(k) && source == x && sign_count == u64(w - 1)
		}
	}
	return false
}

fn biased_value(f &Function, value int, x int, k int) bool {
	if a, b := binary_sources(f, value, .add) {
		return (a == x && sign_bias(f, b, x, k)) || (b == x && sign_bias(f, a, x, k))
	}
	i := f.insts[value]
	if i.op != .select { return false }
	cond := f.insts[i.a]
	if cond.a != x { return false }
	if cond.op == .slt && is_const(f, cond.b, 0) && i.c == x {
		if a, k1 := binary_constant(f, i.b, .add) { return a == x && k1 == width_mask(k) }
	}
	if cond.op == .sgt && is_const(f, cond.b, width_mask(f.insts[x].bits)) && i.b == x {
		if a, k1 := binary_constant(f, i.c, .add) { return a == x && k1 == width_mask(k) }
	}
	return false
}

fn biased_operand(f &Function, value int) ?int {
	if a, b := binary_sources(f, value, .add) {
		if f.insts[b].op in [.lshr, .band] { return a }
		if f.insts[a].op in [.lshr, .band] { return b }
	}
	i := f.insts[value]
	if i.op == .select && integer_comparison(f.insts[i.a].op) { return f.insts[i.a].a }
	return none
}

fn simplify_power_division(mut f Function, id int) Inst {
	i := f.insts[id]
	w := i.bits
	if i.op == .ashr {
		count := konst(f, i.b) or { return i }
		if count == 0 || count + 2 > u64(w) { return i }
		x := biased_operand(f, i.a) or { return i }
		if biased_value(f, i.a, x, int(count)) {
			divisor := rewrite_constant(mut f, id, w, u64(1) << count)
			return rewrite_binary(i, .sdiv, x, divisor)
		}
	} else if i.op == .sub {
		if biased, low := binary_constant(f, i.a, .band) {
			k := bit_length(low)
			if k == 0 || k + 2 > w || low != width_mask(k) { return i }
			if p, q := binary_sources(f, biased, .add) {
				x := if p == i.b {
					q
				} else if q == i.b {
					p
				} else {
					-1
				}
				if x >= 0 && sign_bias(f, i.b, x, k) {
					divisor := rewrite_constant(mut f, id, w, u64(1) << k)
					return rewrite_binary(i, .srem, x, divisor)
				}
			}
		} else if biased, high := binary_constant(f, i.b, .band) {
			k := trailing_ones(~high)
			if k > 0 && k + 2 <= w && high == width_mask(w) & ~width_mask(k) && biased_value(f, biased, i.a, k) {
				divisor := rewrite_constant(mut f, id, w, u64(1) << k)
				return rewrite_binary(i, .srem, i.a, divisor)
			}
		}
	} else if i.op == .add {
		for pair in [[i.a, i.b], [i.b, i.a]] {
			if quotient, factor := binary_constant(f, pair[1], .mul) {
				for op in [Op.udiv, .sdiv] {
					if dividend, divisor := binary_sources(f, quotient, op) {
						if c := konst(f, divisor) {
							if dividend == pair[0] && c != 0 && (u64(0) - c) & width_mask(w) == factor && (op == .udiv || c != width_mask(w)) {
								return rewrite_binary(i, if op == .udiv { .urem } else { .srem }, pair[0], divisor)
							}
						}
					}
				}
			}
		}
	}
	return i
}
