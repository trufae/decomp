// SPDX-License-Identifier: MIT
module ir

import strings

pub struct Presentation {
pub:
	function_name   string
	parameter_names map[int]string
	addresses       bool
}

// emit prints C-like pseudocode. Labels retain every CFG edge that has not been
// structurally proved. Calls and unknown effects remain in instruction order.
pub fn emit(f &Function) string {
	return emit_with(f, &Presentation{})
}

// emit_with applies asserted names only at display boundaries. It never changes
// operand widths, register identities, control flow, or machine semantics.
pub fn emit_with(f &Function, presentation &Presentation) string {
	verify(f) or { return '/* invalid IR: ${err.msg()} */\n' }
	mut out := strings.new_builder(f.insts.len * 32 + 256)
	name := if presentation.function_name.len > 0 {
		identifier(&presentation.function_name)
	} else {
		identifier(&f.name)
	}
	out.writeln('// 0x${f.address:x} ${name}')
	if f.effects.len > 0 {
		out.writeln('// Incomplete semantics: unsupported instructions are explicit unknown effects.')
	}
	out.writeln('// likely: argument list and return type inferred from the calling convention')
	mut params := []string{}
	mut arg_names := []string{}
	for i, reg in f.params {
		mut candidate := 'a${i + 1}'
		if chosen := presentation.parameter_names[reg] {
			if chosen.len > 0 { candidate = identifier(&chosen) }
		}
		if parameter_name_reserved(&candidate) { candidate = 'arg_${candidate}' }
		base := candidate.clone()
		mut suffix := 2
		for (candidate in arg_names) {
			candidate = '${base}_${suffix}'
			suffix++
		}
		params << 'uint64_t ${candidate}'
		arg_names << candidate
	}
	param_text := if params.len == 0 { 'void' } else { params.join(', ') }
	out.writeln('${c_type(f.result_bits)} ${name}(${param_text})')
	out.writeln('{')
	call_observed := referenced_call_registers(f)
	mut registers := []bool{len: register_count}
	mut uses := []int{len: f.insts.len}
	for inst in f.insts {
		if inst.op == .nop { continue }
		if inst.op in [.get_reg, .set_reg] { registers[inst.reg] = true }
		for j in 0 .. inst.op.arity() { uses[inst.operand(j)]++ }
		if inst.op == .call {
			for id in f.calls[int(inst.imm)].args { uses[id]++ }
			if f.calls[int(inst.imm)].indirect >= 0 { uses[f.calls[int(inst.imm)].indirect]++ }
			writes := if f.calls[int(inst.imm)].writes.len > 0 {
				f.calls[int(inst.imm)].writes.clone()
			} else {
				caller_saved_registers(f.abi)
			}
			for reg in writes { if call_observed[reg] { registers[reg] = true } }
		}
		if inst.op == .unknown {
			for reg in f.effects[int(inst.imm)].reads { registers[reg] = true }
			for reg in f.effects[int(inst.imm)].writes { registers[reg] = true }
		}
	}
	for block in f.blocks {
		if block.term.cond >= 0 { uses[block.term.cond]++ }
		if block.term.value >= 0 { uses[block.term.value]++ }
		if block.term.kind == .ret && block.term.value < 0 { registers[0] = true }
	}
	mut inline_value := []bool{len: f.insts.len}
	mut expression_depth := []int{len: f.insts.len}
	for id, inst in f.insts {
		mut depth := 1
		for j in 0 .. inst.op.arity() {
			operand := inst.operand(j)
			if operand >= id {
				depth = 100
				break
			}
			if expression_depth[operand] + 1 > depth { depth = expression_depth[operand] + 1 }
		}
		inline_value[id] = inst.op == .constant || (inst.op.is_pure() && inst.op != .undef && !inst.op.may_trap() && uses[id] == 1 && depth <= 24)
		expression_depth[id] = if inline_value[id] { depth } else { 0 }
		if inst.op.has_value() && inst.op != .nop && !inline_value[id] {
			out.writeln('    uint64_t v${id};')
		}
	}
	for reg, used in registers {
		if !used { continue }
		state_suffix := if register_bits(reg) > 64 { register_bits(reg).str() } else { '' }
		mut value := '__entry_register${state_suffix}("${register_name(reg)}")'
		for i, param in f.params {
			if param == reg {
				value = arg_names[i].clone()
				break
			}
		}
		out.writeln('    ${register_type(reg)} ${register_name(reg)} = ${value};')
	}
	if registers.any(it) || f.live_instructions() > 0 { out.writeln('') }
	if f.entry != 0 { out.writeln('    goto loc_${f.blocks[f.entry].address:x};') }
	for region in structure(f) {
		bid := region.head
		out.writeln('loc_${f.blocks[bid].address:x}:')
		condition_block := if region.kind == .do_while { region.first } else { bid }
		condition_id := f.blocks[condition_block].term.cond
		raw_condition := if condition_id >= 0 {
			expression(f, condition_id, &inline_value, 0)
		} else {
			''
		}
		condition := if region.invert { '!(${raw_condition})' } else { raw_condition.clone() }
		match region.kind {
			.plain {
				emit_body(mut out, f, bid, &inline_value, '    ', presentation.addresses, &call_observed)
				emit_term(mut out, f, bid, &inline_value, '    ', presentation.addresses)
			}
			.diamond, .conditional_return {
				emit_body(mut out, f, bid, &inline_value, '    ', presentation.addresses, &call_observed)
				emit_source_address(mut out, f.blocks[bid].term.address, presentation.addresses, '    ')
				out.writeln('    if (${condition}) {')
				emit_body(mut out, f, region.first, &inline_value, '        ', presentation.addresses, &call_observed)
				if f.blocks[region.first].term.kind == .ret {
					emit_term(mut out, f, region.first, &inline_value, '        ', presentation.addresses)
				} else {
					emit_source_address(mut out, f.blocks[region.first].term.address, presentation.addresses, '        ')
				}
				if region.kind == .diamond {
					out.writeln('    } else {')
					emit_body(mut out, f, region.second, &inline_value, '        ', presentation.addresses, &call_observed)
					if f.blocks[region.second].term.kind == .ret {
						emit_term(mut out, f, region.second, &inline_value, '        ', presentation.addresses)
					} else {
						emit_source_address(mut out, f.blocks[region.second].term.address, presentation.addresses, '        ')
					}
				}
				out.writeln('    }')
				if region.exit >= 0 {
					out.writeln('    goto loc_${f.blocks[region.exit].address:x};')
				}
			}
			.while_loop {
				out.writeln('    while (1) {')
				emit_body(mut out, f, bid, &inline_value, '        ', presentation.addresses, &call_observed)
				emit_source_address(mut out, f.blocks[bid].term.address, presentation.addresses, '        ')
				out.writeln('        if (!(${condition})) break;')
				emit_body(mut out, f, region.first, &inline_value, '        ', presentation.addresses, &call_observed)
				emit_source_address(mut out, f.blocks[region.first].term.address, presentation.addresses, '        ')
				out.writeln('    }')
				out.writeln('    goto loc_${f.blocks[region.exit].address:x};')
			}
			.self_loop, .do_while {
				out.writeln('    do {')
				emit_body(mut out, f, bid, &inline_value, '        ', presentation.addresses, &call_observed)
				if region.kind == .do_while {
					emit_source_address(mut out, f.blocks[bid].term.address, presentation.addresses, '        ')
					emit_body(mut out, f, region.first, &inline_value, '        ', presentation.addresses, &call_observed)
				}
				emit_source_address(mut out, f.blocks[condition_block].term.address, presentation.addresses, '        ')
				out.writeln('    } while (${condition});')
				out.writeln('    goto loc_${f.blocks[region.exit].address:x};')
			}
			.infinite_loop {
				out.writeln('    for (;;) {')
				emit_body(mut out, f, bid, &inline_value, '        ', presentation.addresses, &call_observed)
				emit_source_address(mut out, f.blocks[bid].term.address, presentation.addresses, '        ')
				out.writeln('    }')
			}
		}
		out.writeln('')
	}
	out.writeln('}')
	return out.str()
}

