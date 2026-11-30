// Copyright (c) 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
// Integer division and SIMD cases from fd-opt/src/gen.rs.
module ir

// Multiplier low bits, whether it needs a 65th bit, and shift after multiply-high.
pub fn unsigned_division_magic(divisor u64, bits int) ?(u64, bool, int) {
	if divisor < 2 || bits < 2 || bits > 64 || divisor > width_mask(bits) { return none }
	for shift in 0 .. bits + 1 {
		if bits + shift >= 128 { break }
		power := power128(bits + shift)
		q, r := power.quo_rem(wide(divisor))
		m := q.add_64(u64(!r.is_zero()))
		product := checked_product(m, wide(divisor)) or { continue }
		if product.sub(power).cmp(power128(shift)) <= 0 {
			return m.lo & width_mask(bits), m.rsh(u32(bits)).lo != 0, shift
		}
	}
	return none
}

pub fn signed_division_magic(divisor u64, bits int) ?(u64, int) {
	if divisor < 2 || bits < 3 || bits > 64 || divisor >= u64(1) << (bits - 1) { return none }
	for shift in 0 .. bits {
		power := power128(bits + shift)
		q, _ := power.quo_rem(wide(divisor))
		m := q.add_64(1)
		product := checked_product(m, wide(divisor)) or { continue }
		if product.sub(power).cmp(power128(shift + 1)) <= 0 {
			return m.lo & width_mask(bits), shift
		}
	}
	return none
}

fn (mut g FunctionGenerator) plain_division() {
	bits := g.choose([32, 64])
	a_reg := g.gpr()
	dst := g.gpr()
	a := g.read(a_reg, bits)
	b := g.operand(bits)
	ops := [Op.udiv, .sdiv, .urem, .srem]
	op := ops[g.rng.below(ops.len)]
	result := if bits == 32 && g.rng.chance(30) {
		signed := (op in [.sdiv, .srem]) != g.rng.chance(10)
		wide_a := g.unary(if signed { Op.sext } else { Op.zext }, 64, a)
		wide_b := g.unary(if signed { Op.sext } else { Op.zext }, 64, b)
		wide_result := g.binary(op, wide_a, wide_b)
		g.unary(.trunc, bits, wide_result)
	} else {
		g.binary(op, a, b)
	}
	if g.rng.chance(80) { g.write(dst, result) }
}

fn (mut g FunctionGenerator) division_pair() {
	bits := g.choose([32, 64])
	a_reg := g.gpr()
	b_reg := g.gpr()
	a := g.read(a_reg, bits)
	b := if g.rng.chance(25) { g.immediate(bits) } else { g.read(b_reg, bits) }
	signed := g.rng.chance(50)
	div := if signed { Op.sdiv } else { Op.udiv }
	rem := if signed { Op.srem } else { Op.urem }
	swap := g.rng.chance(50)
	first := g.binary(if swap { rem } else { div }, a, b)
	if g.rng.chance(40) {
		addr := g.address_value()
		g.emit(Inst{ op: .store, bits: bits, a: addr, b: a })
	}
	second := g.binary(if swap { div } else { rem }, a, b)
	first_dst := g.gpr()
	second_dst := g.gpr()
	if g.rng.chance(60) { g.write(first_dst, first) }
	if g.rng.chance(60) { g.write(second_dst, second) }
}

fn (mut g FunctionGenerator) wide_division() {
	bits := g.choose([32, 64])
	signed := g.rng.chance(50)
	if g.rng.chance(75) {
		lo := g.read(0, bits)
		hi := if signed {
			count := g.number(8, u64(bits - 1))
			g.binary(.ashr, lo, count)
		} else {
			g.number(bits, 0)
		}
		g.write(2, hi)
		g.next_address()
	}
	divisor_reg := g.gpr()
	divisor := if g.rng.chance(20) { g.immediate(bits) } else { g.read(divisor_reg, bits) }
	hi := g.read(2, bits)
	lo := g.read(0, bits)
	div := if signed { Op.sdiv_wide } else { Op.udiv_wide }
	rem := if signed { Op.srem_wide } else { Op.urem_wide }
	rem_first := g.rng.chance(30)
	early_rem := if rem_first {
		g.emit(Inst{ op: rem, bits: bits, a: hi, b: lo, c: divisor })
	} else {
		-1
	}
	quotient := g.emit(Inst{ op: div, bits: bits, a: hi, b: lo, c: divisor })
	remainder := if rem_first {
		early_rem
	} else {
		g.emit(Inst{ op: rem, bits: bits, a: hi, b: lo, c: divisor })
	}
	g.write(0, quotient)
	g.write(2, remainder)
}

