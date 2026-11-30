// Copyright (c) 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
// fd-opt/src/simplify/arith.rs, scalar lane form.
module ir

import math

fn multiple_of(f &Function, value int, x int, width int) ?u64 {
	if y, c := binary_constant(f, value, .mul) {
		if y == x { return c }
	}
	if y, k := binary_constant(f, value, .shl) {
		if y == x && k < u64(width) { return u64(1) << k }
	}
	return none
}

fn simplify_arithmetic(mut f Function, id int, uses &[]int) Inst {
	i := f.insts[id]
	a := i.a
	b := i.b
	w := i.bits
	m := width_mask(w)
	if commutative(i.op) && f.insts[a].op == .constant && f.insts[b].op != .constant {
		return rewrite_binary(i, i.op, b, a)
	}
	match i.op {
		.add {
			if is_const(f, b, 0) { return as_copy(i, a) }
			if y := unary_source(f, b, .neg) { return rewrite_binary(i, .sub, a, y) }
			if x := unary_source(f, a, .neg) { return rewrite_binary(i, .sub, b, x) }
			if y, x := binary_sources(f, b, .sub) {
				if x == a { return as_copy(i, y) }
			}
			if y, x := binary_sources(f, a, .sub) {
				if x == b { return as_copy(i, y) }
			}
			if c := konst(f, b) {
				if x, c1 := binary_constant(f, a, .add) {
					k := rewrite_constant(mut f, id, w, c1 + c)
					return rewrite_binary(i, .add, x, k)
				}
				if left, x := binary_sources(f, a, .sub) {
					if c1 := konst(f, left) {
						k := rewrite_constant(mut f, id, w, c1 + c)
						return rewrite_binary(i, .sub, k, x)
					}
				}
				if c == 1 {
					if x := unary_source(f, a, .bit_not) { return rewrite_unary(i, .neg, x) }
				}
				return i
			}
			if a == b {
				one := rewrite_constant(mut f, id, 8, 1)
				return rewrite_binary(i, .shl, a, one)
			}
			for pair in [[a, b], [b, a]] {
				if factor := multiple_of(f, pair[1], pair[0], w) {
					k := rewrite_constant(mut f, id, w, factor + 1)
					return rewrite_binary(i, .mul, pair[0], k)
				}
			}
		}
		.sub {
			if is_const(f, b, 0) { return as_copy(i, a) }
			if a == b { return as_constant(i, 0) }
			if is_const(f, a, 0) { return rewrite_unary(i, .neg, b) }
			if y := unary_source(f, b, .neg) { return rewrite_binary(i, .add, a, y) }
			if x, y := binary_sources(f, a, .add) {
				if x == b { return as_copy(i, y) }
				if y == b { return as_copy(i, x) }
			}
			if x, y := binary_sources(f, b, .add) {
				if x == a { return rewrite_unary(i, .neg, y) }
				if y == a { return rewrite_unary(i, .neg, x) }
			}
			if x, y := binary_sources(f, b, .sub) {
				if x == a { return as_copy(i, y) }
			}
			if c := konst(f, b) {
				k := rewrite_constant(mut f, id, w, u64(0) - c)
				return rewrite_binary(i, .add, a, k)
			}
			if c1 := konst(f, a) {
				if x, c2 := binary_constant(f, b, .add) {
					k := rewrite_constant(mut f, id, w, c1 - c2)
					return rewrite_binary(i, .sub, k, x)
				}
				return i
			}
			if factor := multiple_of(f, a, b, w) {
				k := rewrite_constant(mut f, id, w, factor - 1)
				return rewrite_binary(i, .mul, b, k)
			}
			if q, d := binary_sources(f, b, .mul) {
				for op in [Op.udiv, .sdiv] {
					if x, divisor := binary_sources(f, q, op) {
						if x == a && (divisor == d || (f.insts[divisor].op == .constant && f.insts[d].op == .constant && f.insts[divisor].imm == f.insts[d].imm)) {
							return rewrite_binary(i, if op == .udiv { .urem } else { .srem }, a, divisor)
						}
					}
				}
			}
		}
		.neg {
			if x := unary_source(f, a, .neg) { return as_copy(i, x) }
			if x, y := binary_sources(f, a, .sub) { return rewrite_binary(i, .sub, y, x) }
			if bit := unary_source(f, a, .zext) {
				if f.insts[bit].bits == 1 { return rewrite_unary(i, .sext, bit) }
			}
			if x, c := binary_constant(f, a, .mul) {
				k := rewrite_constant(mut f, id, w, u64(0) - c)
				return rewrite_binary(i, .mul, x, k)
			}
		}
		.bit_not {
			if x := unary_source(f, a, .bit_not) { return as_copy(i, x) }
			if x, c := binary_constant(f, a, .add) {
				if c == m { return rewrite_unary(i, .neg, x) }
			}
			if x := unary_source(f, a, .neg) {
				k := rewrite_constant(mut f, id, w, m)
				return rewrite_binary(i, .add, x, k)
			}
			if x, c := binary_constant(f, a, .bxor) {
				k := rewrite_constant(mut f, id, w, ~c)
				return rewrite_binary(i, .bxor, x, k)
			}
			inner := f.insts[a]
			if w == 1 && integer_comparison(inner.op) {
				return rewrite_binary(i, inverse_comparison(inner.op), inner.a, inner.b)
			}
		}
		.mul {
			if c := konst(f, b) {
				if c == 0 { return as_constant(i, 0) }
				if c == 1 { return as_copy(i, a) }
				if c == m { return rewrite_unary(i, .neg, a) }
				if is_power_two(c) {
					k := rewrite_constant(mut f, id, 8, u64(bit_length(c) - 1))
					return rewrite_binary(i, .shl, a, k)
				}
				if x, c1 := binary_constant(f, a, .mul) {
					k := rewrite_constant(mut f, id, w, c1 * c)
					return rewrite_binary(i, .mul, x, k)
				}
				if x, shift := binary_constant(f, a, .shl) {
					if shift < u64(w) {
						k := rewrite_constant(mut f, id, w, c << shift)
						return rewrite_binary(i, .mul, x, k)
					}
				}
				if x := unary_source(f, a, .neg) {
					k := rewrite_constant(mut f, id, w, u64(0) - c)
					return rewrite_binary(i, .mul, x, k)
				}
			}
		}
		.band, .bor, .bxor {
			if a == b { return if i.op == .bxor { as_constant(i, 0) } else { as_copy(i, a) } }
			if is_const(f, b, 0) {
				return if i.op == .band { as_constant(i, 0) } else { as_copy(i, a) }
			}
			if is_const(f, b, m) {
				return match i.op {
					.band { as_copy(i, a) }
					.bor { as_constant(i, m) }
					else { rewrite_unary(i, .bit_not, a) }
				}
			}
			if (f.insts[a].op == .bit_not && f.insts[a].a == b) || (f.insts[b].op == .bit_not && f.insts[b].a == a) {
				return as_constant(i, if i.op == .band { u64(0) } else { m })
			}
			if i.op == .bxor && f.insts[a].op == .bit_not && f.insts[b].op == .bit_not {
				return rewrite_binary(i, .bxor, f.insts[a].a, f.insts[b].a)
			}
			if i.op != .bxor {
				dual := if i.op == .band { Op.bor } else { Op.band }
				for pair in [[a, b], [b, a]] {
					other := f.insts[pair[1]]
					if other.op == dual && pair[0] in [other.a, other.b] {
						return as_copy(i, pair[0])
					}
				}
				if f.insts[a].op == .bit_not && f.insts[b].op == .bit_not && a < uses.len && b < uses.len && uses[a] == 1 && uses[b] == 1 {
					x := rewrite_make(mut f, id, Inst{ op: dual, bits: w, a: f.insts[a].a, b: f.insts[b].a })
					return rewrite_unary(i, .bit_not, x)
				}
			}
			if c := konst(f, b) {
				if x, c1 := binary_constant(f, a, i.op) {
					folded := match i.op {
						.band { c1 & c }
						.bor { c1 | c }
						else { c1 ^ c }
					}
					k := rewrite_constant(mut f, id, w, folded)
					return rewrite_binary(i, i.op, x, k)
				}
				if i.op == .band {
					if ~known_bits(f, a).zero & ~c & m == 0 { return as_copy(i, a) }
					if x := unary_source(f, a, .sext) {
						if c <= width_mask(f.insts[x].bits) {
							ext := rewrite_make(mut f, id, Inst{ op: .zext, bits: w, a: x })
							return if c == width_mask(f.insts[x].bits) {
								as_copy(i, ext)
							} else {
								rewrite_binary(i, .band, ext, b)
							}
						}
					}
				} else if i.op == .bor {
					if c & ~known_bits(f, a).one == 0 { return as_copy(i, a) }
				} else if x := unary_source(f, a, .bit_not) {
					k := rewrite_constant(mut f, id, w, ~c)
					return rewrite_binary(i, .bxor, x, k)
				}
			} else if i.op == .bor {
				for pair in [[a, b], [b, a]] {
					if shifted, count := binary_constant(f, pair[0], .shl) {
						if h := unary_source(f, shifted, .zext) {
							if l := unary_source(f, pair[1], .zext) {
								if u64(f.insts[l].bits) == count && f.insts[h].bits + f.insts[l].bits == w {
									return rewrite_binary(i, .concat, h, l)
								}
							}
						}
					}
				}
			}
		}
		else {}
	}
	return i
}

