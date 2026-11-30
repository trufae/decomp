module ir

fn test_signature_uses_exact_normalized_names_and_types() {
	mut f := new_function('fallback', 0x1000, .sysv)
	block := f.add_block(0x1000)
	value := f.append(block, Inst{ op: .constant, bits: 32, imm: 7 })
	f.set_term(block, Term{ kind: .ret, value: value })
	supplied := Presentation{
		has_interface: true
		function_name: 'shown name'
		result:        TypeHint{ bits: 32 }
		result_reg:    0
		params:        [
			PresentedParameter{ reg: 7, name: 'rax', typ: TypeHint{ bits: 32 } },
			PresentedParameter{ reg: 6, name: 'same', typ: TypeHint{ bits: 64 } },
			PresentedParameter{ reg: 2, name: 'same', typ: TypeHint{ bits: 64 }, likely: true },
		]
	}
	shown := effective_presentation(&f, &supplied)
	declaration := signature(&f, &shown)
	assert declaration == 'uint32_t shown_name(uint32_t arg_rax, uint64_t same, uint64_t same_2 /* likely */)'
	assert emit_with(&f, &supplied).contains(declaration + '\n{')
	assert supplied.params[0].name == 'rax' && supplied.params[2].name == 'same'
	assert shown.params[0].name == 'arg_rax' && shown.params[2].name == 'same_2'
}

fn test_effective_signature_reports_withdrawn_result_choice() {
	mut f := new_function('hidden_result', 0x1000, .sysv)
	block := f.add_block(0x1000)
	a := f.append(block, Inst{ op: .entry_reg, bits: 64, reg: 7 })
	b := f.append(block, Inst{ op: .constant, bits: 64, imm: 3 })
	added := f.append(block, Inst{ op: .add, bits: 64, a: a, b: b })
	value := f.append(block, Inst{ op: .mul, bits: 64, a: added, b: b })
	f.blocks[block].register_out = []int{len: register_count, init: -1}
	f.blocks[block].register_out[0] = value
	f.blocks[block].register_out[70] = b
	f.set_term(block, Term{ kind: .ret, value: value })
	supplied := Presentation{ has_interface: true, result: TypeHint{ kind: .void_ }, result_likely: true }
	shown := effective_presentation(&f, &supplied)
	assert shown.result_regs == [0, 70] && !shown.result_likely
	declaration := signature(&f, &shown)
	assert declaration == 'fd_result hidden_result(void)'
	assert emit_with(&f, &supplied).contains(declaration + '\n{')
}

fn test_named_tail_call_keeps_owned_rendering_in_one_scope() {
	mut f := new_function('pointer_tail', 0x1000, .sysv)
	block := f.add_block(0x1000)
	site := f.add_call(CallSite{ target: 0x2000, name: 'node_${0x2000:x}' })
	f.set_term(block, Term{ kind: .tail_call, site: site, target_address: 0x2000 })
	shown := Presentation{
		has_interface: true
		result:        TypeHint{ kind: .pointer, bits: 64 }
		result_reg:    0
		calls:         {
			-1: PresentedCall{ result: TypeHint{ bits: 64 }, result_reg: 0 }
		}
	}
	first := emit_with(&f, &shown)
	second := emit_with(&f, &shown)
	assert first == second
	assert first.contains('return (void *)(uintptr_t)(node_2000()); // tail call')
}
