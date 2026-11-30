// Copyright (c) 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
module lift

import ir
import x86

fn extra_integer(mut f ir.Function, block int, ins &x86.Instruction, name &string) bool {
	if *name in ['ptest', 'testps', 'testpd'] { return extra_test_vector(mut f, block, ins, name) }
	if name.starts_with('pextr') || *name == 'extractps' || name.starts_with('pinsr') {
		return extra_integer_lane(mut f, block, ins, name)
	}
	if name.starts_with('pmov') { return extra_extend(mut f, block, ins, name) }
	if *name in ['psllw', 'pslld', 'psllq', 'psrlw', 'psrld', 'psrlq', 'psraw', 'psrad'] {
		return extra_shift(mut f, block, ins, name)
	}
	if name.starts_with('pack') { return extra_pack(mut f, block, ins, name) }
	if name.starts_with('phadd') || name.starts_with('phsub') {
		return extra_horizontal(mut f, block, ins, name)
	}
	if *name in ['pmuludq', 'pmuldq', 'pmaddwd', 'pmaddubsw', 'pmulhrsw', 'psadbw'] {
		return extra_multiply(mut f, block, ins, name)
	}
	bits := extra_bits(ins)
	if bits == 0 { return false }
	absolute := name.starts_with('pabs')
	if absolute {
		if ins.visible_count != 2 || !vector_operand(&ins.operands[1], bits) { return false }
	} else if !extra_binary_shape(ins, 0) {
		return false
	}
	first, second := vector_sources(ins)
	address := ins.address
	element_bits := extra_element_bits(name)
	a := read_vector(mut f, block, &ins.operands[if absolute { 1 } else { first }], bits, address)
	b := if absolute {
		[]int{}
	} else {
		read_vector(mut f, block, &ins.operands[second], bits, address)
	}
	mut values := []int{cap: bits / element_bits}
	for i in 0 .. bits / element_bits {
		x := vector_element(mut f, block, &a, i, element_bits, address)
		if absolute {
			negative := unary(mut f, block, .neg, x, element_bits, address)
			values << binary(mut f, block, .smax, x, negative, element_bits, address)
			continue
		}
		y := vector_element(mut f, block, &b, i, element_bits, address)
		if name.starts_with('padd') || name.starts_with('psub') {
			values << extra_saturate(mut f, block, x, y, element_bits, !name.contains('us'), name.starts_with('psub'), address)
		} else if name.starts_with('psign') {
			zero := constant(mut f, block, 0, element_bits, address)
			negative := binary(mut f, block, .slt, y, zero, 1, address)
			negated := unary(mut f, block, .neg, x, element_bits, address)
			picked := select_value(mut f, block, negative, negated, x, element_bits, address)
			nonzero := binary(mut f, block, .ne, y, zero, 1, address)
			values << select_value(mut f, block, nonzero, picked, zero, element_bits, address)
		} else {
			op := if *name == 'pmulhw' {
				ir.Op.mul_hi_s
			} else if *name == 'pmulhuw' {
				ir.Op.mul_hi_u
			} else if name.starts_with('psll') {
				ir.Op.shl
			} else if name.starts_with('psrl') {
				ir.Op.lshr
			} else {
				ir.Op.ashr
			}
			values << binary(mut f, block, op, x, y, element_bits, address)
		}
	}
	extra_write(mut f, block, ins, &values, element_bits)
	return true
}

fn extra_shift(mut f ir.Function, block int, ins &x86.Instruction, name &string) bool {
	bits := extra_bits(ins)
	first, second := vector_sources(ins)
	if bits == 0 || ins.visible_count != second + 1 || !vector_operand(&ins.operands[first], bits) {
		return false
	}
	count_op := &ins.operands[second]
	if count_op.kind != .imm && !vector_operand(count_op, 128) { return false }
	address := ins.address
	input := read_vector(mut f, block, &ins.operands[first], bits, address)
	count := if count_op.kind == .imm {
		constant(mut f, block, count_op.immediate & 255, 8, address)
	} else {
		read_vector_scalar(mut f, block, count_op, 64, address)
	}
	element_bits := extra_element_bits(name)
	op := if name.starts_with('psll') {
		ir.Op.shl
	} else if name.starts_with('psrl') {
		ir.Op.lshr
	} else {
		ir.Op.ashr
	}
	mut values := []int{cap: bits / element_bits}
	for i in 0 .. bits / element_bits {
		x := vector_element(mut f, block, &input, i, element_bits, address)
		values << binary(mut f, block, op, x, count, element_bits, address)
	}
	extra_write(mut f, block, ins, &values, element_bits)
	return true
}

