module pipeline

import analysis
import discover
import image
import ir
import libdata
import project

fn test_library_records_identities_static_types_and_contextual_constants() {
	library := libdata.builtin(.sysv_amd64)!
	stat_name := 'stat'
	open_name := 'open'
	puts_name := 'puts'
	libc := 'libc.so.6'
	stat_id := library.lookup_index(&stat_name, &libc) or { panic('stat') }
	open_id := library.lookup_index(&open_name, &libc) or { panic('open') }
	puts_id := library.lookup_index(&puts_name, &libc) or { panic('puts') }
	declarations := 'struct User { int field; };'
	types := project.parse_types(&declarations, false)!
	s := Session{
		library:          library
		types:            types
		img:              image.Image{
			format:  .elf
			imports: [
				image.Import{ name: stat_name.clone(), library: libc.clone(), slot: 0x2000 },
				image.Import{ name: open_name.clone(), library: libc.clone(), slot: 0x2010 },
				image.Import{ name: puts_name.clone(), slot: 0x2020 },
			]
			symbols: [
				image.Symbol{ name: 'malloc', address: 0x1000, binding: 'global' },
				image.Symbol{ name: 'free', address: 0x1100, binding: 'local' },
			]
		}
		program:          discover.Program{
			functions: [
				discover.Function{ address: 0x1000 },
				discover.Function{ address: 0x1100 },
			]
		}
		contract_targets: {
			u64(0x2000): stat_id
			u64(0x2010): open_id
			u64(0x2020): puts_id
		}
	}
	inputs := s.analysis_inputs()!
	assert inputs.records[0].name == 'User'
	record := inputs.prototype_types[0x2000].params[1].record
	assert record > 0 && inputs.records[record].name == 'struct stat'
	assert inputs.records[record].size == 144
	assert inputs.records[record].fields.any(it.name == 'st_size' && it.bits == 64)
	assert inputs.prototypes[0x2000].lifted
	assert !inputs.prototypes[0x2020].lifted
	assert u64(0x2020) !in inputs.prototype_indices
	assert u64(0x1000) in inputs.own && !inputs.own[0x1000].lifted
	assert inputs.own[0x1000].evidence == .likely
	assert u64(0x1100) !in inputs.own
	mut f := ir.new_function('flags', 0x3000, .sysv)
	b := f.add_block(0x3000)
	flags := f.append(b, ir.Inst{ op: .constant, bits: 32, imm: 0x241 })
	mode := f.append(b, ir.Inst{ op: .constant, bits: 32, imm: 0o644 })
	f.set_term(b, ir.Term{ kind: .ret, value: flags })
	prepared := Prepared{ inputs: inputs.clone() }
	mut shown := ir.Presentation{}
	call := analysis.CallArguments{ target: 0x2010 }
	spelling := s.library_argument_constant(&f, &call, 1, &analysis.Argument{ value: flags, bits: 32 }, &prepared, mut shown)
	assert spelling == 'O_WRONLY | O_CREAT | O_TRUNC'
	assert shown.named_constants['O_TRUNC'] == 0x200
	assert s.library_argument_constant(&f, &call, 2, &analysis.Argument{ value: mode, bits: 32 }, &prepared, mut shown) == '0644'
	assert s.library_argument_constant(&f, &analysis.CallArguments{ target: 0x2020 }, 1, &analysis.Argument{ value: flags, bits: 32 }, &prepared, mut shown) == ''
}

fn test_runtime_helper_tail_contract_preserves_nonargument_reads() {
	mut f := ir.new_function('probe_tail', 0x1000, .win64)
	b := f.add_block(0x1000)
	f.calls << ir.CallSite{ name: '__chkstk', target: 0x2000 }
	f.set_term(b, ir.Term{ kind: .tail_call, target_address: 0x2000, site: 0 })
	helper_name := '__chkstk'
	helper := runtime_helper(&helper_name, .win64) or { panic('helper missing') }
	assert helper.params.len == 0
	context := analysis.InterfaceContext{
		prototypes: {
			u64(0x2000): helper.clone()
		}
	}
	apply_call_contracts(mut f, &context)
	assert f.calls[0].arg_regs == [0]
	assert f.calls[0].effects_known && f.calls[0].writes.len == 0
	assert 10 in f.calls[0].clobbers && 11 in f.calls[0].clobbers
	ir.build_ssa(mut f)!
	value := f.blocks[b].register_out[0]
	assert value >= 0 && f.insts[value].op == .entry_reg && f.insts[value].reg == 0
	assert f.calls[0].args == [value]
}

