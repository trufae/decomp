// SPDX-License-Identifier: MIT
// Regression cases adapted from fd-analysis/tests/stack.rs and frames.rs.
module analysis

import ir

fn frame_function(name string, abi ir.Abi) ir.Function {
	mut f := ir.new_function(name, 0x1000, abi)
	f.add_block(0x1000)
	return f
}

fn fconstant(mut f ir.Function, block int, value u64) int {
	return f.append(block, ir.Inst{ op: .constant, imm: value })
}

fn foffset(mut f ir.Function, block int, sp int, offset i64) int {
	value := fconstant(mut f, block, u64(offset))
	return f.append(block, ir.Inst{ op: .add, a: sp, b: value })
}

fn freturn(mut f ir.Function, block int, sp int, value int) {
	end := foffset(mut f, block, sp, 8)
	f.append(block, ir.Inst{ op: .set_reg, reg: 4, a: end })
	f.append(block, ir.Inst{ op: .set_reg, reg: 0, a: value })
	f.set_term(block, ir.Term{ kind: .ret, value: value })
}

fn frame_registers() []u64 {
	mut values := []u64{len: ir.register_count}
	for i in 0 .. values.len { values[i] = u64(i + 1) * 0x0102030405060708 }
	values[4] = 0x7ffd00000008
	return values
}

fn test_frame_narrow_load_is_extract_and_private_store_removed() {
	mut f := frame_function('narrow', .sysv)
	sp := f.append(0, ir.Inst{ op: .get_reg, reg: 4 })
	arg := f.append(0, ir.Inst{ op: .get_reg, reg: 7 })
	addr := foffset(mut f, 0, sp, -16)
	f.append(0, ir.Inst{ op: .store, a: addr, b: arg })
	inner := foffset(mut f, 0, sp, -12)
	load := f.append(0, ir.Inst{ op: .load, bits: 16, a: inner })
	value := f.append(0, ir.Inst{ op: .zext, a: load })
	freturn(mut f, 0, sp, value)
	before := f.clone()
	frame := analyze_stack(mut f, &StackContext{}) or { panic(err) }
	assert frame.slots.len == 1
	assert frame.slots[0].kind == .promoted
	assert frame.slots[0].offset == -16
	assert frame.stats.loads_replaced == 1
	assert frame.stats.stores_removed == 1
	assert f.insts[load].op == .extract
	assert f.insts[load].imm == 32
	assert frame.balanced
	assert frame.private_byte(-16) && frame.private_byte(-9)
	assert !frame.private_byte(-8)
	regs := frame_registers()
	mem := map[u64]u8{}
	x := ir.evaluate(&before, &regs, &mem, 1000) or { panic(err) }
	y := ir.evaluate(&f, &regs, &mem, 1000) or { panic(err) }
	assert x.return_value == y.return_value
	assert x.registers == y.registers
	checked := check_frame(&before, &f, &frame, &FrameCheckOptions{ runs: 12 }) or { panic(err) }
	assert checked.runs == 12
	assert checked.unsupported_runs == 0
}