fn simplify_shift(mut f Function, id int) Inst {
	i := f.insts[id]
	a := i.a
	w := i.bits
	if i.op == .bswap {
		if x := unary_source(f, a, .bswap) { return as_copy(i, x) }
		return i
	}
	c := konst(f, i.b) or { return i }
	if i.op in [.rol, .ror] {
		shift := c % u64(w)
		if shift == 0 { return as_copy(i, a) }
		if w == 16 && shift == 8 { return rewrite_unary(i, .bswap, a) }
		if x, c1 := binary_constant(f, a, i.op) {
			k := rewrite_constant(mut f, id, 8, (c1 % u64(w) + shift) % u64(w))
			return rewrite_binary(i, i.op, x, k)
		}
		return i
	}
	if c == 0 { return as_copy(i, a) }
	if c >= u64(w) {
		if i.op != .ashr { return as_constant(i, 0) }
		k := rewrite_constant(mut f, id, 8, u64(w - 1))
		return rewrite_binary(i, .ashr, a, k)
	}
	if x, c1 := binary_constant(f, a, i.op) {
		total := math.min(c1, u64(w)) + c
		if total >= u64(w) && i.op != .ashr { return as_constant(i, 0) }
		k := rewrite_constant(mut f, id, 8, math.min(total, u64(w - 1)))
		return rewrite_binary(i, i.op, x, k)
	}
	if i.op == .lshr {
		if x, c1 := binary_constant(f, a, .shl) {
			if c1 == c {
				k := rewrite_constant(mut f, id, w, width_mask(w) >> c)
				return rewrite_binary(i, .band, x, k)
			}
		}
		if x, d := binary_constant(f, a, .udiv) {
			if d != 0 && bit_length(d) + int(c) <= w {
				k := rewrite_constant(mut f, id, w, d << c)
				return rewrite_binary(i, .udiv, x, k)
			}
		}
	} else if i.op == .shl {
		if x, c1 := binary_constant(f, a, .lshr) {
			if c1 == c {
				k := rewrite_constant(mut f, id, w, width_mask(w) & ~width_mask(int(c)))
				return rewrite_binary(i, .band, x, k)
			}
		}
		if x, c1 := binary_constant(f, a, .mul) {
			k := rewrite_constant(mut f, id, w, c1 << c)
			return rewrite_binary(i, .mul, x, k)
		}
	} else {
		if x, c1 := binary_constant(f, a, .shl) {
			if c1 == c && w - int(c) in [8, 16, 32] {
				low := rewrite_make(mut f, id, Inst{ op: .trunc, bits: w - int(c), a: x })
				return rewrite_unary(i, .sext, low)
			}
		}
		if known_bits(f, a).zero & (u64(1) << (w - 1)) != 0 {
			return rewrite_binary(i, .lshr, a, i.b)
		}
	}
	return i
}