fn extra_pack(mut f ir.Function, block int, ins &x86.Instruction, name &string) bool {
	if !extra_binary_shape(ins, 0) { return false }
	bits := extra_bits(ins)
	first, second := vector_sources(ins)
	address := ins.address
	to_bits := if name.ends_with('wb') { 8 } else { 16 }
	from_bits := 2 * to_bits
	a := read_vector(mut f, block, &ins.operands[first], bits, address)
	b := read_vector(mut f, block, &ins.operands[second], bits, address)
	mut values := []int{cap: bits / to_bits}
	per_half := 128 / from_bits
	for half in 0 .. bits / 128 {
		for source in 0 .. 2 {
			for i in 0 .. per_half {
				x := if source == 0 {
					vector_element(mut f, block, &a, half * per_half + i, from_bits, address)
				} else {
					vector_element(mut f, block, &b, half * per_half + i, from_bits, address)
				}
				values << extra_clamp(mut f, block, x, to_bits, name.starts_with('packss'), address)
			}
		}
	}
	extra_write(mut f, block, ins, &values, to_bits)
	return true
}

fn extra_extend(mut f ir.Function, block int, ins &x86.Instruction, name &string) bool {
	bits := extra_bits(ins)
	if bits == 0 || ins.visible_count != 2 { return false }
	from_bits := if name.ends_with('bw') || name.ends_with('bd') || name.ends_with('bq') {
		8
	} else if name.ends_with('wd') || name.ends_with('wq') {
		16
	} else {
		32
	}
	to_bits := if name.ends_with('w') {
		16
	} else if name.ends_with('d') {
		32
	} else {
		64
	}
	needed := bits / to_bits * from_bits
	if !vector_operand(&ins.operands[1], needed) { return false }
	address := ins.address
	input := extra_read_low(mut f, block, &ins.operands[1], needed, address)
	mut values := []int{cap: bits / to_bits}
	for i in 0 .. bits / to_bits {
		x := vector_element(mut f, block, &input, i, from_bits, address)
		values << fit(mut f, block, x, to_bits, name.starts_with('pmovsx'), address)
	}
	extra_write(mut f, block, ins, &values, to_bits)
	return true
}

fn extra_horizontal(mut f ir.Function, block int, ins &x86.Instruction, name &string) bool {
	if !extra_binary_shape(ins, 0) { return false }
	bits := extra_bits(ins)
	element_bits := extra_element_bits(name)
	per_half := 128 / element_bits
	first, second := vector_sources(ins)
	address := ins.address
	a := read_vector(mut f, block, &ins.operands[first], bits, address)
	b := read_vector(mut f, block, &ins.operands[second], bits, address)
	mut values := []int{cap: bits / element_bits}
	for half in 0 .. bits / 128 {
		for source in 0 .. 2 {
			for i in 0 .. per_half / 2 {
				at := half * per_half + 2 * i
				x := if source == 0 {
					vector_element(mut f, block, &a, at, element_bits, address)
				} else {
					vector_element(mut f, block, &b, at, element_bits, address)
				}
				y := if source == 0 {
					vector_element(mut f, block, &a, at + 1, element_bits, address)
				} else {
					vector_element(mut f, block, &b, at + 1, element_bits, address)
				}
				values << if name.ends_with('sw') {
					extra_saturate(mut f, block, x, y, element_bits, true, name.starts_with('phsub'), address)
				} else {
					binary(mut f, block, if name.starts_with('phsub') {
						ir.Op.sub
					} else {
						ir.Op.add
					}, x, y, element_bits, address)
				}
			}
		}
	}
	extra_write(mut f, block, ins, &values, element_bits)
	return true
}

fn extra_multiply(mut f ir.Function, block int, ins &x86.Instruction, name &string) bool {
	if !extra_binary_shape(ins, 0) { return false }
	bits := extra_bits(ins)
	first, second := vector_sources(ins)
	address := ins.address
	a := read_vector(mut f, block, &ins.operands[first], bits, address)
	b := read_vector(mut f, block, &ins.operands[second], bits, address)
	result_bits := if *name in ['pmuldq', 'pmuludq', 'psadbw'] {
		64
	} else if *name == 'pmaddwd' {
		32
	} else {
		16
	}
	mut values := []int{cap: bits / result_bits}
	for i in 0 .. bits / result_bits {
		if *name in ['pmuldq', 'pmuludq'] {
			x := vector_element(mut f, block, &a, 2 * i, 32, address)
			y := vector_element(mut f, block, &b, 2 * i, 32, address)
			sx := fit(mut f, block, x, 64, *name == 'pmuldq', address)
			sy := fit(mut f, block, y, 64, *name == 'pmuldq', address)
			values << binary(mut f, block, .mul, sx, sy, 64, address)
		} else if *name in ['pmaddwd', 'pmaddubsw'] {
			element_bits := if *name == 'pmaddwd' { 16 } else { 8 }
			mut products := []int{cap: 2}
			for j in 0 .. 2 {
				x := vector_element(mut f, block, &a, 2 * i + j, element_bits, address)
				y := vector_element(mut f, block, &b, 2 * i + j, element_bits, address)
				sx := fit(mut f, block, x, 32, *name == 'pmaddwd', address)
				sy := fit(mut f, block, y, 32, true, address)
				products << binary(mut f, block, .mul, sx, sy, 32, address)
			}
			sum := binary(mut f, block, .add, products[0], products[1], 32, address)
			values << if *name == 'pmaddwd' {
				sum
			} else {
				extra_clamp(mut f, block, sum, 16, true, address)
			}
		} else if *name == 'pmulhrsw' {
			x := vector_element(mut f, block, &a, i, 16, address)
			y := vector_element(mut f, block, &b, i, 16, address)
			sx := fit(mut f, block, x, 32, true, address)
			sy := fit(mut f, block, y, 32, true, address)
			product := binary(mut f, block, .mul, sx, sy, 32, address)
			rounded := binary(mut f, block, .add, product, constant(mut f, block, 0x4000, 32, address), 32, address)
			scaled := binary(mut f, block, .ashr, rounded, constant(mut f, block, 15, 8, address), 32, address)
			values << fit(mut f, block, scaled, 16, false, address)
		} else {
			mut sum := constant(mut f, block, 0, 64, address)
			for j in 0 .. 8 {
				x := vector_element(mut f, block, &a, 8 * i + j, 8, address)
				y := vector_element(mut f, block, &b, 8 * i + j, 8, address)
				high := binary(mut f, block, .umax, x, y, 8, address)
				low := binary(mut f, block, .umin, x, y, 8, address)
				delta := binary(mut f, block, .sub, high, low, 8, address)
				sum = binary(mut f, block, .add, sum, fit(mut f, block, delta, 64, false, address), 64, address)
			}
			values << sum
		}
	}
	extra_write(mut f, block, ins, &values, result_bits)
	return true
}

