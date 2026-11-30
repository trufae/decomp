// SPDX-License-Identifier: MIT
module ir

fn oracle_fixture() Function {
	mut f := Function{ name: 'oracle_fixture', address: 0x1000 }
	b := f.add_block(0x1000)
	pointer := f.append(b, Inst{ op: .get_reg, bits: 64, reg: 7 })
	value := f.append(b, Inst{ op: .get_reg, bits: 64, reg: 6 })
	f.append(b, Inst{ op: .store, bits: 64, a: pointer, b: value })
	site := f.add_call(CallSite{
		target:        0x2000
		args:          [pointer, value]
		arg_regs:      [7, 6]
		writes:        [
			0,
			7,
		]
		clobbers:      [6]
		effects_known: true
	})
	call := f.append(b, Inst{ op: .call, bits: 64, imm: u64(site), address: 0x1005 })
	f.append(b, Inst{ op: .set_reg, bits: 64, reg: 0, a: call })
	second_pointer := f.append(b, Inst{ op: .get_reg, bits: 64, reg: 7 })
	loaded := f.append(b, Inst{ op: .load, bits: 64, a: pointer })
	leftover := f.append(b, Inst{ op: .get_reg, bits: 64, reg: 6 })
	second := f.add_call(CallSite{
		target:        0x3000
		args:          [second_pointer, leftover]
		arg_regs:      [
			7,
			6,
		]
		effects_known: true
	})
	f.append(b, Inst{ op: .call, bits: 64, imm: u64(second), address: 0x100a })
	effect := f.add_effect(EffectSite{ name: 'syscall', reads: [0, 7], writes: [1], reads_memory: true, writes_memory: true })
	f.append(b, Inst{ op: .unknown, bits: 0, imm: u64(effect), address: 0x100f })
	unknown_result := f.append(b, Inst{ op: .get_reg, bits: 64, reg: 1 })
	result := f.append(b, Inst{ op: .bxor, bits: 64, a: loaded, b: unknown_result })
	f.append(b, Inst{ op: .set_reg, bits: 64, reg: 0, a: result })
	f.set_term(b, Term{ kind: .ret, value: result })
	return f
}

fn test_hash_oracle_calls_unknown_effects_and_clobber_pruning() {
	before := oracle_fixture()
	mut after := before.clone()
	optimize(mut after) or { panic(err) }
	assert after.calls[1].arg_regs == [7]
	assert after.calls[1].args.len == 1
	immutable := ConstMemory(EmptyConstMemory{})
	mut skip := [register_count]bool{}
	skip[4] = true
	stats := check_equivalent(&before, &after, &EquivOptions{ runs: 96, scribble_skip: skip }, &immutable) or { panic(err) }
	assert stats.runs == 96
	assert stats.events == 96 * 5
	assert stats.step_limited == 0
	// The checker is sensitive to an effect's arguments, not just its outputs.
	mut wrong := after.clone()
	wrong.calls[0].args.reverse_in_place()
	check_equivalent(&before, &wrong, &EquivOptions{ runs: 8 }, &immutable) or {
		assert err.msg().contains('different values')
		return
	}
	assert false, 'changed call arguments went unnoticed'
}

fn store_then_trap(value u64) Function {
	mut f := Function{ name: 'store_then_trap' }
	b := f.add_block(0)
	addr := f.append(b, Inst{ op: .constant, bits: 64, imm: 0x4000 })
	stored := f.append(b, Inst{ op: .constant, bits: 64, imm: value })
	f.append(b, Inst{ op: .store, bits: 64, a: addr, b: stored })
	zero := f.append(b, Inst{ op: .constant, bits: 64, imm: 0 })
	f.append(b, Inst{ op: .udiv, bits: 64, a: stored, b: zero })
	f.set_term(b, Term{ kind: .ret, value: stored })
	return f
}

fn test_trace_preserves_observations_before_arithmetic_traps() {
	before := store_then_trap(17)
	mut after := before.clone()
	optimize(mut after) or { panic(err) }
	immutable := ConstMemory(EmptyConstMemory{})
	stats := check_equivalent(&before, &after, &EquivOptions{ runs: 4 }, &immutable) or { panic(err) }
	assert stats.events == 8
	wrong := store_then_trap(18)
	check_equivalent(&before, &wrong, &EquivOptions{ runs: 1 }, &immutable) or {
		assert err.msg().contains('stores of different values')
		return
	}
	assert false, 'matching traps hid a changed earlier store'
}

