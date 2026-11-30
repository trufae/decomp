// Copyright (c) 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
// Port of fd-opt/src/simplify/known.rs: bounded known-bit abstract interpretation.
module ir

import math

pub struct KnownBits {
pub:
	zero u64
	one  u64
}

pub fn (bits KnownBits) constant() ?u64 {
	if bits.zero | bits.one == ~u64(0) { return bits.one }
	return none
}

fn unknown_bits(width int) KnownBits { return KnownBits{~width_mask(width), 0} }

fn constant_bits(value u64) KnownBits { return KnownBits{~value, value} }

fn fit_bits(bits KnownBits, width int) KnownBits {
	m := width_mask(width)
	return KnownBits{bits.zero | ~m, bits.one & m}
}

fn bit_length(value u64) int {
	mut v := value
	mut n := 0
	for v != 0 {
		n++
		v >>= 1
	}
	return n
}

fn trailing_ones(value u64) int {
	mut v := value
	mut n := 0
	for n < 64 && v & 1 != 0 {
		n++
		v >>= 1
	}
	return n
}

fn known_add(a KnownBits, b KnownBits, carry bool) KnownBits {
	hi := ~a.zero + ~b.zero + u64(carry)
	lo := a.one + b.one + u64(carry)
	carry_zero := ~(hi ^ a.zero ^ b.zero)
	carry_one := lo ^ a.one ^ b.one
	known := (a.zero | a.one) & (b.zero | b.one) & (carry_zero | carry_one)
	return KnownBits{~hi & known, lo & known}
}

// known_bits proves bits through six pure operations. It does not infer facts
// from mutable memory, phis, entry registers, floating arithmetic, or effects.
pub fn known_bits(f &Function, value int) KnownBits { return known_walk(f, value, 6) }