fn test_frame_diamond_and_loop_place_slot_phis() {
	mut f := frame_function('diamond', .sysv)
	f.add_block(0x1010)
	f.add_block(0x1020)
	f.add_block(0x1030)
	sp := f.append(0, ir.Inst{ op: .get_reg, reg: 4 })
	arg := f.append(0, ir.Inst{ op: .get_reg, reg: 7 })
	zero := fconstant(mut f, 0, 0)
	cond := f.append(0, ir.Inst{ op: .ne, bits: 1, a: arg, b: zero })
	addr := foffset(mut f, 0, sp, -16)
	f.set_term(0, ir.Term{ kind: .branch, cond: cond, target: 1, other: 2 })
	left := fconstant(mut f, 1, 19)
	f.append(1, ir.Inst{ op: .store, a: addr, b: left })
	f.set_term(1, ir.Term{ kind: .jump, target: 3 })
	right := fconstant(mut f, 2, 31)
	f.append(2, ir.Inst{ op: .store, a: addr, b: right })
	f.set_term(2, ir.Term{ kind: .jump, target: 3 })
	load := f.append(3, ir.Inst{ op: .load, a: addr })
	freturn(mut f, 3, sp, load)
	before := f.clone()
	frame := analyze_stack(mut f, &StackContext{}) or { panic(err) }
	assert frame.stats.params_added == 1
	assert frame.stats.loads_replaced == 1
	assert frame.stats.stores_removed == 2
	mem := map[u64]u8{}
	for input in [u64(0), u64(1)] {
		mut regs := frame_registers()
		regs[7] = input
		x := ir.evaluate(&before, &regs, &mem, 1000) or { panic(err) }
		y := ir.evaluate(&f, &regs, &mem, 1000) or { panic(err) }
		assert x.return_value == y.return_value
	}
	mut loop := frame_function('loop', .sysv)
	loop.add_block(0x1010)
	loop.add_block(0x1020)
	lsp := loop.append(0, ir.Inst{ op: .get_reg, reg: 4 })
	la := foffset(mut loop, 0, lsp, -16)
	lz := fconstant(mut loop, 0, 0)
	loop.append(0, ir.Inst{ op: .store, a: la, b: lz })
	loop.set_term(0, ir.Term{ kind: .jump, target: 1 })
	previous := loop.append(1, ir.Inst{ op: .load, a: la })
	one := fconstant(mut loop, 1, 1)
	next := loop.append(1, ir.Inst{ op: .add, a: previous, b: one })
	loop.append(1, ir.Inst{ op: .store, a: la, b: next })
	ten := fconstant(mut loop, 1, 10)
	more := loop.append(1, ir.Inst{ op: .ult, bits: 1, a: next, b: ten })
	loop.set_term(1, ir.Term{ kind: .branch, cond: more, target: 1, other: 2 })
	result := loop.append(2, ir.Inst{ op: .load, a: la })
	freturn(mut loop, 2, lsp, result)
	lf := analyze_stack(mut loop, &StackContext{}) or { panic(err) }
	assert lf.stats.params_added == 1
	assert lf.stats.stores_removed == 2
	regs := frame_registers()
	eval := ir.evaluate(&loop, &regs, &mem, 1000) or { panic(err) }
	assert eval.return_value == 10
}

fn test_frame_mixed_stores_and_return_address_stay_memory() {
	mut f := frame_function('mixed', .sysv)
	sp := f.append(0, ir.Inst{ op: .get_reg, reg: 4 })
	arg := f.append(0, ir.Inst{ op: .get_reg, reg: 7 })
	addr := foffset(mut f, 0, sp, -16)
	f.append(0, ir.Inst{ op: .store, a: addr, b: arg })
	inner := foffset(mut f, 0, sp, -12)
	part := f.append(0, ir.Inst{ op: .trunc, bits: 32, a: arg })
	f.append(0, ir.Inst{ op: .store, bits: 32, a: inner, b: part })
	load := f.append(0, ir.Inst{ op: .load, a: addr })
	f.append(0, ir.Inst{ op: .load, a: sp })
	freturn(mut f, 0, sp, load)
	frame := analyze_stack(mut f, &StackContext{}) or { panic(err) }
	assert frame.slots[frame.slot_at(-16)].reason == .shape
	assert frame.slots[frame.slot_at(0)].reason == .return_address
	assert frame.stats.loads_replaced == 0
	assert frame.stats.stores_removed == 0
}

fn test_frame_uninitialized_and_incoming_values() {
	mut f := frame_function('inputs', .sysv)
	sp := f.append(0, ir.Inst{ op: .get_reg, reg: 4 })
	addr := foffset(mut f, 0, sp, 8)
	load := f.append(0, ir.Inst{ op: .load, a: addr })
	local := foffset(mut f, 0, sp, -16)
	undefined := f.append(0, ir.Inst{ op: .load, bits: 32, a: local })
	freturn(mut f, 0, sp, load)
	frame := analyze_stack(mut f, &StackContext{}) or { panic(err) }
	assert frame.inputs.len == 1
	assert frame.inputs[0].offset == 8
	assert frame.inputs[0].load >= 0
	assert f.insts[frame.inputs[0].load].op == .load
	assert f.insts[undefined].op == .copy
	uninit := f.insts[undefined].a
	assert f.insts[uninit].op == .undef
	assert f.insts[uninit].undef_kind == .uninitialized
}

fn test_frame_escaped_object_and_escape_floor() {
	for rule in [EscapeRule.whole_frame, .floor] {
		mut f := frame_function('escape', .sysv)
		sp := f.append(0, ir.Inst{ op: .get_reg, reg: 4 })
		low := foffset(mut f, 0, sp, -32)
		high := foffset(mut f, 0, sp, -16)
		one := fconstant(mut f, 0, 1)
		f.append(0, ir.Inst{ op: .store, a: low, b: one })
		f.append(0, ir.Inst{ op: .store, a: high, b: one })
		outside := fconstant(mut f, 0, 0x500000)
		f.append(0, ir.Inst{ op: .store, a: outside, b: high })
		value := f.append(0, ir.Inst{ op: .load, a: low })
		freturn(mut f, 0, sp, value)
		frame := analyze_stack(mut f, &StackContext{ escape_rule: rule }) or { panic(err) }
		assert frame.escaped && frame.escape_floor_known
		assert frame.slots[frame.slot_at(-16)].kind == .memory
		assert frame.slots[frame.slot_at(-32)].kind == if rule == .floor {
			SlotKind.promoted
		} else {
			SlotKind.memory
		}
	}
}

