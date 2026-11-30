// SPDX-License-Identifier: MIT
// fd-discover/x86_tables.rs: symbolic replay, alias-aware slots and guard facts.
module discover

import math.bits
import x86

fn unscaled_view(m &TableMachine, table u64, value int) TableView {
	n := m.node(value)
	return if n.kind == .shl {
		TableView{ valid: true, table: table, index: n.a, shift: n.bits }
	} else {
		TableView{ valid: true, table: table, index: value }
	}
}

fn (mut m TableMachine) memory(mem x86.Memory) MemoryValue {
	if mem.segment in [.fs, .gs] { return MemoryValue{} }
	if mem.has_absolute { return MemoryValue{ valid: true, value: m.constant(mem.absolute) } }
	mut sum := m.constant(u64(mem.displacement))
	mut base := -1
	mut index := -1
	shift := match mem.scale {
		2 { 1 }
		4 { 2 }
		8 { 3 }
		else { 0 }
	}
	if mem.base != .none {
		if !mem.base.is_gpr() { return MemoryValue{} }
		base = m.read(mem.base)
		sum = m.add(sum, base)
	}
	if mem.index != .none {
		if !mem.index.is_gpr() { return MemoryValue{} }
		index = m.read(mem.index)
		scaled := m.shl(index, shift)
		sum = m.add(sum, scaled)
	}
	if mem.address_width == 32 || (base >= 0 && mem.base.width() != 64) || (index >= 0 && mem.index.width() != 64) {
		return MemoryValue{ valid: true, value: m.zext(32, sum) }
	}
	mut view := TableView{}
	if base < 0 && index >= 0 {
		view = TableView{ valid: true, table: u64(mem.displacement), index: index, shift: shift }
	} else if base >= 0 && index >= 0 {
		x := m.node(base)
		y := m.node(index)
		if x.kind == .constant {
			view = TableView{ valid: true, table: x.value + u64(mem.displacement), index: index, shift: shift }
		} else if y.kind == .constant && shift == 0 {
			view = unscaled_view(&m, y.value + u64(mem.displacement), base)
		}
	} else if base >= 0 && m.node(base).kind != .constant {
		view = unscaled_view(&m, u64(mem.displacement), base)
	}
	return MemoryValue{ valid: true, value: sum, view: view }
}

fn (mut m TableMachine) load(address MemoryValue, size int, at u64) int {
	if !address.valid || size !in [1, 2, 4, 8] { return m.fresh() }
	affine := m.affine(address.value) or { return m.fresh() }
	for slot in m.slots { if slot.address == affine && slot.size == size { return slot.value } }
	m.serial++
	value := m.push(ValueNode{ kind: .load, a: address.value, size: size, address: at, serial: m.serial, view: address.view })
	m.slots << ValueSlot{ address: affine, size: size, value: value }
	return value
}

fn same_terms(a Affine, b Affine) bool {
	if a.len != b.len { return false }
	for i in 0 .. a.len { if a.terms[i] != b.terms[i] { return false } }
	return true
}

fn frame_affine(a Affine, sp int) bool {
	return sp >= 0 && a.len == 1 && a.terms[0] == TermValue{ value: sp }
}

fn uses_sp(a Affine, sp int) bool {
	for i in 0 .. a.len { if a.terms[i].value == sp { return true } }
	return false
}

fn (mut m TableMachine) store(address MemoryValue, size int, value int) {
	if !address.valid {
		m.slots.clear()
		return
	}
	affine := m.affine(address.value) or {
		m.slots.clear()
		return
	}
	sp := m.initial[4]
	mut keep := []ValueSlot{}
	for slot in m.slots {
		distance := i64(slot.address.constant - affine.constant)
		apart := same_terms(slot.address, affine) && (distance >= size || distance <= -i64(slot.size))
		if apart || (frame_affine(affine, sp) && !uses_sp(slot.address, sp)) || (frame_affine(slot.address, sp) && !uses_sp(affine, sp)) {
			keep << slot
		}
	}
	m.slots = keep
	if size in [1, 2, 4, 8] {
		narrow := m.zext(size * 8, value)
		m.slots << ValueSlot{ address: affine, size: size, value: narrow }
	}
}

fn (mut m TableMachine) operand(op &x86.Operand, at u64) int {
	return match op.kind {
		.reg { m.read(op.reg) }
		.imm { m.constant(op.immediate) }
		.memory {
			address := m.memory(op.mem)
			m.load(address, op.width / 8, at)
		}
		else { m.fresh() }
	}
}