fn limit_loop(count u64, slow bool) Function {
	mut f := Function{ name: 'limit_loop' }
	entry := f.add_block(0)
	body := f.add_block(1)
	done := f.add_block(2)
	initial := f.append(entry, Inst{ op: .constant, bits: 64, imm: count })
	f.append(entry, Inst{ op: .set_reg, bits: 64, reg: 0, a: initial })
	f.set_term(entry, Term{ kind: .jump, target: body })
	value := f.append(body, Inst{ op: .get_reg, bits: 64, reg: 0 })
	one := f.append(body, Inst{ op: .constant, bits: 64, imm: 1 })
	mut next := f.append(body, Inst{ op: .sub, bits: 64, a: value, b: one })
	if slow {
		zero := f.append(body, Inst{ op: .constant, bits: 64, imm: 0 })
		for _ in 0 .. 80 { next = f.append(body, Inst{ op: .add, bits: 64, a: next, b: zero }) }
	}
	f.append(body, Inst{ op: .set_reg, bits: 64, reg: 0, a: next })
	zero := f.append(body, Inst{ op: .constant, bits: 64 })
	condition := f.append(body, Inst{ op: .ne, bits: 1, a: next, b: zero })
	f.set_term(body, Term{ kind: .branch, cond: condition, target: body, other: done })
	result := f.append(done, Inst{ op: .get_reg, bits: 64, reg: 0 })
	f.set_term(done, Term{ kind: .ret, value: result })
	return f
}

fn test_equivalence_one_sided_step_limit_reruns_and_rejects_endless_loop() {
	before := limit_loop(8, true)
	mut after := before.clone()
	optimize(mut after) or { panic(err) }
	immutable := ConstMemory(EmptyConstMemory{})
	stats := check_equivalent(&before, &after, &EquivOptions{ runs: 2, step_limit: 100 }, &immutable) or { panic(err) }
	assert stats.runs == 2
	assert stats.step_limited == 0
	mut endless := after.clone()
	for bid in 0 .. endless.blocks.len {
		if endless.blocks[bid].term.kind == .ret {
			endless.blocks[bid].term = Term{ kind: .jump, target: bid }
		}
	}
	check_equivalent(&after, &endless, &EquivOptions{ runs: 1, step_limit: 100 }, &immutable) or {
		assert err.msg().contains('does not end within')
		return
	}
	assert false, 'a newly introduced infinite loop passed the check'
}

struct ExactPointerMemory {}

fn (memory ExactPointerMemory) read_constant(address u64, bits int) ?u64 {
	if address == 0x6000 && bits == 64 { return u64(0x123456789abcdef0) }
	return none
}

fn test_whole_width_immutable_pointer_and_mutable_byte_override() {
	mut before := Function{ name: 'immutable_pointer' }
	b := before.add_block(0)
	addr := before.append(b, Inst{ op: .constant, bits: 64, imm: 0x6000 })
	value := before.append(b, Inst{ op: .load, bits: 64, a: addr })
	before.set_term(b, Term{ kind: .ret, value: value })
	immutable := ConstMemory(ExactPointerMemory{})
	mut after := before.clone()
	optimize_with(mut after, &immutable) or { panic(err) }
	check_equivalent(&before, &after, &EquivOptions{ runs: 8 }, &immutable) or { panic(err) }
	memory := {
		u64(0x6002): u8(0x55)
	}
	result := evaluate_with_memory(&before, &[]u64{}, &memory, 100, EvalOptions{}, &immutable) or { panic(err) }
	assert result.return_value == u64(0x123456789a55def0)
}

fn test_known_empty_call_preserves_registers_and_no_return_is_observable() {
	mut f := Function{ name: 'known_empty_call' }
	b := f.add_block(0)
	value := f.append(b, Inst{ op: .get_reg, bits: 64, reg: 7 })
	sid := f.add_call(CallSite{ target: 0x1000, effects_known: true, writes_memory: false })
	f.append(b, Inst{ op: .call, bits: 64, imm: u64(sid) })
	after_call := f.append(b, Inst{ op: .get_reg, bits: 64, reg: 7 })
	result := f.append(b, Inst{ op: .bxor, bits: 64, a: value, b: after_call })
	f.set_term(b, Term{ kind: .ret, value: result })
	mut optimized := f.clone()
	optimize(mut optimized) or { panic(err) }
	assert optimized.insts[optimized.blocks[optimized.entry].term.value].op == .constant
	immutable := ConstMemory(EmptyConstMemory{})
	check_equivalent(&f, &optimized, &EquivOptions{ runs: 8 }, &immutable) or { panic(err) }
	mut no_return := f.clone()
	no_return.calls[0].no_return = true
	check_equivalent(&f, &no_return, &EquivOptions{ runs: 1 }, &immutable) or {
		assert err.msg().contains('different event kinds')
		return
	}
	assert false
}

fn test_equivalence_fixed_memory_restored_after_scribbling_effect() {
	before := oracle_fixture()
	mut after := before.clone()
	optimize(mut after) or { panic(err) }
	mut checker := EquivChecker{}
	checker.add_fixed(0x1000, &[u8(1), 2, 3, 4, 5, 6, 7, 8])
	immutable := ConstMemory(EmptyConstMemory{})
	checker.check(&before, &after, &EquivOptions{
		runs:         6
		entry_values: {
			7: u64(0x1000)
		}
	}, &immutable) or { panic(err) }
}
