// Copyright (c) 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
// Exact reciprocal-division proofs from fd-opt/src/simplify/divide.rs.
module ir

import math
import math.unsigned

fn wide(value u64) unsigned.Uint128 { return unsigned.Uint128{ lo: value } }

fn power128(shift int) unsigned.Uint128 { return wide(1).lsh(u32(shift)) }

fn checked_product(a unsigned.Uint128, b unsigned.Uint128) ?unsigned.Uint128 {
	hi, lo := unsigned.mul_128(a, b)
	if !hi.is_zero() { return none }
	return lo
}

fn checked_sum(a unsigned.Uint128, b unsigned.Uint128) ?unsigned.Uint128 {
	sum, carry := unsigned.add_128(a, b, 0)
	if carry != 0 { return none }
	return sum
}

fn divisor_candidate(multiplier unsigned.Uint128, shift int) ?(unsigned.Uint128, unsigned.Uint128) {
	if multiplier.is_zero() || shift < 0 || shift >= 126 { return none }
	power := power128(shift)
	quotient, remainder := power.quo_rem(multiplier)
	d := quotient.add_64(u64(!remainder.is_zero()))
	if d.cmp_64(2) < 0 { return none }
	product := checked_product(multiplier, d)?
	if product < power { return none }
	return d, product.sub(power)
}

fn floors_agree(multiplier unsigned.Uint128, shift int, divisor unsigned.Uint128, error_term unsigned.Uint128, maximum unsigned.Uint128, inclusive bool) bool {
	power := power128(shift)
	q, r := maximum.quo_rem(divisor)
	for check in 0 .. 2 {
		if check == 1 && q.is_zero() { break }
		left := checked_product(if check == 0 { q } else { q.sub_64(1) }, error_term) or { return false }
		right := checked_product(if check == 0 { r } else { divisor.sub_64(1) }, multiplier) or { return false }
		total := checked_sum(left, right) or { return false }
		comparison := total.cmp(power)
		if comparison > 0 || (!inclusive && comparison == 0) { return false }
	}
	return true
}

fn unsigned_magic_divisor(multiplier unsigned.Uint128, shift int, maximum u64) ?u64 {
	d, e := divisor_candidate(multiplier, shift)?
	if d.hi != 0 || !floors_agree(multiplier, shift, d, e, wide(maximum), false) { return none }
	return d.lo
}

fn signed_magic_divisor(multiplier unsigned.Uint128, shift int, bits int) ?u64 {
	d, e := divisor_candidate(multiplier, shift)?
	half := power128(bits - 1)
	if d.hi != 0 || e.is_zero() || d.cmp(half) >= 0 || !floors_agree(multiplier, shift, d, e, half.sub_64(1), false) || !floors_agree(multiplier, shift, d, e, half, true) {
		return none
	}
	return d.lo
}

struct ScaledValue {
	x          int
	x_bits     int
	signed     bool
	multiplier unsigned.Uint128
	shift      int
	valid      int
	sign_above bool
}

// Magnitude of the negative bound and the positive bound. For signed inputs the
// floor of a negative rational is the negative ceiling of its magnitude.
fn (s ScaledValue) range() ?(unsigned.Uint128, unsigned.Uint128) {
	if s.shift >= 128 { return none }
	if s.signed {
		half := power128(s.x_bits - 1)
		low_product := checked_product(half, s.multiplier)?
		high_product := checked_product(half.sub_64(1), s.multiplier)?
		low := low_product.rsh(u32(s.shift))
		fraction := low_product.sub(low.lsh(u32(s.shift)))
		return low.add_64(u64(!fraction.is_zero())), high_product.rsh(u32(s.shift))
	}
	maximum := wide(width_mask(s.x_bits))
	hi, lo := unsigned.mul_128(maximum, s.multiplier)
	if hi.is_zero() { return wide(0), lo.rsh(u32(s.shift)) }
	if s.shift < 64 { return none }
	upper_product := checked_product(maximum, wide(s.multiplier.hi))?
	lower_product := checked_product(maximum, wide(s.multiplier.lo))?
	upper := checked_sum(upper_product, lower_product.rsh(64))?
	return wide(0), upper.rsh(u32(s.shift - 64))
}

fn (s ScaledValue) exact_signed(width int) bool {
	negative, high := s.range() or { return false }
	if s.valid >= width {
		return negative.cmp(power128(width - 1)) <= 0 && high.cmp(power128(width - 1)) < 0
	}
	if s.sign_above {
		return negative.cmp(power128(s.valid - 1)) <= 0 && high.cmp(power128(s.valid - 1)) < 0
	}
	return negative.is_zero() && high.cmp(power128(s.valid)) < 0
}

fn (s ScaledValue) exact_unsigned(width int) bool {
	negative, high := s.range() or { return false }
	if !negative.is_zero() { return false }
	bits := math.min(s.valid, width)
	limit := if s.valid < width && s.sign_above { bits - 1 } else { bits }
	return high.cmp(power128(limit)) < 0
}