// A call's full clobber set remains in the IR. Unobserved caller-saved state
// has no source-level result, so the renderer only materializes referenced roots.
// Unresolved transfers can observe any register and retain the complete bank.
fn referenced_call_registers(f &Function) []bool {
	mut observed := []bool{len: register_count}
	for inst in f.insts {
		if inst.op == .get_reg { observed[inst.reg] = true }
		if inst.op == .unknown {
			for reg in f.effects[int(inst.imm)].reads { observed[reg] = true }
		}
	}
	for block in f.blocks {
		if block.term.kind == .ret && block.term.value < 0 { observed[0] = true }
		if block.term.kind in [.tail_call, .indirect_jump, .invalid, .unset, .trap] {
			for reg in 0 .. register_count { observed[reg] = true }
		}
	}
	return observed
}

fn emit_source_address(mut out strings.Builder, address u64, enabled bool, indent string) {
	if enabled && address != 0 { out.writeln('${indent}// 0x${address:x}') }
}

fn emit_body(mut out strings.Builder, f &Function, bid int, inline_value &[]bool, indent string, addresses bool, call_observed &[]bool) {
	for id in f.blocks[bid].instructions {
		inst := f.insts[id]
		if inst.op == .nop || inline_value[id] { continue }
		emit_source_address(mut out, inst.address, addresses, indent)
		if inst.note >= 0 { out.writeln('${indent}// ${comment_text(&f.notes[inst.note])}') }
		match inst.op {
			.set_reg {
				a := expression(f, inst.a, inline_value, 0)
				out.writeln('${indent}${register_name(inst.reg)} = ${truncate_expr(&a, inst.bits)};')
			}
			.store {
				a := expression(f, inst.a, inline_value, 0)
				b := expression(f, inst.b, inline_value, 0)
				out.writeln('${indent}__store${inst.bits}(${a}, ${b});')
			}
			.trap_if {
				a := expression(f, inst.a, inline_value, 0)
				out.writeln('${indent}if (${a}) __trap("explicit machine trap");')
			}
			.unknown {
				site := &f.effects[int(inst.imm)]
				mut call_args := []string{}
				for reg in site.reads { call_args << register_name(reg) }
				extra := if call_args.len > 0 { ', ' + call_args.join(', ') } else { '' }
				out.writeln('${indent}__unknown("${escape_string(&site.name)}"${extra});')
				if site.reads_memory || site.writes_memory {
					out.writeln('${indent}// unknown memory effects: read=${site.reads_memory}, write=${site.writes_memory}')
				}
				for reg in site.writes {
					state_suffix := if register_bits(reg) > 64 {
						register_bits(reg).str()
					} else {
						''
					}
					out.writeln('${indent}${register_name(reg)} = __unknown_register${state_suffix}("${register_name(reg)}");')
				}
			}
			.call {
				site := &f.calls[int(inst.imm)]
				mut call_args := []string{}
				for value in site.args { call_args << expression(f, value, inline_value, 0) }
				callee := if site.indirect >= 0 {
					'(*${expression(f, site.indirect, inline_value, 0)})'
				} else if site.name.len > 0 {
					identifier(&site.name)
				} else {
					'sub_${site.target:x}'
				}
				mark := if site.likely { ' /* likely arguments */' } else { '' }
				out.writeln('${indent}v${id} = ${callee}(${call_args.join(', ')});${mark}')
				writes := if site.writes.len > 0 {
					site.writes.clone()
				} else {
					caller_saved_registers(f.abi)
				}
				for reg in writes {
					if !call_observed[reg] { continue }
					if reg == 0 {
						out.writeln('${indent}rax = v${id};')
					} else {
						state_suffix := if register_bits(reg) > 64 {
							register_bits(reg).str()
						} else {
							''
						}
						out.writeln('${indent}${register_name(reg)} = __clobbered_register${state_suffix}("${register_name(reg)}");')
					}
				}
			}
			else {
				out.writeln('${indent}v${id} = ${instruction_expr(f, id, inline_value, 0)};')
			}
		}
	}
}

