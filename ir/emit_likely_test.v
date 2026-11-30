module ir

fn test_likely_void_cannot_hide_arithmetic_chain() {
	mut f := new_function('hidden_result', 0x1000, .sysv)
	b := f.add_block(0x1000)
	x := f.append(b, Inst{ op: .entry_reg, bits: 64, reg: 7 })
	c := f.append(b, Inst{ op: .constant, bits: 64, imm: 7 })
	a := f.append(b, Inst{ op: .add, bits: 64, a: x, b: c })
	y := f.append(b, Inst{ op: .mul, bits: 64, a: a, b: c })
	f.blocks[b].register_out = []int{len: register_count, init: -1}
	f.blocks[b].register_out[0] = y
	f.blocks[b].register_out[70] = c
	f.set_term(b, Term{ kind: .ret, value: y })
	mut shown := Presentation{ has_interface: true, result: TypeHint{ kind: .void_ }, result_likely: true }
	if _ := check_likely(&f, &shown) {
		assert false, 'likely void hid arithmetic'
	}
	decision := protect_likely(&f, mut shown)
	assert decision.result && decision.calls.len == 0
	assert shown.result_regs == [0, 70]
	_ := check_likely(&f, &shown)!
	text := emit_with(&f, &shown)
	assert text.contains('fd_result hidden_result') && text.contains('fd_make_result(')
}

fn test_likely_call_withdrawal_is_selective() {
	mut f := new_function('hidden_argument', 0, .sysv)
	b := f.add_block(0)
	x := f.append(b, Inst{ op: .entry_reg, bits: 64, reg: 7 })
	y := f.append(b, Inst{ op: .entry_reg, bits: 64, reg: 6 })
	c := f.append(b, Inst{ op: .constant, bits: 64, imm: 3 })
	a := f.append(b, Inst{ op: .add, bits: 64, a: x, b: c })
	chain := f.append(b, Inst{ op: .mul, bits: 64, a: a, b: c })
	single := f.append(b, Inst{ op: .add, bits: 64, a: y, b: c })
	first := f.add_call(CallSite{ target: 0x100, args: [chain], arg_regs: [7], writes: [0], effects_known: true })
	call1 := f.append(b, Inst{ op: .call, bits: 64, imm: u64(first) })
	second := f.add_call(CallSite{ target: 0x200, args: [single], arg_regs: [7], writes: [0], effects_known: true })
	call2 := f.append(b, Inst{ op: .call, bits: 64, imm: u64(second) })
	f.set_term(b, Term{ kind: .ret, value: c })
	mut shown := Presentation{
		has_interface: true
		result:        TypeHint{ kind: .void_ }
		calls:         {
			call1: PresentedCall{ likely: true }
			call2: PresentedCall{ likely: true }
		}
	}
	decision := protect_likely(&f, mut shown)
	assert decision.calls == [call1]
	assert shown.calls[call1].args[0].value == chain
	assert shown.calls[call2].likely && shown.calls[call2].args.len == 0
	_ := check_likely(&f, &shown)!
}

fn test_unused_load_and_address_are_allowed_by_p7() {
	mut f := new_function('hidden_load', 0, .sysv)
	b := f.add_block(0)
	x := f.append(b, Inst{ op: .entry_reg, bits: 64, reg: 7 })
	c := f.append(b, Inst{ op: .constant, bits: 64, imm: 8 })
	a := f.append(b, Inst{ op: .add, bits: 64, a: x, b: c })
	y := f.append(b, Inst{ op: .load, bits: 64, a: a })
	f.blocks[b].register_out = []int{len: register_count, init: -1}
	f.blocks[b].register_out[0] = y
	f.set_term(b, Term{ kind: .ret, value: y })
	shown := Presentation{ has_interface: true, result: TypeHint{ kind: .void_ }, result_likely: true }
	verdict := check_likely(&f, &shown)!
	assert verdict.hidden.len == 0
}