fn (mut m TableMachine) assign(op &x86.Operand, value int) {
	if op.kind == .reg { m.write(op.reg, value) }
	if op.kind == .memory {
		address := m.memory(op.mem)
		m.store(address, op.width / 8, value)
	}
}

fn call_preserves(root int, win64 bool) bool {
	return root in [3, 4, 5, 12, 13, 14, 15] || (win64 && root in [6, 7])
}

fn written_fact(ins &x86.Instruction, root int) RegFact {
	if ins.visible_count == 0 || ins.operands[0].kind != .reg { return RegFact{} }
	dst := ins.operands[0].reg
	if !dst.is_gpr() || dst.root() != root || dst.width() !in [32, 64] { return RegFact{} }
	if ins.mnemonic == 'lea' && ins.visible_count > 1 && ins.operands[1].mem.has_absolute && dst.width() == 64 {
		return RegFact{ kind: .constant, value: ins.operands[1].mem.absolute }
	}
	if ins.mnemonic == 'mov' && ins.visible_count > 1 && ins.operands[1].kind == .imm {
		return RegFact{ kind: .constant, value: ins.operands[1].immediate & low_mask(dst.width()) }
	}
	if ins.mnemonic == 'xor' && ins.visible_count > 1 && ins.operands[1].kind == .reg && ins.operands[1].reg == dst {
		return RegFact{ kind: .constant }
	}
	if ins.mnemonic == 'movzx' && ins.visible_count > 1 {
		return RegFact{ kind: .zero_extended, bits: ins.operands[1].width }
	}
	if ins.mnemonic in ['bsf', 'bsr'] { return RegFact{} }
	if dst.width() == 32 { return RegFact{ kind: .zero_extended, bits: 32 } }
	return RegFact{}
}

fn (mut m TableMachine) unmodelled(ins &x86.Instruction) {
	if ins.flow in [.call, .indirect_call] {
		for root in 0 .. 16 { if !call_preserves(root, m.win64) { m.regs[root] = m.fresh() } }
		m.returned << m.regs[0]
		m.slots.clear()
		m.flags = Compare{}
		return
	}
	for root in 0 .. 16 {
		if !ins.write_regs.contains(root) { continue }
		mut always := true
		for op in ins.operands {
			if op.kind == .reg && op.reg.root() == root && op.conditional_write { always = false }
		}
		fresh := m.fresh()
		fact := if always { written_fact(ins, root) } else { RegFact{} }
		m.regs[root] = match fact.kind {
			.constant { m.constant(fact.value) }
			.zero_extended { m.zext(fact.bits, fresh) }
			.unknown { fresh }
		}
	}
	if ins.writes_memory { m.slots.clear() }
	if ins.flags_written != 0 || ins.flags_undefined != 0 { m.flags = Compare{} }
}