fn test_recognised_prototypes_require_matching_machine_parameter_shape() {
	proto := analysis.Prototype{ params: [analysis.ProtoParam{ loc: analysis.Location{ reg: 7 } }] }
	assert recognised_agrees(&proto, analysis.FunctionContract{ known: true, params: analysis.ParamShape{ present: 1 } }, .sysv)
	assert recognised_agrees(&proto, analysis.FunctionContract{ known: true, params: analysis.ParamShape{ extra: 1 } }, .sysv)
	assert !recognised_agrees(&proto, analysis.FunctionContract{ known: true, params: analysis.ParamShape{ present: 3 } }, .sysv)
	assert !recognised_agrees(&proto, analysis.FunctionContract{ known: true }, .sysv)
	assert !recognised_agrees(&proto, analysis.FunctionContract{ known: true, params: analysis.ParamShape{ present: 1, variadic: true } }, .sysv)
	assert !recognised_agrees(&analysis.Prototype{ ...proto, variadic: true }, analysis.FunctionContract{ known: true, params: analysis.ParamShape{ present: 1 } }, .sysv)
}

fn test_canary_sources_aliases_and_code_recognised_cookie_helpers() {
	// Exact cmp rcx,[rip+disp32] is the source recognizer. Reject ECX,
	// the wrong cookie address, and import thunks.
	bytes := [u8(0x48), 0x3b, 0x0d, 0xf9, 0x0f, 0, 0, 0xc3, 0x3b, 0x0d, 0xf2, 0x0f, 0, 0, 0xc3,
		0x90, 0x48, 0x3b, 0x0d, 0xe1, 0x0f, 0, 0, 0xc3, 0x48, 0x3b, 0x0d, 0xe1, 0x0f, 0, 0, 0xc3]
	s := Session{
		img:     image.Image{
			format:          .pe
			abi:             .win64
			arch:            .x86_64
			data:            bytes
			security_cookie: 0x2000
			mappings:        [image.Mapping{ va: 0x1000, size: 32, file_size: 32, readable: true, executable: true }]
			symbols:         [image.Symbol{ name: '.refptr.__stack_chk_guard', address: 0x3000 }]
			imports:         [
				image.Import{ name: '__report_gsfailure', slot: 0x4000 },
				image.Import{ name: '__chkstk', slot: 0x4010 },
			]
			import_stubs:    {
				u64(0x4100): u64(0x4000)
				u64(0x4110): u64(0x4000)
			}
		}
		program: discover.Program{
			functions: [
				discover.Function{ address: 0x1000 },
				discover.Function{ address: 0x1008 },
				discover.Function{ address: 0x1010 },
				discover.Function{ address: 0x1018, import_thunk: true },
				discover.Function{ address: 0x4200, import_thunk: true, calls: [discover.Call{ target: 0x4010 }] },
				discover.Function{ address: 0x4210, import_thunk: true, calls: [discover.Call{ slot: 0x4010, indirect: true }] },
				discover.Function{ address: 0x4300, import_thunk: true, calls: [discover.Call{ target: 0x4000 }] },
			]
		}
	}
	inputs := s.analysis_inputs()!
	assert inputs.stack.canary_sources.any(it.kind == .indirect && it.address == 0x3000)
	assert inputs.stack.canary_sources.any(it.kind == .global && it.address == 0x2000)
	assert !inputs.stack.canary_sources.any(it.kind == .tls)
	assert inputs.stack.canary_checks == [u64(0x1000), 0x4000, 0x4100, 0x4110, 0x4300]
	assert u64(0x1000) in inputs.helper_targets && u64(0x4200) in inputs.helper_targets
	assert inputs.prototypes[0x1000].reads.contains(1)
	assert inputs.prototypes[0x1000].evidence == .likely
	assert inputs.prototypes[0x4200].reads.contains(0)
	assert u64(0x4210) in inputs.helper_targets && inputs.prototypes[0x4210].reads.contains(0)
	for address in [u64(0x1008), 0x1010, 0x1018] {
		assert address !in inputs.helper_targets
	}
}
