// Copyright (c) 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
module lift

import ir
import x86

fn extra_control(mut f ir.Function, block int, ins &x86.Instruction, name &string) bool {
	if ins.visible_count != 1 { return false }
	op := &ins.operands[0]
	address := ins.address
	if *name in ['stmxcsr', 'ldmxcsr'] {
		if op.kind != .memory || op.width != 32 { return false }
		if *name == 'ldmxcsr' {
			value := read_operand(mut f, block, op, 32, address)
			note := f.add_note('FP environment: 0x${address:x}: MXCSR is written; floating-point results assume the default rounding mode')
			f.append(block, ir.Inst{ op: .set_reg, reg: 55, a: value, bits: 32, address: address, note: note })
		} else {
			control := read_root(mut f, block, 55, 32, address)
			masked := binary(mut f, block, .band, control, constant(mut f, block, 0xffffffc0, 32, address), 32, address)
			status := f.append(block, ir.Inst{ op: .undef, bits: 32, address: address })
			low := binary(mut f, block, .band, status, constant(mut f, block, 0x3f, 32, address), 32, address)
			write_operand(mut f, block, op, binary(mut f, block, .bor, masked, low, 32, address), address)
		}
		return true
	}
	if op.kind != .reg || !op.reg.is_gpr() || op.width !in [32, 64] { return false }
	root := if name.contains('fsbase') { 56 } else { 57 }
	if name.starts_with('rd') {
		value := read_root(mut f, block, root, 64, address)
		write_operand(mut f, block, op, fit(mut f, block, value, op.width, false, address), address)
	} else {
		value := read_operand(mut f, block, op, op.width, address)
		set_root(mut f, block, root, fit(mut f, block, value, 64, false, address), 64, address)
	}
	return true
}

fn extra_move(mut f ir.Function, block int, ins &x86.Instruction, name &string) bool {
	address := ins.address
	vex := ins.encoding == .vex
	dst := &ins.operands[0]
	if *name in ['lddqu', 'movntps', 'movntpd', 'movntdq', 'movntdqa'] {
		return lift_vector_move(mut f, block, ins, name)
	}
	if *name == 'movnti' {
		if ins.visible_count != 2 || dst.kind != .memory || dst.width !in [32, 64] || ins.operands[1].kind != .reg || !ins.operands[1].reg.is_gpr() || ins.operands[1].width != dst.width {
			return false
		}
		value := read_operand(mut f, block, &ins.operands[1], dst.width, address)
		write_operand(mut f, block, dst, value, address)
		return true
	}
	if *name in ['movmskps', 'movmskpd', 'pmovmskb'] {
		if ins.visible_count != 2 || dst.kind != .reg || !dst.reg.is_gpr() || dst.width !in [
			32,
			64,
		] {
			return false
		}
		src := &ins.operands[1]
		if src.kind != .reg || vector_number(src.reg) < 0 || src.reg.width() !in [128, 256] {
			return false
		}
		bits := src.reg.width()
		element_bits := if *name == 'movmskps' {
			32
		} else if *name == 'movmskpd' {
			64
		} else {
			8
		}
		lanes := read_vector(mut f, block, src, bits, address)
		mut mask := constant(mut f, block, 0, dst.width, address)
		for i in 0 .. bits / element_bits {
			value := vector_element(mut f, block, &lanes, i, element_bits, address)
			sign := f.append(block, ir.Inst{ op: .extract, a: value, bits: 1, imm: u64(element_bits - 1), address: address })
			mask = f.append(block, ir.Inst{ op: .insert, a: mask, b: sign, bits: dst.width, imm: u64(i), address: address })
		}
		write_operand(mut f, block, dst, mask, address)
		return true
	}
	if *name in ['movlps', 'movlpd', 'movhps', 'movhpd'] {
		high := name.starts_with('movh')
		if dst.kind == .memory {
			if ins.visible_count != 2 || dst.width != 64 || !vector_operand(&ins.operands[1], 128) {
				return false
			}
			lanes := read_vector(mut f, block, &ins.operands[1], 128, address)
			write_operand(mut f, block, dst, lanes[if high { 1 } else { 0 }], address)
			return true
		}
		first, second := vector_sources(ins)
		if extra_bits(ins) != 128 || ins.visible_count != second + 1 || !vector_operand(&ins.operands[first], 128) || ins.operands[second].kind != .memory || ins.operands[second].width != 64 {
			return false
		}
		mut lanes := read_vector(mut f, block, &ins.operands[first], 128, address)
		lanes[if high { 1 } else { 0 }] = read_operand(mut f, block, &ins.operands[second], 64, address)
		write_vector(mut f, block, dst, &lanes, 128, vex, address)
		return true
	}
	if *name in ['movlhps', 'movhlps'] {
		if !extra_binary_shape(ins, 0) || extra_bits(ins) != 128 { return false }
		first, second := vector_sources(ins)
		if ins.operands[second].kind != .reg { return false }
		a := read_vector(mut f, block, &ins.operands[first], 128, address)
		b := read_vector(mut f, block, &ins.operands[second], 128, address)
		lanes := if *name == 'movlhps' { [a[0], b[0]] } else { [b[1], a[1]] }
		write_vector(mut f, block, dst, &lanes, 128, vex, address)
		return true
	}
	if ins.visible_count != 2 { return false }
	bits := extra_bits(ins)
	if bits == 0 { return false }
	element_bits := if *name == 'movddup' { 64 } else { 32 }
	needed := if *name == 'movddup' && bits == 128 { 64 } else { bits }
	if !vector_operand(&ins.operands[1], needed) { return false }
	source := read_vector(mut f, block, &ins.operands[1], needed, address)
	mut values := []int{cap: bits / element_bits}
	for i in 0 .. bits / element_bits {
		from := i / 2 * 2 + if *name == 'movshdup' { 1 } else { 0 }
		values << vector_element(mut f, block, &source, from, element_bits, address)
	}
	extra_write(mut f, block, ins, &values, element_bits)
	return true
}
