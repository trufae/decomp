// vtest vflags: -ownership
module pipeline

import discover
import image
import metadata

fn test_symbol_names_reach_the_demangler_once_and_retain_original_lookup_text() {
	for raw, expected in {
		'_ZNK4Rect4areaEv':                              'Rect__area'
		'_ZN4core3fmt5write17h0123456789abcdefE':        'core__fmt__write'
		'_ZNK4Rect4areaEv@VERSION_1':                    'Rect__area'
		'_RNvNtCs8uuN1nrGffB_4core9panicking9panic_fmt': 'core__panicking__panic_fmt'
	} {
		img := image.Image{ format: .elf, symbols: [image.Symbol{ name: raw.clone(), address: 0x1000, kind: .function }] }
		index := metadata.analyze(&img)
		assert index.names[0].raw == raw
		mut program := discover.Program{ functions: [discover.Function{ address: 0x1000, name: raw.clone() }] }
		apply_function_names(mut program, &index, img.format)
		assert program.functions[0].name == raw
		assert program.functions[0].c_name == expected
		assert program.functions[0].short_name == metadata.demangle_for(&raw, .elf).short
		assert program.functions[0].demangled == metadata.demangle_for(&raw, .elf).full
	}
}

fn test_macho_symbols_and_import_stubs_keep_their_format_prefix() {
	for format in [image.Format.macho, .pe] {
		raw := if format == .macho { '__ZN4Rect4areaEv' } else { '?area@Rect@@QEBAHXZ' }
		img := image.Image{ format: format, imports: [image.Import{ name: raw.clone(), stub: 0x1000 }] }
		index := metadata.analyze(&img)
		mut program := discover.Program{ functions: [discover.Function{ address: 0x1000, name: 'sub_1000' }] }
		apply_function_names(mut program, &index, img.format)
		assert program.functions[0].name == raw
		assert program.functions[0].short_name == 'Rect::area'
		assert program.functions[0].c_name == 'Rect__area'
	}
}