fn (mut m TableMachine) step(ins &x86.Instruction) {
	if ins.mnemonic in ['nop', 'endbr64', 'prefetch', 'prefetchw', 'prefetcht0', 'prefetchnta'] {
		return
	}
	dest := ins.visible_count > 0 && ins.operands[0].kind == .reg && ins.operands[0].reg.is_gpr()
	if ins.mnemonic == 'mov' && ins.visible_count == 2 && (dest || ins.operands[0].kind == .memory) {
		value := m.operand(&ins.operands[1], ins.address)
		m.assign(&ins.operands[0], value)
		return
	}
	if ins.mnemonic in ['movzx', 'movsx', 'movsxd'] && dest && ins.visible_count >= 2 {
		source := m.operand(&ins.operands[1], ins.address)
		value := if ins.mnemonic == 'movzx' {
			m.zext(ins.operands[1].width, source)
		} else {
			m.sext(ins.operands[1].width, source)
		}
		m.write(ins.operands[0].reg, value)
		return
	}
	if ins.mnemonic == 'lea' && dest && ins.visible_count >= 2 {
		addr := m.memory(ins.operands[1].mem)
		value := if addr.valid { addr.value } else { m.fresh() }
		m.write(ins.operands[0].reg, value)
		return
	}
	if ins.mnemonic in ['add', 'sub', 'cmp'] && ins.visible_count >= 2 && (dest || ins.mnemonic == 'cmp') {
		width := ins.operands[0].width
		left := m.operand(&ins.operands[0], ins.address)
		right := m.operand(&ins.operands[1], ins.address)
		n := m.node(right)
		c := n.value & low_mask(width)
		m.flags = if ins.mnemonic in ['sub', 'cmp'] && n.kind == .constant {
			Compare{ valid: true, value: left, constant: c, width: width }
		} else {
			Compare{}
		}
		if ins.mnemonic == 'cmp' { return }
		result := if ins.mnemonic == 'add' {
			m.add(left, right)
		} else if n.kind == .constant {
			m.add_const(left, u64(0) - c)
		} else {
			m.fresh()
		}
		value := m.zext(width, result)
		m.write(ins.operands[0].reg, value)
		return
	}
	if ins.mnemonic == 'and' && dest && ins.visible_count >= 2 && ins.operands[1].kind == .imm {
		keep := ins.operands[1].immediate & low_mask(ins.operands[0].width)
		source := m.read(ins.operands[0].reg)
		mut value := -1
		if keep & (keep + 1) == 0 {
			value = m.zext(bits.ones_count_64(keep), source)
		} else {
			value = m.fresh()
			m.facts << BoundFact{ value: value, bound: ValueBound{ max: keep } }
		}
		m.flags = Compare{}
		m.write(ins.operands[0].reg, value)
		return
	}
	if ins.mnemonic in ['shl', 'sal', 'shr'] && dest && ins.visible_count >= 2 && ins.operands[1].kind == .imm {
		width := ins.operands[0].width
		source := m.read(ins.operands[0].reg)
		shift := int(ins.operands[1].immediate) & if width == 64 { 63 } else { 31 }
		mut value := -1
		if ins.mnemonic == 'shr' {
			value = m.fresh()
			if b := m.bound(source) {
				m.facts << BoundFact{ value: value, bound: ValueBound{ max: b.max >> shift } }
			}
		} else {
			shifted := m.shl(source, shift)
			value = m.zext(width, shifted)
		}
		m.flags = Compare{}
		m.write(ins.operands[0].reg, value)
		return
	}
	if ins.mnemonic == 'xor' && dest && ins.visible_count >= 2 && ins.operands[1].kind == .reg && ins.operands[0].reg == ins.operands[1].reg {
		zero := m.constant(0)
		m.flags = Compare{}
		m.write(ins.operands[0].reg, zero)
		return
	}
	if ins.mnemonic == 'cdqe' {
		low := m.read(.eax)
		value := m.sext(32, low)
		m.write(.rax, value)
		return
	}
	if ins.mnemonic == 'push' && ins.visible_count == 1 && ins.operand_width != 16 {
		value := m.operand(&ins.operands[0], ins.address)
		old := m.reg(4)
		sp := m.add_const(old, ~u64(7))
		m.regs[4] = sp
		m.store(MemoryValue{ valid: true, value: sp }, 8, value)
		return
	}
	if ins.mnemonic == 'pop' && dest && ins.operands[0].width == 64 {
		sp := m.reg(4)
		value := m.load(MemoryValue{ valid: true, value: sp }, 8, ins.address)
		m.regs[4] = m.add_const(sp, 8)
		m.write(ins.operands[0].reg, value)
		return
	}
	m.unmodelled(ins)
}

fn (mut m TableMachine) guard(ins &x86.Instruction, taken bool) {
	if !m.flags.valid { return }
	name := &ins.mnemonic
	unsigned := (!taken && *name in ['ja', 'jnbe', 'jae', 'jnb', 'jnc', 'jne', 'jnz']) || (taken && *name in [
		'jbe',
		'jna',
		'jb',
		'jnae',
		'jc',
		'je',
		'jz',
	])
	signed := (!taken && *name in ['jg', 'jnle', 'jge', 'jnl']) || (taken && *name in [
		'jle',
		'jng',
		'jl',
		'jnge',
	])
	if !unsigned && !signed { return }
	strict := (!taken && *name in ['jae', 'jnb', 'jnc', 'jge', 'jnl']) || (taken && *name in [
		'jb',
		'jnae',
		'jc',
		'jl',
		'jnge',
	])
	value := m.flags.value
	c := m.flags.constant
	if signed {
		bound := m.bound(value) or { return }
		if bound.max > low_mask(m.flags.width - 1) || c > low_mask(m.flags.width - 1) { return }
	}
	if strict && c == 0 { return }
	maximum := if strict { c - 1 } else { c }
	m.facts << BoundFact{ value: value, bound: ValueBound{ max: maximum, guarded: true } }
	n := m.node(value)
	if n.kind == .zext {
		wide := m.node(n.a)
		if wide.kind == .sext && wide.bits <= n.bits && maximum <= low_mask(n.bits - 1) {
			m.facts << BoundFact{ value: n.a, bound: ValueBound{ max: maximum, guarded: true } }
		}
	}
}
