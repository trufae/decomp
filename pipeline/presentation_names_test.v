// vtest vflags: -ownership
module pipeline

import dataindex
import debuginfo
import discover
import image
import ir
import libid
import project

fn test_data_names_are_format_aware_reserved_and_distinct_from_functions() {
	s := Session{
		img:     image.Image{
			format:  .elf
			symbols: [
				image.Symbol{ address: 0x2000, name: 'rdi', kind: .object },
				image.Symbol{ address: 0x2010, name: 'local_0', kind: .object },
				image.Symbol{ address: 0x2020, name: '__load64', kind: .object },
				image.Symbol{ address: 0x2040, name: 'stdout', kind: .object },
				image.Symbol{ address: 0x2030, name: 'stdout@GLIBC_2.2.5', kind: .object },
				image.Symbol{ address: 0x2050, name: '_ZN4Rect5countE', kind: .object },
				image.Symbol{ address: 0x2060, name: 'main', kind: .object },
				image.Symbol{ address: 0x2070, name: 'data_2090', kind: .object },
			]
		}
		program: discover.Program{ functions: [discover.Function{ address: 0x1000, name: 'main', c_name: 'main' }] }
		debug:   debuginfo.Info{ data: [libid.DebugData{ address: 0x2080, name: '_ZN5State5valueE' }] }
	}
	names := s.presentation_names()
	assert names.global_name(0x2000) == 'rdi_'
	assert names.global_name(0x2010) == 'x_local_0_'
	assert names.global_name(0x2020) == '__load64_'
	assert names.global_name(0x2030) == 'stdout'
	assert names.global_name(0x2040) == 'stdout_2'
	assert names.global_name(0x2050) == 'Rect__count'
	assert names.global_name(0x2060) == 'main_2'
	assert names.global_name(0x2070) == 'data_2090_'
	assert names.global_name(0x2080) == 'State__value'
	assert names.global_name(0x2090) == 'data_2090'
	assert s.global_name(0x2030) == 'stdout@GLIBC_2.2.5'
	assert s.global_name(0x2080) == '_ZN5State5valueE'
}

fn test_import_names_resolve_native_manglings_overloads_versions_and_stub_aliases() {
	for format in [image.Format.elf, .pe, .macho] {
		raw := if format == .pe {
			'?area@Rect@@QEBAHXZ'
		} else if format == .macho {
			'__ZNK4Rect4areaEv'
		} else {
			'_ZNK4Rect4areaEv@LIB_1'
		}
		plain := if format == .macho {
			'_puts'
		} else if format == .elf {
			'puts@GLIBC_2.2.5'
		} else {
			'puts'
		}
		s := Session{
			img: image.Image{
				format:       format
				imports:      [
					image.Import{ name: raw.clone(), slot: 0x2000, stub: 0x1100 },
					image.Import{ name: plain.clone(), slot: 0x2010 },
					image.Import{ ordinal: 23, slot: 0x2020 },
				]
				import_stubs: {
					u64(0x1110): u64(0x2000)
				}
			}
		}
		names := s.presentation_names()
		assert names.call_name(0, 0x2000)? == 'Rect__area'
		assert names.call_name(0x1110, 0)? == 'Rect__area'
		assert names.call_name(0, 0x2010)? == 'puts'
		assert names.call_name(0, 0x2020)? == 'ordinal_23'
		mut f := ir.new_function('caller', 0x1000, .sysv)
		f.add_call(ir.CallSite{ slot: 0x2000, name: raw.clone() })
		f.add_call(ir.CallSite{ target: 0x1110, name: 'old_stub' })
		f.add_call(ir.CallSite{ target: 0x3000, name: 'unrelated' })
		apply_import_c_names(mut f, &names)
		assert f.calls.map(it.name) == ['Rect__area', 'Rect__area', 'unrelated']
		assert f.calls[0].slot == 0x2000 && f.calls[1].target == 0x1110
		assert s.img.imports[0].name == raw
	}
	s := Session{
		img:     image.Image{
			format:  .elf
			imports: [
				image.Import{ name: '_ZN4Rect4areaEv', slot: 0x2000 },
				image.Import{ name: '_ZN4Rect4areaEi', slot: 0x2010 },
				image.Import{ name: 'exit', slot: 0x2020, stub: 0x1100 },
			]
		}
		program: discover.Program{ functions: [discover.Function{ address: 0x1100, name: 'quit', c_name: 'quit', source: 'user' }] }
	}
	names := s.presentation_names()
	assert names.imports[0x2000] == 'Rect__area_void'
	assert names.imports[0x2010] == 'Rect__area_int'
	assert names.imports[0x2020] == 'exit'
	assert names.imports[0x1100] == 'quit'
}

