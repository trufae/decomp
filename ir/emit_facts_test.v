module ir

fn test_typed_signature_fields_and_raw_bit_conversions() {
	mut f := new_function('read_field', 0x1000, .sysv)
	b := f.add_block(0x1000)
	p := f.append(b, Inst{ op: .entry_reg, bits: 64, reg: 7 })
	o := f.append(b, Inst{ op: .constant, bits: 64, imm: 8 })
	a := f.append(b, Inst{ op: .add, bits: 64, a: p, b: o })
	x := f.append(b, Inst{ op: .load, bits: 32, a: a })
	f.set_term(b, Term{ kind: .ret, value: x })
	f.params = [7]
	hint := TypeHint{ kind: .pointer, bits: 64, structure: 0, name: 'Node' }
	shown := Presentation{
		has_interface: true
		params:        [PresentedParameter{ reg: 7, name: 'node', typ: hint.clone() }]
		result:        TypeHint{ kind: .float_, bits: 32 }
		value_types:   {
			p: hint.clone()
		}
		structures:    [PresentedStruct{ name: 'Node', size: 16, fields: [PresentedField{ offset: 8, bits: 32, name: 'weight' }] }]
	}
	text := emit_with(&f, &shown)
	assert text.contains('float read_field(struct Node * node)')
	assert text.contains('uint8_t pad_0[8]')
	assert text.contains('->weight')
	assert text.contains('return fd_float32(')
	assert text.contains('(uint64_t)(uintptr_t)(node)')
}

fn test_statement_oracle_checks_calls_unknowns_and_intrinsics() {
	mut f := new_function('effects', 0, .sysv)
	b := f.add_block(0)
	arg := f.append(b, Inst{ op: .entry_reg, bits: 64, reg: 7 })
	site := f.add_call(CallSite{ target: 0x100, args: [arg], arg_regs: [7], writes: [0], clobbers: [1], effects_known: true })
	f.append(b, Inst{ op: .call, bits: 64, imm: u64(site) })
	value := f.append(b, Inst{ op: .get_reg, bits: 64, reg: 0 })
	tuple := f.add_intrinsic(IntrinsicSite{ name: 'test_opaque', args: [value], result_bits: [64], pure: false })
	token := f.append(b, Inst{ op: .intrinsic, bits: 64, imm: u64(tuple) })
	result := f.append(b, Inst{ op: .intrinsic_result, bits: 64, a: token })
	address := f.append(b, Inst{ op: .constant, bits: 64, imm: 0x2000 })
	f.append(b, Inst{ op: .store, bits: 64, a: address, b: result })
	f.set_term(b, Term{ kind: .ret, value: result })
	ast := lower_ast(&f) or { panic(err) }
	immutable := ConstMemory(EmptyConstMemory{})
	stats := check_ast_equivalent(&f, &ast, &EquivOptions{ runs: 32 }, &immutable) or { panic(err) }
	assert stats.runs == 32 && stats.events >= 96 && stats.step_limited == 0
	text := emit_ast(&ast, &Presentation{})
	assert text.contains('__intrinsic("test_opaque", 0, 1, 1,')
	assert text.contains('__intrinsic_result(')
}

fn test_definite_assignment_rejects_missing_statement_assignment() {
	mut f := new_function('missing_assignment', 0, .sysv)
	b := f.add_block(0)
	value := f.append(b, Inst{ op: .constant, bits: 64, imm: 7 })
	f.set_term(b, Term{ kind: .ret, value: value })
	mut ast := lower_ast(&f) or { panic(err) }
	ast.statements[0].kind = .jump
	ast.statements[0].target = 1
	check_assigned(&ast, false) or {
		assert err.msg().contains('read before assignment')
		return
	}
	assert false, 'a skipped definition must not pass the printed-statement check'
}