fn test_frame_call_liveness_outgoing_arguments_and_saved_register() {
	mut f := frame_function('call', .sysv)
	sp := f.append(0, ir.Inst{ op: .get_reg, reg: 4 })
	rbx := f.append(0, ir.Inst{ op: .get_reg, reg: 3 })
	arg := f.append(0, ir.Inst{ op: .get_reg, reg: 7 })
	call_sp := foffset(mut f, 0, sp, -32)
	save := foffset(mut f, 0, sp, -8)
	spill := foffset(mut f, 0, sp, -16)
	f.append(0, ir.Inst{ op: .store, a: save, b: rbx })
	f.append(0, ir.Inst{ op: .store, a: spill, b: arg })
	prepared := fconstant(mut f, 0, 42)
	f.append(0, ir.Inst{ op: .store, a: call_sp, b: prepared })
	f.append(0, ir.Inst{ op: .set_reg, reg: 4, a: call_sp })
	site := f.add_call(ir.CallSite{
		target:   0x2000
		args:     [arg]
		arg_regs: [7]
		writes:   [
			0,
			7,
		]
	})
	result := f.append(0, ir.Inst{ op: .call, imm: u64(site) })
	reload := f.append(0, ir.Inst{ op: .load, a: save })
	f.append(0, ir.Inst{ op: .set_reg, reg: 3, a: reload })
	value := f.append(0, ir.Inst{ op: .load, a: spill })
	combined := f.append(0, ir.Inst{ op: .add, a: value, b: result })
	freturn(mut f, 0, sp, combined)
	before := f.clone()
	frame := analyze_stack(mut f, &StackContext{}) or { panic(err) }
	assert frame.slots[frame.slot_at(-8)].kind == .saved
	assert frame.slots[frame.slot_at(-16)].kind == .promoted
	assert frame.preserved.contains(3)
	assert frame.balanced
	assert frame.calls.len == 1 && frame.calls[0].sp == -32
	assert frame.calls[0].area_end == -16
	assert frame.stats.stores_kept == 1
	assert frame.stack_args.len == 1
	assert frame.stack_args[0].offset == -32
	assert frame.stack_args[0].only_argument
	checked := check_frame(&before, &f, &frame, &FrameCheckOptions{ runs: 12 }) or { panic(err) }
	assert checked.runs == 12
	assert checked.unsupported_runs == 0
	mut wrong := f.clone()
	wrong.insts[frame.stack_args[0].store].op = .nop
	mut rejected := false
	check_frame(&before, &wrong, &frame, &FrameCheckOptions{ runs: 4 }) or { rejected = true }
	assert rejected
}

fn test_frame_live_below_call_stack_pointer_stays_memory() {
	mut f := frame_function('below', .sysv)
	sp := f.append(0, ir.Inst{ op: .get_reg, reg: 4 })
	addr := foffset(mut f, 0, sp, -16)
	one := fconstant(mut f, 0, 1)
	f.append(0, ir.Inst{ op: .store, a: addr, b: one })
	site := f.add_call(ir.CallSite{ target: 0x2000, writes: [0] })
	f.append(0, ir.Inst{ op: .call, imm: u64(site) })
	load := f.append(0, ir.Inst{ op: .load, a: addr })
	freturn(mut f, 0, sp, load)
	frame := analyze_stack(mut f, &StackContext{}) or { panic(err) }
	assert frame.slots[frame.slot_at(-16)].reason == .below_call
	assert frame.stats.stores_removed == 0
}

fn test_frame_aligned_base_is_reported_without_promotion() {
	mut f := frame_function('aligned', .sysv)
	sp := f.append(0, ir.Inst{ op: .get_reg, reg: 4 })
	mask := fconstant(mut f, 0, u64(-16))
	base := f.append(0, ir.Inst{ op: .band, a: sp, b: mask })
	addr := foffset(mut f, 0, base, -32)
	one := fconstant(mut f, 0, 1)
	f.append(0, ir.Inst{ op: .store, a: addr, b: one })
	load := f.append(0, ir.Inst{ op: .load, a: addr })
	freturn(mut f, 0, sp, load)
	frame := analyze_stack(mut f, &StackContext{}) or { panic(err) }
	assert frame.aligned_bases.len == 1
	assert frame.slots[0].base == 1
	assert frame.slots[0].reason == .aligned
}