fn known_walk(f &Function, value int, depth int) KnownBits {
	if value < 0 || value >= f.insts.len { return unknown_bits(64) }
	i := f.insts[value]
	w := i.bits
	if w < 1 || w > 64 { return unknown_bits(64) }
	if i.op == .constant { return constant_bits(i.imm & width_mask(w)) }
	if depth == 0 || i.op !in [.copy, .band, .bor, .bxor, .bit_not, .add, .sub, .neg, .mul, .mul_hi_u,
		.udiv, .urem, .umin, .umax, .shl, .lshr, .ashr, .rol, .ror, .zext, .sext, .trunc, .extract,
		.insert, .concat, .select, .clz, .ctz, .popcount, .bswap] {
		return unknown_bits(w)
	}
	m := width_mask(w)
	a := known_walk(f, i.a, depth - 1)
	b := if i.op.arity() >= 2 { known_walk(f, i.b, depth - 1) } else { unknown_bits(w) }
	c := if i.op.arity() >= 3 { known_walk(f, i.c, depth - 1) } else { unknown_bits(w) }
	count := if i.b >= 0 && f.insts[i.b].op == .constant { f.insts[i.b].imm } else { ~u64(0) }
	count_known := i.b >= 0 && f.insts[i.b].op == .constant
	result := match i.op {
		.copy, .zext, .trunc { a }
		.band { KnownBits{a.zero | b.zero, a.one & b.one} }
		.bor { KnownBits{a.zero & b.zero, a.one | b.one} }
		.bxor {
			KnownBits{(a.zero & b.zero) | (a.one & b.one), (a.zero & b.one) | (a.one & b.zero)}
		}
		.bit_not { KnownBits{a.one, a.zero} }
		.add { known_add(a, b, false) }
		.sub { known_add(a, KnownBits{b.one, b.zero}, true) }
		.neg { known_add(constant_bits(0), KnownBits{a.one, a.zero}, true) }
		.mul {
			mut zeros := width_mask(math.min(trailing_ones(a.zero) + trailing_ones(b.zero), w)) | ~m
			amax := ~a.zero
			bmax := ~b.zero
			if bmax == 0 || amax <= ~u64(0) / bmax { zeros |= ~width_mask(bit_length(amax * bmax)) }
			KnownBits{zeros, 0}
		}
		.mul_hi_u {
			bound := eval_scalar(.mul_hi_u, w, ~a.zero, ~b.zero, 0, w, w, 0) or { m }
			KnownBits{~width_mask(bit_length(bound)), 0}
		}
		.udiv { KnownBits{~width_mask(bit_length(~a.zero / math.max(b.one, u64(1)))), 0} }
		.urem {
			bmax := ~b.zero
			bound := math.min(~a.zero, if bmax > 0 { bmax - 1 } else { u64(0) })
			KnownBits{~width_mask(bit_length(bound)), 0}
		}
		.umin { KnownBits{~width_mask(math.min(bit_length(~a.zero), bit_length(~b.zero))), 0} }
		.umax { KnownBits{~width_mask(math.max(bit_length(~a.zero), bit_length(~b.zero))), 0} }
		.shl {
			if !count_known {
				KnownBits{width_mask(math.min(trailing_ones(a.zero), w)) | ~m, 0}
			} else if count >= u64(w) {
				constant_bits(0)
			} else {
				KnownBits{(a.zero << count) | width_mask(int(count)), a.one << count}
			}
		}
		.lshr {
			if !count_known {
				KnownBits{~width_mask(bit_length(~a.zero)), 0}
			} else if count >= u64(w) {
				constant_bits(0)
			} else {
				KnownBits{((a.zero & m) >> count) | ~(m >> count), a.one >> count}
			}
		}
		.ashr {
			sign := u64(1) << (w - 1)
			if !count_known {
				if a.zero & sign != 0 {
					KnownBits{~width_mask(bit_length(~a.zero)), 0}
				} else {
					unknown_bits(w)
				}
			} else {
				shift := math.min(count, u64(w - 1))
				fill := m & ~(m >> shift)
				KnownBits{((a.zero & m) >> shift) | ~m | if a.zero & sign != 0 {
					fill
				} else {
					u64(0)
				}, (a.one >> shift) | if a.one & sign != 0 { fill } else { u64(0) }}
			}
		}
		.rol, .ror {
			if !count_known {
				unknown_bits(w)
			} else {
				z := eval_scalar(i.op, w, a.zero & m, count, 0, w, w, 0) or { 0 }
				o := eval_scalar(i.op, w, a.one, count, 0, w, w, 0) or { 0 }
				KnownBits{z | ~m, o}
			}
		}
		.sext {
			from := f.insts[i.a].bits
			sign := u64(1) << (from - 1)
			hi := m & ~width_mask(from)
			KnownBits{(a.zero & width_mask(from)) | ~m | if a.zero & sign != 0 {
				hi
			} else {
				u64(0)
			}, a.one | if a.one & sign != 0 { hi } else { u64(0) }}
		}
		.extract { KnownBits{a.zero >> i.imm, a.one >> i.imm} }
		.insert {
			field := width_mask(f.insts[i.b].bits) << i.imm
			KnownBits{(a.zero & ~field) | ((b.zero << i.imm) & field), (a.one & ~field) | (b.one << i.imm)}
		}
		.concat {
			split := f.insts[i.b].bits
			KnownBits{(a.zero << split) | (b.zero & width_mask(split)), (a.one << split) | b.one}
		}
		.select {
			if a.one & 1 != 0 {
				b
			} else if a.zero & 1 != 0 {
				c
			} else {
				KnownBits{b.zero & c.zero, b.one & c.one}
			}
		}
		.clz, .ctz, .popcount { KnownBits{~width_mask(bit_length(u64(f.insts[i.a].bits))), 0} }
		.bswap {
			z := eval_scalar(.bswap, w, a.zero & m, 0, 0, w, w, 0) or { 0 }
			o := eval_scalar(.bswap, w, a.one, 0, 0, w, w, 0) or { 0 }
			KnownBits{z | ~m, o}
		}
		else { unknown_bits(w) }
	}
	return fit_bits(result, w)
}
