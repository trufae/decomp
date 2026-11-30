// vtest vflags: -ownership
module pipeline

import ir
import libdata

fn test_import_refinement_uses_address_identity_not_equal_spelling() {
	prototype := libdata.Prototype{ name: 'malloc', family: 'c', return_type: libdata.DataType{ kind: .pointer, bits: 64 }, params: [libdata.Parameter{ name: 'size', typ: libdata.DataType{ kind: .integer, bits: 64 } }] }
	s := Session{
		library:          libdata.Catalogue{ abi: .win64, prototypes: [prototype] }
		contract_targets: {
			u64(0x8000): 0
			u64(0x8010): -1
		}
	}
	mut f := ir.new_function('caller', 0x1000, .win64)
	b := f.add_block(0x1000)
	mut values := []int{}
	roots := ir.candidate_argument_registers(.win64)
	for root in roots { values << f.append(b, ir.Inst{ op: .get_reg, bits: 64, reg: root }) }
	known := f.add_call(ir.CallSite{ name: 'malloc', slot: 0x8000, args: values.clone(), arg_regs: roots.clone() })
	unknown := f.add_call(ir.CallSite{ name: 'malloc', slot: 0x8010, args: values.clone(), arg_regs: roots.clone() })
	f.append(b, ir.Inst{ op: .call, bits: 64, imm: u64(known) })
	f.append(b, ir.Inst{ op: .call, bits: 64, imm: u64(unknown) })
	s.refine_imports(mut f)
	assert f.calls[known].arg_regs == [1]
	assert f.calls[unknown].arg_regs == roots
}

fn test_contracts_reject_unmodelled_return_and_parameter_classes() {
	for prototype in [
		libdata.Prototype{ return_type: libdata.DataType{ kind: .floating, bits: 80 } },
		libdata.Prototype{ return_type: libdata.DataType{ kind: .record } },
		libdata.Prototype{ return_type: libdata.DataType{ kind: .integer, bits: 128 } },
		libdata.Prototype{ params: [libdata.Parameter{ typ: libdata.DataType{ kind: .integer, bits: 128 } }] },
		libdata.Prototype{ variadic: true },
		libdata.Prototype{ swift: true },
	] {
		if _ := contract_registers(&prototype, .sysv) {
			assert false
		}
	}
}
