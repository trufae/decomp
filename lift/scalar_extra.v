// Copyright (c) 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
// Remaining fd-x86/src/sem_int.rs families, in the source's sequential memory model.
module lift

import ir
import x86

fn lift_scalar_extra(mut f ir.Function, block int, ins &x86.Instruction) bool {
	if lift_scalar_intrinsic(mut f, block, ins) { return true }
	if ins.rep || ins.repne { return false }
	if ins.locked && ins.mnemonic !in ['cmpxchg8b', 'cmpxchg16b'] { return false }
	match ins.mnemonic {
		'enter' { return lift_enter(mut f, block, ins) }
		'cmpxchg8b', 'cmpxchg16b' { return lift_cmpxchg_wide(mut f, block, ins) }
		'bextr', 'bzhi' { return lift_bmi_extract(mut f, block, ins) }
		'lahf', 'sahf' { return lift_high_flags(mut f, block, ins) }
		'movbe' {
			if !scalar_operands(ins, 2) || ins.operands[0].width !in [16, 32, 64] { return false }
			bits := ins.operands[0].width
			value := read_operand(mut f, block, &ins.operands[1], bits, ins.address)
			result := unary(mut f, block, .bswap, value, bits, ins.address)
			write_operand(mut f, block, &ins.operands[0], result, ins.address)
			return true
		}
		'xlat', 'xlatb' {
			for operand in ins.operands {
				if operand.kind == .memory && operand.mem.base in [.rbx, .ebx] && operand.mem.index == .al {
					pointer := memory_address(mut f, block, &operand, ins.address)
					value := unary(mut f, block, .load, pointer, 8, ins.address)
					dst := register_operand(.al)
					write_operand(mut f, block, &dst, value, ins.address)
					return true
				}
			}
			return false
		}
		'prefetch', 'prefetchw', 'prefetchwt1', 'prefetchnta', 'prefetcht0', 'prefetcht1',
		'prefetcht2' {
			// Hints neither access memory nor fault on the hinted address.
			return true
		}
		'clflush', 'clflushopt' {
			// The upstream model omits faults from an otherwise unused cache-line
			// read. Keep the same state semantics; no cache state exists in the IR.
			return true
		}
		else { return false }
	}
}

fn extra_push(mut f ir.Function, block int, value int, address u64) {
	sp := read_root(mut f, block, 4, 64, address)
	eight := constant(mut f, block, 8, 64, address)
	next := binary(mut f, block, .sub, sp, eight, 64, address)
	binary(mut f, block, .store, next, value, 64, address)
	set_root(mut f, block, 4, next, 64, address)
}

fn lift_enter(mut f ir.Function, block int, ins &x86.Instruction) bool {
	if ins.operand_width != 64 || ins.visible_count != 2 || ins.operands[0].kind != .imm || ins.operands[1].kind != .imm {
		return false
	}
	address := ins.address
	level := int(ins.operands[1].immediate & 31)
	mut bp := read_root(mut f, block, 5, 64, address)
	extra_push(mut f, block, bp, address)
	frame := read_root(mut f, block, 4, 64, address)
	if level > 0 {
		eight := constant(mut f, block, 8, 64, address)
		for _ in 1 .. level {
			bp = binary(mut f, block, .sub, bp, eight, 64, address)
			link := unary(mut f, block, .load, bp, 64, address)
			extra_push(mut f, block, link, address)
		}
		extra_push(mut f, block, frame, address)
	}
	set_root(mut f, block, 5, frame, 64, address)
	sp := read_root(mut f, block, 4, 64, address)
	size := constant(mut f, block, ins.operands[0].immediate & 0xffff, 64, address)
	set_root(mut f, block, 4, binary(mut f, block, .sub, sp, size, 64, address), 64, address)
	return true
}

fn lift_high_flags(mut f ir.Function, block int, ins &x86.Instruction) bool {
	if ins.visible_count != 0 { return false }
	address := ins.address
	if ins.mnemonic == 'sahf' {
		value := read_register(mut f, block, .ah, address)
		for index, bit in [0, 2, 4, 6, 7] {
			flag := f.append(block, ir.Inst{ op: .extract, bits: 1, a: value, imm: u64(bit), address: address })
			set_root(mut f, block, 16 + index, flag, 1, address)
		}
	} else {
		mut value := constant(mut f, block, 2, 8, address)
		for index, bit in [0, 2, 4, 6, 7] {
			flag := read_root(mut f, block, 16 + index, 1, address)
			value = f.append(block, ir.Inst{ op: .insert, bits: 8, a: value, b: flag, imm: u64(bit), address: address })
		}
		dst := register_operand(.ah)
		write_operand(mut f, block, &dst, value, address)
	}
	return true
}

