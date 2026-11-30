// Copyright (c) 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
// fd-x86/src/intrinsics.rs: named processor operations and explicit projections.
module lift

import ir
import x86

fn emit_intrinsic(mut f ir.Function, block int, name string, args []int, result_bits []int, pure bool, address u64) []int {
	site := f.add_intrinsic(ir.IntrinsicSite{ name: name, args: args, result_bits: result_bits.clone(), pure: pure })
	token := f.append(block, ir.Inst{ op: .intrinsic, bits: 64, imm: u64(site), address: address })
	mut results := []int{cap: result_bits.len}
	for index, bits in result_bits {
		results << f.append(block, ir.Inst{ op: .intrinsic_result, bits: bits, a: token, imm: u64(index), address: address })
	}
	return results
}

fn lift_scalar_intrinsic(mut f ir.Function, block int, ins &x86.Instruction) bool {
	name := &ins.mnemonic
	address := ins.address
	if ins.locked { return false }
	match *name {
		'pause', 'lfence', 'mfence', 'sfence' {
			if ins.visible_count != 0 { return false }
			emit_intrinsic(mut f, block, name.clone(), [], [], false, address)
			return true
		}
		'cpuid' {
			if ins.visible_count != 0 { return false }
			a := read_register(mut f, block, .eax, address)
			c := read_register(mut f, block, .ecx, address)
			results := emit_intrinsic(mut f, block, 'cpuid', [a, c], [32, 32, 32, 32], false, address)
			for index, reg in [x86.Register.eax, .ebx, .ecx, .edx] {
				op := register_operand(reg)
				write_operand(mut f, block, &op, results[index], address)
			}
			return true
		}
		'rdtsc', 'rdtscp', 'xgetbv' {
			if ins.visible_count != 0 { return false }
			mut args := []int{}
			if *name == 'xgetbv' { args << read_register(mut f, block, .ecx, address) }
			bits := if *name == 'rdtscp' { [32, 32, 32] } else { [32, 32] }
			results := emit_intrinsic(mut f, block, name.clone(), args, bits, false, address)
			for index, reg in [x86.Register.eax, .edx, .ecx] {
				if index < results.len {
					op := register_operand(reg)
					write_operand(mut f, block, &op, results[index], address)
				}
			}
			return true
		}
		'rdrand', 'rdseed' {
			if !scalar_operands(ins, 1) || ins.operands[0].kind != .reg || ins.operands[0].width !in [
				16,
				32,
				64,
			] {
				return false
			}
			results := emit_intrinsic(mut f, block, name.clone(), [], [64, 1], false, address)
			write_operand(mut f, block, &ins.operands[0], results[0], address)
			set_root(mut f, block, 16, results[1], 1, address)
			zero := constant(mut f, block, 0, 1, address)
			for flag in [17, 18, 19, 20, 21] { set_root(mut f, block, flag, zero, 1, address) }
			return true
		}
		'pdep', 'pext' {
			if !scalar_operands(ins, 3) || ins.operands[0].width !in [32, 64] { return false }
			bits := ins.operands[0].width
			a := fit(mut f, block, read_operand(mut f, block, &ins.operands[1], bits, address), 64, false, address)
			b := fit(mut f, block, read_operand(mut f, block, &ins.operands[2], bits, address), 64, false, address)
			result := emit_intrinsic(mut f, block, name.clone(), [a, b], [64], true, address)
			write_operand(mut f, block, &ins.operands[0], result[0], address)
			return true
		}
		'crc32' {
			if !scalar_operands(ins, 2) || ins.operands[0].width !in [32, 64] || ins.operands[1].width !in [
				8,
				16,
				32,
				64,
			] {
				return false
			}
			a := read_operand(mut f, block, &ins.operands[0], 32, address)
			bits := ins.operands[1].width
			b := read_operand(mut f, block, &ins.operands[1], bits, address)
			result := emit_intrinsic(mut f, block, 'crc32_${bits}', [a, b], [32], true, address)
			write_operand(mut f, block, &ins.operands[0], result[0], address)
			return true
		}
		else { return false }
	}
}

