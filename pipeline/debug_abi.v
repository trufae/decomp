// SPDX-License-Identifier: MIT
module pipeline

import analysis
import ir
import libid
import project

struct DebugArgument implements IClone {
	loc  analysis.Location
	name string
	typ  libid.DebugType
}

fn add_debug_abi_scalar(typ &libid.DebugType, mut lib project.TypeLibrary) int {
	kind := match typ.kind {
		.integer { project.CTypeKind.integer }
		.boolean { project.CTypeKind.boolean }
		.floating { project.CTypeKind.floating }
		.pointer { project.CTypeKind.pointer }
		.unknown { project.CTypeKind.void_type }
	}
	id := lib.types.len
	lib.types << project.CType{ kind: kind, bits: typ.bits, signed: typ.signed }
	return id
}

fn (s &Session) add_debug_abi_type(typ &libid.DebugType, name &string, void_ bool, mut lib project.TypeLibrary) ?int {
	if typ.kind == .integer && typ.bits == 128 {
		if lib.target_abi.is_windows() { return none }
		part := add_debug_abi_scalar(&libid.DebugType{ kind: .integer, bits: 64 }, mut lib)
		fields := [
			project.CField{ type_id: part, size: 8 },
			project.CField{ type_id: part, size: 8, offset: 8 },
		]
		return add_debug_abi_record(16, 16, fields, mut lib)
	}
	if typ.kind != .unknown || void_ { return add_debug_abi_scalar(typ, mut lib) }
	layout := s.debug.records[*name] or { return none }
	mut fields := []project.CField{cap: layout.fields.len}
	for field in layout.fields {
		id := add_debug_abi_scalar(&field.typ, mut lib)
		fields << project.CField{ name: field.name.clone(), type_id: id, offset: u64(field.offset), size: u64(field.typ.bits / 8) }
	}
	return add_debug_abi_record(u64(layout.size), u64(layout.alignment), fields, mut lib)
}

fn add_debug_abi_record(size u64, alignment u64, fields []project.CField, mut lib project.TypeLibrary) int {
	record := lib.records.len
	lib.records << project.CRecord{ fields: fields, size: size, size_known: true, alignment: alignment }
	id := lib.types.len
	lib.types << project.CType{ kind: .record, record: record }
	return id
}

fn (s &Session) debug_argument_locations(info &libid.DebugName, abi ir.Abi) []DebugArgument {
	if !info.params_known || !info.normal_calling_convention { return []DebugArgument{} }
	mut types := project.TypeLibrary{ target_abi: project_target_abi(abi) }
	result := s.add_debug_abi_type(&info.result_type, &info.result_record, info.return_type == 'void', mut types) or {
		// On ARM64, a possible indirect result uses x8 and leaves x0-x7 alone.
		if !abi.is_arm64() { return []DebugArgument{} }
		add_debug_abi_scalar(&libid.DebugType{}, mut types)
	}
	mut params := []project.CParameter{cap: info.params.len}
	for param in info.params {
		id := s.add_debug_abi_type(&param.scalar, &param.record, false, mut types) or { break }
		params << project.CParameter{ name: param.name.clone(), type_id: id }
	}
	sig := project.Signature{ params: params, return_type_id: result, variadic: info.variadic }
	placed := place_signature(&types, &sig, abi)
	mut out := []DebugArgument{cap: placed.params.len}
	for slot in placed.params {
		param := &info.params[slot.index]
		if param.scalar.kind != .unknown && param.scalar.bits <= 64 {
			out << DebugArgument{ loc: slot.loc, name: slot.name.clone(), typ: param.scalar.clone() }
			continue
		}
		mut name := slot.name.clone()
		mut typ := libid.DebugType{ bits: 64 }
		if slot.indirect {
			typ = libid.DebugType{ kind: .pointer, bits: 64, spelling: param.record + ' *', forward: param.record.clone() }
		} else if layout := s.debug.records[param.record] {
			part := if slot.part >= 0 { slot.part } else { 0 }
			if abi.is_arm64() {
				hfa, _ := arm64_hfa(&types, slot.type_id)
				if hfa > 0 && (slot.loc.kind == .stack || ir.is_vector_register(slot.loc.reg)) {
					field := &layout.fields[part]
					typ = field.typ.clone()
					if param.name.len > 0 { name = '${param.name}_${field.name}' }
				}
			}
			if typ.kind == .unknown && slot.loc.kind == .register && ir.is_vector_register(slot.loc.reg) {
				for field in layout.fields {
					if field.offset == u32(part * 8) && field.typ.kind == .floating && field.typ.bits == 64 {
						typ = field.typ.clone()
						if param.name.len > 0 { name = '${param.name}_${field.name}' }
						break
					}
				}
			}
		}
		if name == param.name && typ.kind == .unknown && name.len > 0 && slot.part == 0 {
			name = '${param.name}_0'
		}
		out << DebugArgument{ loc: slot.loc, name: name, typ: typ }
	}
	return out
}

fn (s &Session) debug_aggregate_result(info &libid.DebugName, abi ir.Abi) []int {
	mut types := project.TypeLibrary{ target_abi: project_target_abi(abi) }
	id := s.add_debug_abi_type(&info.result_type, &info.result_record, false, mut types) or { return []int{} }
	typ := project_classify(&types, id)
	if typ.kind != .record || abi == .win64 { return []int{} }
	if abi.is_arm64() {
		count, _ := arm64_hfa(&types, id)
		if count == 2 { return [ir.vector_register(abi, 0), ir.vector_register(abi, 1)] }
		if count == 0 && typ.size > 8 && typ.size <= 16 {
			return [ir.result_register(abi), ir.result_register(abi) + 1]
		}
	} else if typ.parts.len == 2 {
		mut ints := 0
		mut vectors := 0
		mut regs := []int{cap: 2}
		for floating in typ.parts {
			if floating {
				regs << ir.vector_register(abi, vectors)
				vectors++
			} else {
				regs << ints * 2 // rax, rdx.
				ints++
			}
		}
		return regs
	}
	return []int{}
}

fn (s &Session) apply_debug_call_types(target u64, abi ir.Abi, mut call ir.PresentedCall, mut shown ir.Presentation) {
	if target == 0 { return }
	info := s.typed_debug_signature(target) or { return }
	mut args := call.args.clone()
	for param in s.debug_argument_locations(&info, abi) {
		for i in 0 .. args.len {
			arg := args[i].clone()
			matches := if arg.reg >= 0 {
				param.loc.kind == .register && param.loc.reg == arg.reg
			} else {
				param.loc.kind == .stack && param.loc.offset == arg.stack_offset
			}
			if !matches || arg.unread || arg.bits > param.typ.bits || param.typ.kind == .unknown {
				continue
			}
			args[i] = ir.PresentedArgument{ ...arg, typ: debug_type_hint(&param.typ) }
			add_debug_forward(&param.typ, mut shown)
			break
		}
	}
	reg := debug_return_register(&info.result_type, abi)
	if reg >= 0 && call.result_reg == reg && call.result.kind != .void_ {
		call = ir.PresentedCall{ ...call, args: args, result: debug_type_hint(&info.result_type) }
		add_debug_forward(&info.result_type, mut shown)
	} else {
		call = ir.PresentedCall{ ...call, args: args }
	}
}