fn test_frame_masked_cookie_call_is_removed_only_when_result_is_unused() {
	for used in [false, true] {
		mut f := frame_function('cookie', .win64)
		sp := f.append(0, ir.Inst{ op: .get_reg, reg: 4 })
		guard_addr := fconstant(mut f, 0, 0x5000)
		guard := f.append(0, ir.Inst{ op: .load, a: guard_addr })
		masked := f.append(0, ir.Inst{ op: .bxor, a: guard, b: sp })
		slot := foffset(mut f, 0, sp, -8)
		f.append(0, ir.Inst{ op: .store, a: slot, b: masked })
		loaded := f.append(0, ir.Inst{ op: .load, a: slot })
		unmasked := f.append(0, ir.Inst{ op: .bxor, a: loaded, b: sp })
		site := f.add_call(ir.CallSite{ target: 0x2000, args: [unmasked], arg_regs: [1], effects_known: true })
		check := f.append(0, ir.Inst{ op: .call, imm: u64(site) })
		value := if used { check } else { fconstant(mut f, 0, 42) }
		freturn(mut f, 0, sp, value)
		before := f.clone()
		context := StackContext{ canary_sources: [CanarySource{ kind: .global, address: 0x5000 }], canary_checks: [u64(0x2000)] }
		frame := analyze_stack(mut f, &context) or { panic(err) }
		assert frame.canary.found == !used
		if !used {
			assert f.insts[check].op == .nop
			assert frame.canary.has_mask && frame.canary.mask == 0
			stats := check_frame(&before, &f, &frame, &FrameCheckOptions{ runs: 8, canary_sources: context.canary_sources.clone(), canary_checks: context.canary_checks.clone() }) or { panic(err) }
			assert stats.runs == 8 && stats.unsupported_runs == 0
		}
	}
}

fn test_frame_liveness_cutoff_retains_memory() {
	mut f := frame_function('cutoff', .sysv)
	sp := f.append(0, ir.Inst{ op: .get_reg, reg: 4 })
	addr := foffset(mut f, 0, sp, -16)
	one := fconstant(mut f, 0, 1)
	f.append(0, ir.Inst{ op: .store, a: addr, b: one })
	site := f.add_call(ir.CallSite{ target: 0x2000, writes: [0] })
	f.append(0, ir.Inst{ op: .call, imm: u64(site) })
	load := f.append(0, ir.Inst{ op: .load, a: addr })
	freturn(mut f, 0, sp, load)
	frame := analyze_stack(mut f, &StackContext{ max_liveness_words: 0 }) or { panic(err) }
	assert frame.stats.cut_off
	assert frame.stats.loads_replaced == 0
	assert frame.stats.stores_removed == 0
}

fn test_intrinsic_stack_address_operands_prevent_private_slot_promotion() {
	for pure in [true, false] {
		mut f := frame_function('intrinsic_escape', .sysv)
		sp := f.append(0, ir.Inst{ op: .get_reg, reg: 4 })
		addr := foffset(mut f, 0, sp, -16)
		constant := fconstant(mut f, 0, 19)
		f.append(0, ir.Inst{ op: .store, a: addr, b: constant })
		mask := fconstant(mut f, 0, ~u64(0))
		site := f.add_intrinsic(ir.IntrinsicSite{
			name:        if pure {
				'pdep'
			} else {
				'observe_address'
			}
			args:        [addr, mask]
			result_bits: [64]
			pure:        pure
		})
		token := f.append(0, ir.Inst{ op: .intrinsic, imm: u64(site) })
		projected := f.append(0, ir.Inst{ op: .intrinsic_result, a: token })
		loaded := f.append(0, ir.Inst{ op: .load, a: addr })
		value := if pure {
			f.append(0, ir.Inst{ op: .add, a: projected, b: loaded })
		} else {
			loaded
		}
		freturn(mut f, 0, sp, value)
		frame := analyze_stack(mut f, &StackContext{})!
		assert frame.escaped
		assert frame.slots.len == 1
		assert frame.slots[0].kind == .memory
		assert frame.stats.stores_removed == 0 && frame.stats.loads_replaced == 0
	}
}