fn lift_bmi_extract(mut f ir.Function, block int, ins &x86.Instruction) bool {
	if !scalar_operands(ins, 3) || ins.operands[0].width !in [32, 64] { return false }
	address := ins.address
	bits := ins.operands[0].width
	source := read_operand(mut f, block, &ins.operands[1], bits, address)
	control := read_operand(mut f, block, &ins.operands[2], bits, address)
	index := fit(mut f, block, control, 8, false, address)
	one := constant(mut f, block, 1, bits, address)
	zero := constant(mut f, block, 0, bits, address)
	mut result := -1
	mut carry := constant(mut f, block, 0, 1, address)
	if ins.mnemonic == 'bextr' {
		length := f.append(block, ir.Inst{ op: .extract, bits: 8, a: control, imm: 8, address: address })
		start := fit(mut f, block, index, bits, false, address)
		count := fit(mut f, block, length, bits, false, address)
		shifted := binary(mut f, block, .lshr, source, start, bits, address)
		high := binary(mut f, block, .shl, one, count, bits, address)
		mask := binary(mut f, block, .sub, high, one, bits, address)
		result = binary(mut f, block, .band, shifted, mask, bits, address)
	} else {
		count := fit(mut f, block, index, bits, false, address)
		width := constant(mut f, block, u64(bits), bits, address)
		carry = binary(mut f, block, .ule, width, count, 1, address)
		high := binary(mut f, block, .shl, one, count, bits, address)
		mask := binary(mut f, block, .sub, high, one, bits, address)
		masked := binary(mut f, block, .band, source, mask, bits, address)
		result = select_value(mut f, block, carry, source, masked, bits, address)
	}
	write_operand(mut f, block, &ins.operands[0], result, address)
	set_root(mut f, block, 16, carry, 1, address)
	set_root(mut f, block, 19, binary(mut f, block, .eq, result, zero, 1, address), 1, address)
	sign := f.append(block, ir.Inst{ op: .extract, bits: 1, a: result, imm: u64(bits - 1), address: address })
	set_root(mut f, block, 20, sign, 1, address)
	set_root(mut f, block, 21, constant(mut f, block, 0, 1, address), 1, address)
	for flag_index, bit in [0, 2, 4, 6, 7, 11] {
		if ins.flags_undefined & (u32(1) << bit) != 0 {
			undefined_flag(mut f, block, 16 + flag_index, address)
		}
	}
	return true
}

fn lift_cmpxchg_wide(mut f ir.Function, block int, ins &x86.Instruction) bool {
	if ins.visible_count != 1 || ins.operands[0].kind != .memory { return false }
	bits := ins.operands[0].width
	if bits !in [64, 128] { return false }
	half := bits / 2
	address := ins.address
	pointer := memory_address(mut f, block, &ins.operands[0], address)
	if bits == 128 {
		low_address := binary(mut f, block, .band, pointer, constant(mut f, block, 15, 64, address), 64, address)
		bad := binary(mut f, block, .ne, low_address, constant(mut f, block, 0, 64, address), 1, address)
		f.append(block, ir.Inst{ op: .trap_if, bits: 1, a: bad, address: address })
	}
	upper_pointer := binary(mut f, block, .add, pointer, constant(mut f, block, u64(half / 8), 64, address), 64, address)
	low := unary(mut f, block, .load, pointer, half, address)
	high := unary(mut f, block, .load, upper_pointer, half, address)
	old_low := read_root(mut f, block, 0, 64, address)
	old_high := read_root(mut f, block, 2, 64, address)
	expect_low := fit(mut f, block, old_low, half, false, address)
	expect_high := fit(mut f, block, old_high, half, false, address)
	eq_low := binary(mut f, block, .eq, low, expect_low, 1, address)
	eq_high := binary(mut f, block, .eq, high, expect_high, 1, address)
	equal := binary(mut f, block, .band, eq_low, eq_high, 1, address)
	new_low := fit(mut f, block, read_root(mut f, block, 3, 64, address), half, false, address)
	new_high := fit(mut f, block, read_root(mut f, block, 1, 64, address), half, false, address)
	store_low := select_value(mut f, block, equal, new_low, low, half, address)
	store_high := select_value(mut f, block, equal, new_high, high, half, address)
	binary(mut f, block, .store, pointer, store_low, half, address)
	binary(mut f, block, .store, upper_pointer, store_high, half, address)
	loaded_low := fit(mut f, block, low, 64, false, address)
	loaded_high := fit(mut f, block, high, 64, false, address)
	set_root(mut f, block, 0, select_value(mut f, block, equal, old_low, loaded_low, 64, address), 64, address)
	set_root(mut f, block, 2, select_value(mut f, block, equal, old_high, loaded_high, 64, address), 64, address)
	set_root(mut f, block, 19, equal, 1, address)
	return true
}