fn lift_vector_intrinsic(mut f ir.Function, block int, ins &x86.Instruction) bool {
	if ins.encoding !in [.legacy, .vex] || ins.locked || ins.rep || ins.repne || ins.visible_count < 2 {
		return false
	}
	name := if ins.encoding == .vex && ins.mnemonic.starts_with('v') {
		ins.mnemonic[1..]
	} else {
		ins.mnemonic.clone()
	}
	if name !in ['pshufb', 'aesenc', 'aesenclast', 'aesdec', 'aesdeclast', 'aesimc', 'aeskeygenassist',
		'pclmulqdq', 'rcpss', 'rsqrtss', 'rcpps', 'rsqrtps'] {
		return false
	}
	dst := &ins.operands[0]
	if dst.kind != .reg || !vector_operand(dst, 128) { return false }
	bits := dst.reg.width()
	if bits !in [128, 256] { return false }
	address := ins.address
	vex := ins.encoding == .vex
	if name in ['rcpss', 'rsqrtss'] {
		if bits != 128 || ins.visible_count != (if vex { 3 } else { 2 }) { return false }
		source := &ins.operands[ins.visible_count - 1]
		if !scalar_vector_operand(source, 32) { return false }
		preserved := &ins.operands[if vex { 1 } else { 0 }]
		if !vector_operand(preserved, 128) { return false }
		mut lanes := read_vector(mut f, block, preserved, 128, address)
		value := read_vector_scalar(mut f, block, source, 32, address)
		result := emit_intrinsic(mut f, block, name.clone(), [value], [32], true, address)
		lanes[0] = f.append(block, ir.Inst{ op: .insert, bits: 64, a: lanes[0], b: result[0], imm: 0, address: address })
		write_vector(mut f, block, dst, &lanes, 128, vex, address)
		return true
	}
	if name in ['rcpps', 'rsqrtps'] {
		if ins.visible_count != 2 || !vector_operand(&ins.operands[1], bits) { return false }
		values := read_vector(mut f, block, &ins.operands[1], bits, address)
		mut results := []int{cap: bits / 64}
		for half in 0 .. bits / 128 {
			results << emit_intrinsic(mut f, block, name.clone(), [values[2 * half],
				values[2 * half + 1]], [64, 64], true, address)
		}
		write_vector(mut f, block, dst, &results, bits, vex, address)
		return true
	}
	if name in ['aesimc', 'aeskeygenassist'] {
		count := if name == 'aesimc' { 2 } else { 3 }
		if bits != 128 || ins.visible_count != count || !vector_operand(&ins.operands[1], 128) {
			return false
		}
		if count == 3 && ins.operands[2].kind != .imm { return false }
		mut args := read_vector(mut f, block, &ins.operands[1], 128, address)
		if count == 3 {
			args << constant(mut f, block, ins.operands[2].immediate & 255, 8, address)
		}
		result := emit_intrinsic(mut f, block, name.clone(), args, [64, 64], true, address)
		write_vector(mut f, block, dst, &result, 128, vex, address)
		return true
	}
	count := (if vex { 3 } else { 2 }) + (if name == 'pclmulqdq' { 1 } else { 0 })
	if ins.visible_count != count || (name != 'pshufb' && bits != 128) { return false }
	left, right := vector_sources(ins)
	if !vector_operand(&ins.operands[left], bits) || !vector_operand(&ins.operands[right], bits) {
		return false
	}
	if name == 'pclmulqdq' && ins.operands[count - 1].kind != .imm { return false }
	a := read_vector(mut f, block, &ins.operands[left], bits, address)
	b := read_vector(mut f, block, &ins.operands[right], bits, address)
	mut results := []int{cap: bits / 64}
	for half in 0 .. bits / 128 {
		mut args := [a[half * 2], a[half * 2 + 1], b[half * 2], b[half * 2 + 1]]
		if name == 'pclmulqdq' {
			args << constant(mut f, block, ins.operands[count - 1].immediate & 255, 8, address)
		}
		results << emit_intrinsic(mut f, block, name.clone(), args, [64, 64], true, address)
	}
	write_vector(mut f, block, dst, &results, bits, vex, address)
	return true
}