fn emit_term(mut out strings.Builder, f &Function, bid int, inline_value &[]bool, indent string, addresses bool) {
	term := f.blocks[bid].term
	emit_source_address(mut out, term.address, addresses, indent)
	if term.note >= 0 { out.writeln('${indent}// ${comment_text(&f.notes[term.note])}') }
	match term.kind {
		.jump { out.writeln('${indent}goto loc_${f.blocks[term.target].address:x};') }
		.branch {
			condition := expression(f, term.cond, inline_value, 0)
			out.writeln('${indent}if (${condition}) goto loc_${f.blocks[term.target].address:x};')
			out.writeln('${indent}goto loc_${f.blocks[term.other].address:x};')
		}
		.ret {
			value := if term.value >= 0 {
				expression(f, term.value, inline_value, 0)
			} else {
				'rax'
			}
			out.writeln('${indent}return ${value};')
		}
		.tail_call {
			callee := if term.value >= 0 {
				'(*${expression(f, term.value, inline_value, 0)})'
			} else {
				'sub_${term.target_address:x}'
			}
			out.writeln('${indent}return ${callee}(/* unresolved arguments */);')
		}
		.indirect_jump {
			value := if term.value >= 0 {
				expression(f, term.value, inline_value, 0)
			} else {
				'__unknown_target()'
			}
			out.writeln('${indent}__indirect_jump(${value});')
		}
		.trap { out.writeln('${indent}__trap("machine trap");') }
		.unreachable { out.writeln('${indent}__unreachable();') }
		.invalid { out.writeln('${indent}__invalid_instruction(0x${term.address:x}ULL);') }
		.unset { out.writeln('${indent}__unknown("missing terminator");') }
	}
}