fn named_data_session() Session {
	bytes := [u8(0x48), 0x8b, 0x05, 0xf9, 0x0f, 0, 0, 0xc3]
	img := image.Image{
		format:   .elf
		arch:     .x86_64
		entry:    0x1000
		data:     bytes.clone()
		mappings: [
			image.Mapping{ va: 0x1000, size: u64(bytes.len), file_size: u64(bytes.len), readable: true, executable: true },
			image.Mapping{ va: 0x2000, size: 8, readable: true, writable: true },
		]
		sections: [image.Section{ address: 0x2000, size: 8, writable: true, kind: .data }]
		symbols:  [image.Symbol{ address: 0x2000, size: 8, kind: .object, name: 'original' }]
	}
	program := discover.discover(&img, &discover.Options{ gap_scan: false, pointer_scan: false }) or { panic(err) }
	return Session{
		img:         img
		program:     program
		annotations: {
			'global:0x2000': project.Facts{ name: 'local_0' }
		}
	}
}

fn test_project_global_names_keep_display_intent_and_report_printing_rewrites() {
	s := named_data_session()
	names := s.presentation_names()
	assert s.global_name(0x2000) == 'local_0'
	assert names.global_name(0x2000) == 'x_local_0_'
	assert names.issues[0x2000].contains('`local_0` is printed as `x_local_0_`')
	result := s.decompile(0)!
	assert result.text.contains('extern uint8_t x_local_0_[8];')
	assert result.text.contains('&x_local_0_')
	assert result.diagnostics.any(it.contains('asserted global 0x2000'))
	assert result.description.diagnostics.any(it.message.contains('asserted global 0x2000'))
	assert result.text.contains('`local_0` is printed as `x_local_0_`')
}

fn test_import_call_names_are_applied_in_raw_and_prepared_lifting() {
	img := image.Image{
		format:   .pe
		arch:     .x86_64
		abi:      .win64
		entry:    0x1000
		data:     [u8(0xff), 0x15, 0xfa, 0x0f, 0, 0, 0xc3]
		mappings: [image.Mapping{ va: 0x1000, size: 7, file_size: 7, readable: true, executable: true }]
		imports:  [image.Import{ name: '?area@Rect@@QEBAHXZ', slot: 0x2000 }]
	}
	program := discover.discover(&img, &discover.Options{ gap_scan: false, pointer_scan: false })!
	s := Session{ img: img, program: program }
	raw := s.lifted(0, false)!
	prepared := s.lifted(0, true)!
	assert raw.calls[0].name == 'Rect__area' && prepared.calls[0].name == 'Rect__area'
	assert raw.calls[0].slot == prepared.calls[0].slot && raw.calls[0].slot == 0x2000
	assert ir.emit(&prepared).contains('Rect__area(')
}

fn test_project_data_duplicates_are_stable_and_cannot_take_reserved_fallbacks() {
	s := Session{
		annotations: {
			'global:0x2000': project.Facts{ name: 'counter' }
			'global:0x2010': project.Facts{ name: 'counter' }
			'global:0x2020': project.Facts{ name: 'data_2040' }
			'global:0x2030': project.Facts{ name: 'Player::score' }
		}
	}
	names := s.presentation_names()
	assert names.global_name(0x2000) == 'counter'
	assert names.global_name(0x2010) == 'counter_2'
	assert names.global_name(0x2020) == 'data_2040_'
	assert names.global_name(0x2030) == 'Player__score'
	assert names.issues.len == 3
	assert names.global_name(0x2040) == 'data_2040'
	mut prepared := Prepared{ names: names.clone(), data_uses: [[dataindex.Use{ va: 0x2000 }]] }
	prepared.data_uses.clear()
	assert s.data_name_diagnostics(0, &prepared).len == 0
}