fn extra_integer_lane(mut f ir.Function, block int, ins &x86.Instruction, name &string) bool {
	if !extra_immediate(ins) { return false }
	element_bits := if *name == 'extractps' { 32 } else { extra_element_bits(name) }
	address := ins.address
	lane := int(ins.operands[ins.visible_count - 1].immediate & u64(128 / element_bits - 1))
	dst := &ins.operands[0]
	if name.starts_with('pextr') || *name == 'extractps' {
		if ins.visible_count != 3 || ins.operands[1].kind != .reg || !vector_operand(&ins.operands[1], 128) {
			return false
		}
		if dst.kind == .reg {
			if !dst.reg.is_gpr() || dst.width < element_bits || dst.width !in [32, 64] {
				return false
			}
		} else if dst.kind != .memory || dst.width != element_bits {
			return false
		}
		input := read_vector(mut f, block, &ins.operands[1], 128, address)
		value := vector_element(mut f, block, &input, lane, element_bits, address)
		write_operand(mut f, block, dst, fit(mut f, block, value, dst.width, false, address), address)
		return true
	}
	first, second := vector_sources(ins)
	if extra_bits(ins) != 128 || ins.visible_count != second + 2 || !vector_operand(&ins.operands[first], 128) {
		return false
	}
	src := &ins.operands[second]
	if src.kind == .reg {
		if !src.reg.is_gpr() || src.width < element_bits { return false }
	} else if src.kind != .memory || src.width != element_bits {
		return false
	}
	mut lanes := read_vector(mut f, block, &ins.operands[first], 128, address)
	value := read_operand(mut f, block, src, element_bits, address)
	at := lane * element_bits / 64
	lanes[at] = if element_bits == 64 {
		value
	} else {
		f.append(block, ir.Inst{ op: .insert, a: lanes[at], b: value, bits: 64, imm: u64(lane * element_bits % 64), address: address })
	}
	write_vector(mut f, block, dst, &lanes, 128, ins.encoding == .vex, address)
	return true
}

fn extra_test_vector(mut f ir.Function, block int, ins &x86.Instruction, name &string) bool {
	bits := extra_bits(ins)
	if ins.visible_count != 2 || bits == 0 || !vector_operand(&ins.operands[1], bits) || (*name != 'ptest' && ins.encoding != .vex) {
		return false
	}
	address := ins.address
	a := read_vector(mut f, block, &ins.operands[0], bits, address)
	b := read_vector(mut f, block, &ins.operands[1], bits, address)
	mask := constant(mut f, block, if *name == 'testps' {
		u64(0x8000000080000000)
	} else if *name == 'testpd' {
		u64(0x8000000000000000)
	} else {
		~u64(0)
	}, 64, address)
	mut both := constant(mut f, block, 0, 64, address)
	mut only_b := constant(mut f, block, 0, 64, address)
	for i in 0 .. bits / 64 {
		intersect := binary(mut f, block, .band, a[i], b[i], 64, address)
		complement := unary(mut f, block, .bit_not, a[i], 64, address)
		other := binary(mut f, block, .band, complement, b[i], 64, address)
		both = binary(mut f, block, .bor, both, binary(mut f, block, .band, intersect, mask, 64, address), 64, address)
		only_b = binary(mut f, block, .bor, only_b, binary(mut f, block, .band, other, mask, 64, address), 64, address)
	}
	zero := constant(mut f, block, 0, 64, address)
	set_root(mut f, block, 19, binary(mut f, block, .eq, both, zero, 1, address), 1, address)
	set_root(mut f, block, 16, binary(mut f, block, .eq, only_b, zero, 1, address), 1, address)
	clear := constant(mut f, block, 0, 1, address)
	for flag in [17, 18, 20, 21] { set_root(mut f, block, flag, clear, 1, address) }
	return true
}
