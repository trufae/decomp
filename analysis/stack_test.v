// vtest vflags: -ownership
module analysis

import ir

fn test_dead_status_flags_and_preserved_direction_flag() {
	mut f := ir.new_function('flags', 0x1000, .sysv)
	b := f.add_block(0x1000)
	one := f.append(b, ir.Inst{ op: .constant, bits: 1, imm: 1 })
	zero := f.append(b, ir.Inst{ op: .constant, bits: 1 })
	cf := f.append(b, ir.Inst{ op: .set_reg, bits: 1, reg: 16, a: one })
	zf := f.append(b, ir.Inst{ op: .set_reg, bits: 1, reg: 19, a: zero })
	df := f.append(b, ir.Inst{ op: .set_reg, bits: 1, reg: 22, a: zero })
	result := f.append(b, ir.Inst{ op: .constant, imm: 42 })
	f.set_term(b, ir.Term{ kind: .ret, value: result })
	before := f.clone()
	simplify(mut f)!
	assert f.insts[cf].op == .nop
	assert f.insts[zf].op == .nop
	assert f.insts[df].op == .set_reg
	regs := []u64{len: ir.register_count}
	mem := map[u64]u8{}
	a := ir.evaluate(&before, &regs, &mem, 100)!
	b_result := ir.evaluate(&f, &regs, &mem, 100)!
	assert a.return_value == b_result.return_value
	assert a.memory == b_result.memory
	for reg in [3, 4, 5, 12, 13, 14, 15, 22] {
		assert a.registers[reg] == b_result.registers[reg]
	}
}

fn test_unknown_exit_keeps_flags() {
	mut f := ir.new_function('transfer', 0x1100, .sysv)
	b := f.add_block(0x1100)
	one := f.append(b, ir.Inst{ op: .constant, bits: 1, imm: 1 })
	cf := f.append(b, ir.Inst{ op: .set_reg, bits: 1, reg: 16, a: one })
	f.set_term(b, ir.Term{ kind: .indirect_jump })
	simplify(mut f)!
	assert f.insts[cf].op == .set_reg
}

fn test_flags_read_by_unknown_effect_are_retained() {
	mut f := ir.new_function('flag_effect', 0x1200, .sysv)
	b := f.add_block(0x1200)
	one := f.append(b, ir.Inst{ op: .constant, bits: 1, imm: 1 })
	cf := f.append(b, ir.Inst{ op: .set_reg, bits: 1, reg: 16, a: one })
	site := f.add_effect(ir.EffectSite{ name: 'opaque carry reader', reads: [16] })
	_ = f.append(b, ir.Inst{ op: .unknown, bits: 0, imm: u64(site) })
	f.set_term(b, ir.Term{ kind: .ret, value: one })
	simplify(mut f)!
	assert f.insts[cf].op == .set_reg
}

fn stack_fixture(overlap bool, unknown_writer bool, escape bool) (ir.Function, int) {
	mut f := ir.new_function('stack', 0x2000, .sysv)
	b := f.add_block(0x2000)
	sp := f.append(b, ir.Inst{ op: .get_reg, reg: 4 })
	delta := f.append(b, ir.Inst{ op: .constant, imm: 16 })
	address := f.append(b, ir.Inst{ op: .sub, a: sp, b: delta })
	value := f.append(b, ir.Inst{ op: .constant, imm: 0x1122334455667788 })
	_ = f.append(b, ir.Inst{ op: .store, a: address, b: value })
	if overlap {
		narrow := f.append(b, ir.Inst{ op: .constant, bits: 32, imm: 0xaabbccdd })
		_ = f.append(b, ir.Inst{ op: .store, bits: 32, a: address, b: narrow })
	}
	if unknown_writer {
		site := f.add_effect(ir.EffectSite{ name: 'opaque memory writer', writes_memory: true })
		_ = f.append(b, ir.Inst{ op: .unknown, bits: 0, imm: u64(site) })
	}
	if escape {
		global := f.append(b, ir.Inst{ op: .constant, imm: 0x8000 })
		_ = f.append(b, ir.Inst{ op: .store, a: global, b: address })
	}
	load := f.append(b, ir.Inst{ op: .load, a: address })
	f.set_term(b, ir.Term{ kind: .ret, value: load })
	return f, load
}

fn test_stack_forwarding_preserves_memory_and_store_trace() {
	mut f, load := stack_fixture(false, false, false)
	before := f.clone()
	simplify(mut f)!
	assert f.insts[load].op != .load
	mut regs := []u64{len: ir.register_count}
	regs[4] = 0x10000
	mem := map[u64]u8{}
	a := ir.evaluate(&before, &regs, &mem, 100)!
	b := ir.evaluate(&f, &regs, &mem, 100)!
	assert a.return_value == b.return_value
	assert a.registers == b.registers
	assert a.memory == b.memory
	assert a.stores == b.stores
}

fn test_stack_overlap_escape_and_unknown_writes_prevent_forwarding() {
	mut overlapped, overlap_load := stack_fixture(true, false, false)
	simplify(mut overlapped)!
	assert overlapped.insts[overlap_load].op == .load
	mut unknown, unknown_load := stack_fixture(false, true, false)
	simplify(mut unknown)!
	assert unknown.insts[unknown_load].op == .load
	mut escaped, escape_load := stack_fixture(false, false, true)
	simplify(mut escaped)!
	assert escaped.insts[escape_load].op == .load
}
