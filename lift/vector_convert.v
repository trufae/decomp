// SPDX-License-Identifier: MIT
module lift

import ir
import x86

fn lift_vector_convert(mut f ir.Function, block int, ins &x86.Instruction, name &string) bool {
	if *name in ['cvtsi2ss', 'cvtsi2sd', 'cvtss2sd', 'cvtsd2ss'] {
		count := if ins.encoding == .vex { 3 } else { 2 }
		if ins.visible_count != count { return false }
		dst := &ins.operands[0]
		src := &ins.operands[count - 1]
		integer := name.starts_with('cvtsi')
		result_bits := if name.ends_with('ss') { 32 } else { 64 }
		input_bits := if integer {
			src.width
		} else if *name == 'cvtss2sd' {
			32
		} else {
			64
		}
		base_index := if ins.encoding == .vex { 1 } else { 0 }
		if !vector_operand(dst, 128) || dst.kind != .reg || !vector_operand(&ins.operands[base_index], 128) {
			return false
		}
		if integer {
			if input_bits !in [32, 64] || (src.kind != .memory && !(src.kind == .reg && src.reg.is_gpr())) {
				return false
			}
		} else if !scalar_vector_operand(src, input_bits) {
			return false
		}
		value := if integer {
			read_operand(mut f, block, src, input_bits, ins.address)
		} else {
			read_vector_scalar(mut f, block, src, input_bits, ins.address)
		}
		result := unary(mut f, block, if integer { ir.Op.sitofp } else { ir.Op.fconvert }, value, result_bits, ins.address)
		mut lanes := read_vector(mut f, block, &ins.operands[base_index], 128, ins.address)
		lanes[0] = if result_bits == 64 {
			result
		} else {
			f.append(block, ir.Inst{ op: .insert, bits: 64, a: lanes[0], b: result, address: ins.address })
		}
		write_vector(mut f, block, dst, &lanes, 128, ins.encoding == .vex, ins.address)
		return true
	}
	if *name in ['cvtss2si', 'cvtsd2si', 'cvttss2si', 'cvttsd2si'] {
		if ins.visible_count != 2 { return false }
		dst := &ins.operands[0]
		src := &ins.operands[1]
		input_bits := if name.contains('ss') { 32 } else { 64 }
		if dst.kind != .reg || !dst.reg.is_gpr() || dst.width !in [32, 64] || !scalar_vector_operand(src, input_bits) {
			return false
		}
		value := read_vector_scalar(mut f, block, src, input_bits, ins.address)
		result := unary(mut f, block, if name.starts_with('cvtt') {
			ir.Op.fptosi_trunc
		} else {
			ir.Op.fptosi_round
		}, value, dst.width, ins.address)
		write_operand(mut f, block, dst, result, ins.address)
		return true
	}
	if *name !in ['cvtdq2ps', 'cvtps2dq', 'cvttps2dq', 'cvtps2pd', 'cvtdq2pd', 'cvtpd2ps', 'cvtpd2dq',
		'cvttpd2dq'] || ins.visible_count != 2 {
		return false
	}
	dst := &ins.operands[0]
	src := &ins.operands[1]
	dest_bits := dst.reg.width()
	if dst.kind != .reg || dest_bits !in [128, 256] || !vector_operand(dst, dest_bits) {
		return false
	}
	input_element_bits := if name.contains('pd2') { 64 } else { 32 }
	output_element_bits := if name.ends_with('pd') { 64 } else { 32 }
	source_bits := if input_element_bits == 32 && output_element_bits == 64 {
		dest_bits / 2
	} else if input_element_bits == 64 {
		if src.kind == .reg { src.reg.width() } else { src.width }
	} else {
		dest_bits
	}
	if source_bits !in [64, 128, 256] || !vector_operand(src, source_bits) { return false }
	if input_element_bits == 64 && dest_bits != 128 { return false }
	input := read_vector(mut f, block, src, source_bits, ins.address)
	mut values := []int{}
	op := if name.starts_with('cvtdq') {
		ir.Op.sitofp
	} else if name.ends_with('dq') {
		if name.starts_with('cvtt') { ir.Op.fptosi_trunc } else { ir.Op.fptosi_round }
	} else {
		ir.Op.fconvert
	}
	for i in 0 .. source_bits / input_element_bits {
		value := vector_element(mut f, block, &input, i, input_element_bits, ins.address)
		values << unary(mut f, block, op, value, output_element_bits, ins.address)
	}
	for values.len < dest_bits / output_element_bits {
		values << constant(mut f, block, 0, output_element_bits, ins.address)
	}
	lanes := join_vector_elements(mut f, block, &values, output_element_bits, ins.address)
	write_vector(mut f, block, dst, &lanes, dest_bits, ins.encoding == .vex, ins.address)
	return true
}