fn scaled_value(f &Function, value int, depth int) ?ScaledValue {
	if depth > 8 { return none }
	i := f.insts[value]
	w := i.bits
	match i.op {
		.mul_hi_u, .mul_hi_s {
			m := konst(f, i.b)?
			signed := i.op == .mul_hi_s
			if m == 0 || (signed && sign_extend(m, w) <= 0) { return none }
			return ScaledValue{ x: i.a, x_bits: w, signed: signed, multiplier: wide(m), shift: w, valid: w }
		}
		.mul {
			m := konst(f, i.b)?
			extension := f.insts[i.a]
			if extension.op !in [.zext, .sext] { return none }
			x := extension.a
			n := f.insts[x].bits
			signed := extension.op == .sext
			if m == 0 || (signed && sign_extend(m, w) <= 0) || wide(m).cmp(power128(w - n)) >= 0 {
				return none
			}
			return ScaledValue{ x: x, x_bits: n, signed: signed, multiplier: wide(m), valid: w }
		}
		.lshr, .ashr {
			count := konst(f, i.b)?
			inner := scaled_value(f, i.a, depth + 1)?
			if inner.valid < w || count >= u64(w) { return none }
			return ScaledValue{ ...inner, shift: inner.shift + int(count), valid: w - int(count), sign_above: i.op == .ashr }
		}
		.trunc, .extract {
			lo := if i.op == .extract { int(i.imm) } else { 0 }
			inner := scaled_value(f, i.a, depth + 1)?
			if lo == 0 { return ScaledValue{ ...inner, valid: math.min(inner.valid, w) } }
			if lo + w <= inner.valid {
				return ScaledValue{ ...inner, shift: inner.shift + lo, valid: w }
			}
		}
		.add {
			for pair in [[i.a, i.b], [i.b, i.a]] {
				t := pair[0]
				other := pair[1]
				if x, c := binary_constant(f, t, .mul_hi_s) {
					if x == other && sign_extend(c, w) < 0 {
						sum := ScaledValue{ x: x, x_bits: w, signed: true, multiplier: wide(c), shift: w, valid: w }
						if sum.exact_signed(w) { return sum }
					}
				}
				inner := scaled_value(f, t, depth + 1) or { continue }
				if inner.signed || inner.valid < w || inner.x_bits != w || inner.shift < 1 || inner.shift > 100 || !inner.exact_unsigned(w) || inner.multiplier.cmp(power128(inner.shift)) >= 0 {
					continue
				}
				if difference, count := binary_constant(f, other, .lshr) {
					if count != 1 { continue }
					if x, y := binary_sources(f, difference, .sub) {
						if x == inner.x && y == t {
							return ScaledValue{ ...inner, multiplier: inner.multiplier.add(power128(inner.shift)), shift: inner.shift + 1, valid: w }
						}
					}
				}
			}
		}
		else {}
	}
	return none
}

fn resized_division(mut f Function, id int, op Op, x int, divisor u64, signed bool) Inst {
	i := f.insts[id]
	n := f.insts[x].bits
	d := rewrite_constant(mut f, id, n, divisor)
	if n == i.bits { return rewrite_binary(i, op, x, d) }
	result := rewrite_make(mut f, id, Inst{ op: op, bits: n, a: x, b: d })
	extension := if n > i.bits {
		Op.trunc
	} else if signed {
		Op.sext
	} else {
		Op.zext
	}
	return rewrite_unary(i, extension, result)
}

fn simplify_magic_division(mut f Function, id int) Inst {
	i := f.insts[id]
	w := i.bits
	if i.op in [.add, .sub] {
		for direction in 0 .. 2 {
			t := if direction == 0 { i.a } else { i.b }
			sign := if direction == 0 { i.b } else { i.a }
			shift_op := if i.op == .sub { Op.ashr } else { Op.lshr }
			z, count := binary_constant(f, sign, shift_op) or { continue }
			if count != u64(w - 1) || f.insts[z].bits != w { continue }
			scaled := scaled_value(f, t, 0) or { continue }
			if !scaled.signed || scaled.shift == 0 || !scaled.exact_signed(w) { continue }
			mut sign_of_x := z == scaled.x || (f.insts[z].op == .sext && f.insts[z].a == scaled.x)
			if other := scaled_value(f, z, 0) {
				sign_of_x = sign_of_x || (other.signed && other.x == scaled.x && other.exact_signed(w))
			}
			if !sign_of_x { continue }
			d := signed_magic_divisor(scaled.multiplier, scaled.shift, scaled.x_bits) or { continue }
			if is_power_two(d) { continue }
			divisor := if i.op == .sub && direction == 1 {
				(u64(0) - d) & width_mask(scaled.x_bits)
			} else {
				d
			}
			return resized_division(mut f, id, .sdiv, scaled.x, divisor, true)
		}
	}
	if i.op !in [.mul_hi_u, .mul_hi_s, .add, .sub, .lshr, .ashr, .trunc, .extract] { return i }
	scaled := scaled_value(f, id, 0) or { return i }
	if scaled.signed || scaled.shift == 0 || !scaled.exact_unsigned(w) { return i }
	maximum := width_mask(scaled.x_bits)
	d := unsigned_magic_divisor(scaled.multiplier, scaled.shift, maximum) or { return i }
	if d > maximum || is_power_two(d) { return i }
	return resized_division(mut f, id, .udiv, scaled.x, d, false)
}