fn expression(f &Function, id int, inline_value &[]bool, depth int) string {
	if id < 0 || id >= f.insts.len { return '__invalid_value()' }
	if inline_value[id] && depth < 128 { return instruction_expr(f, id, inline_value, depth + 1) }
	return 'v${id}'
}

fn instruction_expr(f &Function, id int, inline_value &[]bool, depth int) string {
	inst := f.insts[id]
	a := if inst.a >= 0 { expression(f, inst.a, inline_value, depth + 1) } else { '' }
	b := if inst.b >= 0 { expression(f, inst.b, inline_value, depth + 1) } else { '' }
	c := if inst.c >= 0 { expression(f, inst.c, inline_value, depth + 1) } else { '' }
	a_bits := if inst.a >= 0 { f.insts[inst.a].bits } else { inst.bits }
	b_bits := if inst.b >= 0 { f.insts[inst.b].bits } else { inst.bits }
	mut text := ''
	match inst.op {
		.constant {
			value := inst.imm & width_mask(inst.bits)
			return if value <= 9 { '${value}ULL' } else { '0x${value:x}ULL' }
		}
		.undef { return '__undef(0x${inst.address:x}ULL)' }
		.get_reg { text = register_name(inst.reg) }
		.copy, .zext, .trunc { text = a.clone() }
		.sext { text = '(uint64_t)__sign_extend(${a}, ${a_bits})' }
		.add { text = '(${a} + ${b})' }
		.sub { text = '(${a} - ${b})' }
		.mul { text = '(${a} * ${b})' }
		.band { text = '(${a} & ${b})' }
		.bor { text = '(${a} | ${b})' }
		.bxor { text = '(${a} ^ ${b})' }
		.neg { text = '(0ULL - ${a})' }
		.bit_not { text = '(~${a})' }
		.eq { text = '(${a} == ${b})' }
		.ne { text = '(${a} != ${b})' }
		.ult { text = '(${a} < ${b})' }
		.ule { text = '(${a} <= ${b})' }
		.ugt { text = '(${a} > ${b})' }
		.uge { text = '(${a} >= ${b})' }
		.slt { text = '(__sign_extend(${a}, ${a_bits}) < __sign_extend(${b}, ${a_bits}))' }
		.sle { text = '(__sign_extend(${a}, ${a_bits}) <= __sign_extend(${b}, ${a_bits}))' }
		.sgt { text = '(__sign_extend(${a}, ${a_bits}) > __sign_extend(${b}, ${a_bits}))' }
		.sge { text = '(__sign_extend(${a}, ${a_bits}) >= __sign_extend(${b}, ${a_bits}))' }
		.select { text = '(${a} ? ${b} : ${c})' }
		.load { return '__load${inst.bits}(${a})' }
		.extract { text = '(${a} >> ${inst.imm})' }
		.insert { text = '__insert(${a}, ${b}, ${inst.imm}, ${b_bits})' }
		.concat { text = '((${a} << ${b_bits}) | ${b})' }
		.udiv_wide, .urem_wide, .sdiv_wide, .srem_wide {
			text = '__${inst.op}(${a}, ${b}, ${c}, ${inst.bits})'
		}
		.add_carry, .add_overflow, .sub_borrow, .sub_overflow {
			text = '__${inst.op}(${a}, ${b}, ${c}, ${a_bits})'
		}
		.fsqrt { text = '__fsqrt(${a}, ${inst.bits})' }
		.sitofp, .fconvert, .fptosi_trunc, .fptosi_round {
			text = '__${inst.op}(${a}, ${a_bits}, ${inst.bits})'
		}
		.feq, .flt, .fle, .funordered { text = '__${inst.op}(${a}, ${b}, ${a_bits})' }
		.parity { text = '__parity8(${a})' }
		.bswap, .ctz, .clz, .popcount { text = '__${inst.op}(${a}, ${a_bits})' }
		else { text = '__${inst.op}(${a}, ${b}, ${inst.bits})' }
	}
	return truncate_expr(&text, inst.bits)
}

