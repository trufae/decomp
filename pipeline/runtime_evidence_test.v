// vtest vflags: -ownership
module pipeline

import discover
import image
import ir
import libdata

fn test_runtime_symbol_evidence_reaches_discovery_without_demangling_names() {
	cat := libdata.builtin(.sysv_amd64)!
	for name in ['_RNvNtCs8uuN1nrGffB_4core9panicking9panic_fmt',
		'_ZN4core9panicking9panic_fmt17h0123456789abcdefE.llvm.123', 'runtime.throw'] {
		img := image.Image{
			arch:     .x86_64
			entry:    0x1000
			data:     [u8(0xe8), 1, 0, 0, 0, 0xc3, 0xc3]
			mappings: [image.Mapping{ va: 0x1000, size: 7, file_size: 7, readable: true, executable: true }]
			symbols:  [image.Symbol{ name: name.clone(), address: 0x1006, kind: .function }]
		}
		evidence := runtime_evidence(&img, &cat)
		assert u64(0x1006) in evidence.noreturn
		p := discover.discover(&img, &discover.Options{ gap_scan: false, pointer_scan: false, noreturn_addresses: evidence.noreturn.clone() })!
		assert p.functions[0].blocks[0].end == .noreturn
		assert p.functions[0].instructions.len == 1
		assert p.functions[0].calls[0].noreturn
	}
}

fn test_noreturn_import_lists_without_prototypes_and_alias_identity() {
	cat := libdata.builtin(.win64)!
	img := image.Image{
		imports:  [
			image.Import{ name: '_amsg_exit', library: 'msvcrt.dll', slot: 0x2000, stub: 0x1100 },
			image.Import{ name: '_amsg_exit', library: 'game.dll', slot: 0x2010 },
			image.Import{ name: '_amsg_exit', slot: 0x2020 },
			image.Import{ name: 'abort', library: 'msvcrt.dll', slot: 0x2030 },
			image.Import{ name: 'ordinary', library: 'game.dll', slot: 0x2030 },
			image.Import{ name: 'exit', library: 'game.dll', stub: 0x1110 },
		]
		mappings: [image.Mapping{ va: 0x1000, size: 0x200, executable: true }]
		symbols:  [
			image.Symbol{ name: 'exit', address: 0x1110, kind: .function },
			image.Symbol{ name: 'abort', address: 0x1120, kind: .object },
			image.Symbol{ name: 'abort', address: 0x3000, kind: .function },
		]
	}
	evidence := runtime_evidence(&img, &cat)
	assert evidence.contracts[0x2000] == -1
	assert u64(0x2000) in evidence.noreturn
	assert u64(0x1100) in evidence.noreturn
	for address in [u64(0x2010), 0x2020, 0x2030, 0x1110, 0x1120, 0x3000] {
		assert address !in evidence.noreturn
	}
	assert evidence.contracts[0x2030] == -1
}

fn test_fp_environment_import_calls_and_tail_calls_have_visible_notes() {
	for opcode in [u8(0x15), 0x25] {
		cat := libdata.builtin(.sysv_amd64)!
		img := image.Image{
			arch:     .x86_64
			entry:    0x1000
			data:     [u8(0xff), opcode, 0xfa, 0x0f, 0, 0, 0xc3]
			mappings: [image.Mapping{ va: 0x1000, size: 7, file_size: 7, readable: true, executable: true }]
			imports:  [image.Import{ name: 'fesetround@GLIBC_2.2.5', library: 'libm.so.6', slot: 0x2000 }]
		}
		evidence := runtime_evidence(&img, &cat)
		program := discover.discover(&img, &discover.Options{ gap_scan: false, pointer_scan: false })!
		s := Session{ img: img, program: program, library: cat, contract_targets: evidence.contracts.clone(), fp_environment_writers: evidence.fp_writers.clone() }
		f := s.lifted(0, false)!
		assert environment_diagnostics(&f).len == 1
		if opcode == 0x15 {
			call := f.insts.filter(it.op == .call)
			assert call.len == 1 && call[0].note >= 0
		} else {
			assert f.blocks[0].term.note >= 0
		}
		assert ir.emit(&f).contains('call to fesetround@GLIBC_2.2.5 changes control state')
		if opcode == 0x15 {
			result := s.decompile(0)!
			assert result.diagnostics.any(it.starts_with('FP environment: '))
			assert result.text.contains('floating-point results assume the default rounding mode')
		}
	}
}

fn test_ldmxcsr_warning_survives_lifting_and_does_not_mark_a_reader() {
	cat := libdata.builtin(.sysv_amd64)!
	img := image.Image{
		arch:     .x86_64
		entry:    0x1000
		data:     [u8(0x0f), 0xae, 0x17, 0xc3]
		mappings: [image.Mapping{ va: 0x1000, size: 4, file_size: 4, readable: true, executable: true }]
		imports:  [image.Import{ name: 'fegetround', slot: 0x2000 }]
	}
	evidence := runtime_evidence(&img, &cat)
	assert evidence.fp_writers.len == 0
	program := discover.discover(&img, &discover.Options{ gap_scan: false, pointer_scan: false })!
	s := Session{ img: img, program: program }
	f := s.lifted(0, false)!
	assert environment_diagnostics(&f).len == 1
	assert ir.emit(&f).contains('MXCSR is written; floating-point results assume the default rounding mode')
}

fn test_version_identity_and_name_only_prototype_hints_reach_the_resolver() {
	cat := libdata.builtin(.sysv_amd64)!
	img := image.Image{
		imports:      [
			image.Import{ name: 'puts', slot: 0x2000 },
			image.Import{ name: 'exit', version: 'GLIBC_2.2.5', slot: 0x2010 },
			image.Import{ name: 'exit@GLIBC_2.2.5', slot: 0x2020 },
			image.Import{ name: 'exit', version: 'PLUGIN_1.0', slot: 0x2030 },
			image.Import{ name: 'exit@', slot: 0x2040 },
		]
		import_stubs: {
			u64(0x3010): u64(0x2010)
			u64(0x3020): u64(0x2030)
		}
	}
	evidence := runtime_evidence(&img, &cat)
	assert evidence.contracts[0x2000] >= 0
	assert evidence.contracts[0x2010] >= 0
	assert evidence.contracts[0x2030] == -1
	assert evidence.contracts[0x3010] == evidence.contracts[0x2010]
	assert evidence.contracts[0x3020] == -1
	assert u64(0x3010) in evidence.noreturn && u64(0x3020) !in evidence.noreturn
	assert u64(0x2010) in evidence.noreturn && u64(0x2020) in evidence.noreturn
	assert u64(0x2030) !in evidence.noreturn && u64(0x2040) !in evidence.noreturn
	s := Session{ img: img, library: cat, contract_targets: evidence.contracts.clone() }
	inputs := s.analysis_inputs()!
	assert u64(0x2000) in inputs.prototypes && !inputs.prototypes[0x2000].lifted
	assert inputs.prototypes[0x2010].lifted && inputs.prototypes[0x2020].lifted
}
