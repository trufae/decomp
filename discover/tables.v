// Copyright (c) 2026 fast-decomp and V decomp contributors. MIT license.
module discover

import image
import x86

enum JumpValueKind {
	unknown
	constant
	table
}

// A table expression is evidence for candidate destinations only. The lifter
// compares the actual runtime target with each candidate and retains an unknown
// indirect-jump fallback, including for modified or out-of-range table entries.
struct JumpValue {
	kind   JumpValueKind
	value  u64
	width  int
	signed bool
	addend u64
}

fn add_jump_values(a JumpValue, b JumpValue) JumpValue {
	if a.kind == .constant && b.kind == .constant {
		return JumpValue{ kind: .constant, value: a.value + b.value }
	}
	if a.kind == .table && b.kind == .constant {
		return JumpValue{ ...a, addend: a.addend + b.value }
	}
	if b.kind == .table && a.kind == .constant {
		return JumpValue{ ...b, addend: b.addend + a.value }
	}
	return JumpValue{}
}

fn register_jump_value(reg x86.Register, values &[]JumpValue) JumpValue {
	root := reg.root()
	if root < 0 || root >= 16 { return JumpValue{} }
	value := (*values)[root]
	if reg.width() == 64 { return value }
	if reg.width() == 32 && value.kind == .constant {
		return JumpValue{ kind: .constant, value: value.value & 0xffffffff }
	}
	return JumpValue{}
}

fn table_memory_value(operand &x86.Operand, values &[]JumpValue, signed bool) JumpValue {
	mem := &operand.mem
	if mem.segment in [.fs, .gs] { return JumpValue{} }
	if operand.width !in [32, 64] || mem.index == .none || mem.scale != operand.width / 8 {
		return JumpValue{}
	}
	base := if mem.base == .none {
		JumpValue{ kind: .constant, value: 0 }
	} else {
		register_jump_value(mem.base, values)
	}
	if base.kind != .constant { return JumpValue{} }
	return JumpValue{ kind: .table, value: base.value + u64(mem.displacement), width: operand.width, signed: signed }
}

fn lea_jump_value(operand &x86.Operand, values &[]JumpValue) JumpValue {
	mem := &operand.mem
	if mem.has_absolute { return JumpValue{ kind: .constant, value: mem.absolute } }
	mut result := JumpValue{ kind: .constant, value: u64(mem.displacement) }
	if mem.base != .none { result = add_jump_values(result, register_jump_value(mem.base, values)) }
	if mem.index != .none {
		index := register_jump_value(mem.index, values)
		if mem.scale == 1 {
			result = add_jump_values(result, index)
		} else if index.kind == .constant {
			result = add_jump_values(result, JumpValue{ kind: .constant, value: index.value * u64(mem.scale) })
		} else {
			return JumpValue{}
		}
	}
	return result
}

fn instruction_jump_value(ins &x86.Instruction, values &[]JumpValue) JumpValue {
	if ins.visible_count < 2 || ins.operands[0].kind != .reg { return JumpValue{} }
	source := &ins.operands[1]
	if ins.mnemonic == 'lea' && source.kind == .memory { return lea_jump_value(source, values) }
	if ins.mnemonic in ['mov', 'movsxd'] {
		if source.kind == .imm { return JumpValue{ kind: .constant, value: source.immediate } }
		if source.kind == .reg { return register_jump_value(source.reg, values) }
		if source.kind == .memory {
			return table_memory_value(source, values, ins.mnemonic == 'movsxd')
		}
	}
	if ins.mnemonic == 'add' {
		left := register_jump_value(ins.operands[0].reg, values)
		right := if source.kind == .imm {
			JumpValue{ kind: .constant, value: source.immediate }
		} else if source.kind == .reg {
			register_jump_value(source.reg, values)
		} else {
			JumpValue{}
		}
		return add_jump_values(left, right)
	}
	return JumpValue{}
}

fn table_targets(img &image.Image, graph &Function, before &map[u64]int, ins &x86.Instruction) []u64 {
	if ins.visible_count < 1 { return []u64{} }
	mut sequence := []int{}
	mut address := ins.address
	for _ in 0 .. 16 {
		id := (*before)[address] or { break }
		previous := &graph.instructions[id]
		if previous.flow != .next { break }
		sequence << id
		address = previous.address
	}
	mut values := []JumpValue{len: 16}
	for pos := sequence.len - 1; pos >= 0; pos-- {
		previous := &graph.instructions[sequence[pos]]
		value := instruction_jump_value(previous, &values)
		for reg in previous.write_regs.roots() {
			if reg >= 0 && reg < 16 { values[reg] = JumpValue{} }
		}
		if previous.visible_count > 0 && previous.operands[0].kind == .reg && previous.operands[0].write {
			dest := previous.operands[0].reg
			root := dest.root()
			if root >= 0 && root < 16 && dest.width() >= 32 {
				values[root] = if dest.width() == 32 && value.kind == .constant {
					JumpValue{ ...value, value: value.value & 0xffffffff }
				} else {
					value
				}
			}
		}
	}
	operand := &ins.operands[0]
	value := if operand.kind == .memory {
		table_memory_value(operand, &values, false)
	} else if operand.kind == .reg {
		register_jump_value(operand.reg, &values)
	} else {
		JumpValue{}
	}
	if value.kind != .table { return []u64{} }
	mut targets := []u64{}
	for i in 0 .. 4096 {
		at := value.value + u64(i * (value.width / 8))
		if at < value.value { break }
		mut target := u64(0)
		if value.width == 64 {
			target = img.read_pointer(at) or { break }
		} else {
			word := img.read_u32(at) or { break }
			target = if value.signed { u64(i64(i32(word))) } else { u64(word) }
		}
		target += value.addend
		if !img.is_executable(target) { break }
		_ := decode_at(img, target) or { break }
		if target !in targets { targets << target }
	}
	// One valid pointer next to arbitrary data is weak evidence for a switch.
	if targets.len < 2 { return []u64{} }
	return targets
}