fn truncate_expr(text &string, bits int) string {
	if bits >= 64 { return (*text).clone() }
	if bits in [8, 16, 32] { return '(uint${bits}_t)(${*text})' }
	return '(${*text} & 0x${width_mask(bits):x}ULL)'
}

fn register_type(reg int) string {
	bits := register_bits(reg)
	return if bits > 64 { 'uint${bits}_t' } else { 'uint64_t' }
}

fn c_type(bits int) string {
	return if bits in [8, 16, 32, 64] { 'uint${bits}_t' } else { 'uint64_t' }
}

pub fn identifier(text &string) string {
	mut out := strings.new_builder(text.len + 1)
	for i, ch in (*text).bytes() {
		valid := (ch >= `a` && ch <= `z`) || (ch >= `A` && ch <= `Z`) || ch == `_` || (i > 0 && ch >= `0` && ch <= `9`)
		out.write_u8(if valid { ch } else { `_` })
	}
	if out.len == 0 { out.write_string('unnamed') }
	return out.str()
}

fn parameter_name_reserved(name &string) bool {
	if *name in ['auto', 'break', 'case', 'char', 'const', 'continue', 'default', 'do', 'double',
		'else', 'enum', 'extern', 'float', 'for', 'goto', 'if', 'inline', 'int', 'long', 'register',
		'restrict', 'return', 'short', 'signed', 'sizeof', 'static', 'struct', 'switch', 'typedef',
		'union', 'unsigned', 'void', 'volatile', 'while', '_Bool', '_Complex', '_Atomic'] {
		return true
	}
	for reg in 0 .. register_count { if *name == register_name(reg) { return true } }
	if name.len > 1 && (*name)[0] == `v` {
		mut all_digits := true
		for ch in (*name)[1..].bytes() { if ch < `0` || ch > `9` { all_digits = false } }
		if all_digits { return true }
	}
	return false
}

fn escape_string(text &string) string {
	return (*text).replace('\\', '\\\\').replace('"', '\\"').replace('\n', '\\n').replace('\r', '\\r').replace('\t', '\\t')
}

fn comment_text(text &string) string {
	return (*text).replace('\n', ' ').replace('\r', ' ').replace('*/', '* /')
}

pub fn dump(f &Function) string {
	return format_ir(f)
}

pub fn format_ir(f &Function) string {
	mut out := strings.new_builder(f.insts.len * 32)
	out.writeln('function ${f.name} @0x${f.address:x} ${f.abi} {')
	for bid, block in f.blocks {
		out.writeln('b${bid} @0x${block.address:x}:')
		for id in block.instructions {
			inst := f.insts[id]
			if inst.op == .nop { continue }
			mut operands := []string{}
			for j in 0 .. inst.op.arity() { operands << 'v${inst.operand(j)}' }
			if inst.op == .constant { operands << '0x${inst.imm:x}' }
			if inst.op in [.get_reg, .set_reg] { operands << register_name(inst.reg) }
			if inst.op in [.call, .unknown] { operands << 'site=${inst.imm}' }
			out.writeln('    v${id}:i${inst.bits} = ${inst.op} ${operands.join(', ')}  // 0x${inst.address:x}')
		}
		term := block.term
		match term.kind {
			.jump { out.writeln('    jump b${term.target}') }
			.branch { out.writeln('    branch v${term.cond}, b${term.target}, b${term.other}') }
			.ret { out.writeln('    return v${term.value}') }
			.tail_call { out.writeln('    tailcall 0x${term.target_address:x} v${term.value}') }
			else { out.writeln('    ${term.kind} v${term.value}') }
		}
	}
	out.writeln('}')
	return out.str()
}

// prelude documents the external operations in the pseudocode. They model the
// target's memory and machine state; output is intentionally not a runnable C ABI.
pub fn prelude() string {
	return $embed_file('prelude.h').to_string()
}