fn (mut g FunctionGenerator) magic_division() {
	bits := g.choose([32, 64])
	signed := g.rng.chance(50)
	d := match g.rng.below(4) {
		0 {
			values := [u64(3), 5, 6, 7, 9, 10, 12, 100, 1000]
			values[g.rng.below(values.len)]
		}
		1 { u64(2 + g.rng.below(60)) }
		2 { u64(2) + g.rng.next() % 100000 }
		else { u64(2) + g.rng.next() % ((u64(1) << (bits - 2)) - 2) }
	}
	wrong := g.rng.chance(12)
	src := g.gpr()
	x := g.read(src, bits)
	mut quotient := -1
	if signed {
		original, shift := signed_division_magic(d, bits) or { return }
		m := if wrong { original ^ (u64(1) << g.rng.below(bits - 1)) } else { original }
		negative := m >> (bits - 1) != 0
		mut high := -1
		if bits == 32 && !negative && g.rng.chance(50) {
			wide_x := g.unary(.sext, 64, x)
			magic := g.number(64, m)
			product := g.binary(.mul, wide_x, magic)
			count := g.number(8, u64(32 + shift))
			shifted := g.binary(.ashr, product, count)
			high = g.unary(.trunc, bits, shifted)
		} else {
			magic := g.number(bits, m)
			high = g.binary(.mul_hi_s, x, magic)
			if negative { high = g.binary(.add, high, x) }
			if shift > 0 {
				count := g.number(8, u64(shift))
				high = g.binary(.ashr, high, count)
			}
		}
		top := g.number(8, u64(bits - 1))
		quotient = match g.rng.below(3) {
			0 {
				sign := g.binary(.ashr, x, top)
				g.binary(.sub, high, sign)
			}
			1 {
				sign := g.binary(.lshr, x, top)
				g.binary(.add, high, sign)
			}
			else {
				sign := g.binary(.lshr, high, top)
				g.binary(.add, high, sign)
			}
		}
	} else {
		original, extra, shift := unsigned_division_magic(d, bits) or { return }
		m := if wrong { original ^ (u64(1) << g.rng.below(bits)) } else { original }
		if !extra {
			if bits == 32 && g.rng.chance(50) {
				wide_x := g.unary(.zext, 64, x)
				magic := g.number(64, m)
				product := g.binary(.mul, wide_x, magic)
				count := g.number(8, u64(32 + shift))
				shifted := g.binary(.lshr, product, count)
				quotient = g.unary(.trunc, bits, shifted)
			} else {
				magic := g.number(bits, m)
				high := g.binary(.mul_hi_u, x, magic)
				count := g.number(8, u64(shift))
				quotient = g.binary(.lshr, high, count)
			}
		} else {
			magic := g.number(bits, m)
			high := g.binary(.mul_hi_u, x, magic)
			difference := g.binary(.sub, x, high)
			one := g.number(8, 1)
			half := g.binary(.lshr, difference, one)
			sum := g.binary(.add, half, high)
			count := g.number(8, u64(if shift > 0 { shift - 1 } else { 0 }))
			quotient = g.binary(.lshr, sum, count)
		}
	}
	result := if g.rng.chance(35) {
		divisor := g.number(bits, d)
		back := g.binary(.mul, quotient, divisor)
		g.binary(.sub, x, back)
	} else {
		quotient
	}
	dst := g.gpr()
	g.write(dst, result)
}

