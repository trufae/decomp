module ir

fn test_enum_names_flags_and_machine_value_bounds() {
	enumeration := PresentedEnum{
		values: [PresentedEnumValue{0, 'NONE'}, PresentedEnumValue{1, 'READ'},
			PresentedEnumValue{2, 'WRITE'}, PresentedEnumValue{4, 'EXECUTE'}]
		flags:  true
	}
	assert enumeration.spell(0)? == 'NONE'
	assert enumeration.spell(5)? == '(READ | EXECUTE)'
	assert enumeration.spell(8) == none
	assert enumeration.spell(0x80000000) == none
	mut f := new_function('is_mode', 0, .sysv)
	b := f.add_block(0)
	mode := f.append(b, Inst{ op: .entry_reg, reg: 7, bits: 64 })
	wide := f.append(b, Inst{ op: .trunc, bits: 32, a: mode })
	flags := f.append(b, Inst{ op: .constant, bits: 32, imm: 5 })
	condition := f.append(b, Inst{ op: .eq, bits: 1, a: wide, b: flags })
	f.set_term(b, Term{ kind: .ret, value: condition })
	shown := Presentation{
		has_interface: true
		enums:         [enumeration]
		enum_inputs:   {
			7: 0
		}
		result:        TypeHint{ kind: .boolean, bits: 1 }
	}
	text := emit_with(&f, &shown)
	assert text.contains('== (READ | EXECUTE)')
}