fn (mut g FunctionGenerator) float_instruction() {
	bits := g.choose([32, 64])
	a_reg := 70 + 4 * g.rng.below(16)
	b_reg := 70 + 4 * g.rng.below(16)
	a_root := g.read(a_reg, 64)
	b_root := g.read(b_reg, 64)
	a := if bits == 64 { a_root } else { g.unary(.trunc, bits, a_root) }
	b := if bits == 64 { b_root } else { g.unary(.trunc, bits, b_root) }
	which := g.rng.below(6)
	if which < 2 {
		unordered := g.binary(.funordered, a, b)
		equal := g.binary(.feq, a, b)
		less := g.binary(.flt, a, b)
		zf := g.binary(.bor, unordered, equal)
		cf := g.binary(.bor, unordered, less)
		clear := g.number(1, 0)
		g.write(19, zf)
		g.write(16, cf)
		g.write(20, unordered)
		g.write(21, clear)
	} else if which == 2 {
		dst := g.gpr()
		value := g.unary(.fptosi_trunc, 32, a)
		g.write(dst, value)
	} else {
		mut value := -1
		if which == 3 {
			src := g.gpr()
			integer := g.read(src, 32)
			value = g.unary(.sitofp, bits, integer)
		} else {
			op := g.rng.below(5)
			if op == 4 {
				less := g.binary(.flt, a, b)
				value = g.emit(Inst{ op: .select, bits: bits, a: less, b: a, c: b })
			} else {
				ops := [Op.fadd, .fsub, .fmul, .fdiv]
				value = g.binary(ops[op], a, b)
			}
		}
		merged := if bits == 64 {
			value
		} else {
			g.emit(Inst{ op: .insert, bits: 64, a: a_root, b: value })
		}
		g.write(a_reg, merged)
	}
}

fn (mut g FunctionGenerator) vector_instruction() {
	a_reg := 70 + 4 * g.rng.below(16)
	b_reg := 70 + 4 * g.rng.below(16)
	a := [g.read(a_reg, 64), g.read(a_reg + 1, 64)]
	b := if g.rng.chance(15) { a.clone() } else { [g.read(b_reg, 64), g.read(b_reg + 1, 64)] }
	lane := g.choose([8, 16, 32, 64])
	which := g.rng.below(8)
	if which == 6 {
		src := g.gpr()
		value := g.read(src, 64)
		zero := g.number(64, 0)
		g.write(a_reg, value)
		g.write(a_reg + 1, zero)
		return
	}
	if which == 7 {
		value := a[g.rng.below(2)]
		dst := g.gpr()
		g.write(dst, value)
		return
	}
	mut output := [g.number(64, 0), g.number(64, 0)]
	if which == 5 {
		selectors := [g.rng.below(8), 1, 255, g.rng.below(8)]
		for index, selector in selectors {
			value := if selector == 255 {
				g.number(32, 0)
			} else {
				root := if selector < 4 { a[selector / 2] } else { b[(selector - 4) / 2] }
				g.emit(Inst{ op: .extract, bits: 32, a: root, imm: u64((selector % 2) * 32) })
			}
			part := index / 2
			output[part] = g.emit(Inst{ op: .insert, bits: 64, a: output[part], b: value, imm: u64((index % 2) * 32) })
		}
	} else if which in [2, 3] {
		for part in 0 .. 2 {
			output[part] = g.binary(if which == 2 { Op.bxor } else { Op.band }, a[part], b[part])
		}
	} else {
		for index in 0 .. 128 / lane {
			part := index * lane / 64
			offset := index * lane % 64
			x := if lane == 64 {
				a[part]
			} else {
				g.emit(Inst{ op: .extract, bits: lane, a: a[part], imm: u64(offset) })
			}
			y := if lane == 64 {
				b[part]
			} else {
				g.emit(Inst{ op: .extract, bits: lane, a: b[part], imm: u64(offset) })
			}
			value := if which == 4 {
				equal := g.binary(.eq, x, y)
				g.unary(.sext, lane, equal)
			} else {
				g.binary(if which == 0 { Op.add } else { Op.sub }, x, y)
			}
			output[part] = if lane == 64 {
				value
			} else {
				g.emit(Inst{ op: .insert, bits: 64, a: output[part], b: value, imm: u64(offset) })
			}
		}
	}
	g.write(a_reg, output[0])
	g.write(a_reg + 1, output[1])
}
