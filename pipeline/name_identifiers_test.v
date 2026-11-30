// vtest vflags: -ownership
module pipeline

import discover
import metadata

fn identifier_fixture(raw &[]string) map[string]string {
	mut parsed := []metadata.Name{}
	for name in *raw { parsed << metadata.demangle_for(&name, .elf) }
	chosen := assign_name_identifiers(&parsed, .elf)
	mut out := map[string]string{}
	for index, name in *raw { out[name] = chosen[index].clone() }
	return out
}

fn test_source_overload_identifier_types_qualifiers_hashes_and_versions() {
	expect := {
		'_ZN4Rect4areaEv':                                 'Rect__area_void'
		'_ZN4Rect4areaEi':                                 'Rect__area_int'
		'_ZNK4Rect4areaEv':                                'Rect__area_void_const'
		'_ZN4Rect5widthEv':                                'Rect__width'
		'_ZN4RectC1Eii':                                   'Rect__Rect'
		'_ZN4RectC2Eii':                                   'Rect__Rect_base'
		'_ZN4RectD0Ev':                                    'Rect__dtor_deleting'
		'_ZN4RectD1Ev':                                    'Rect__dtor'
		'Rect__height':                                    'Rect__height'
		'_ZN4Rect6heightEv':                               'Rect__height_void'
		'stdout@GLIBC_2.2.5':                              'stdout'
		'stdout':                                          'stdout'
		'v1':                                              'v1_'
		'local_x':                                         'x_local_x_'
		'_ZN4core3ptr13drop_in_place17h0000000011111111E': 'core__ptr__drop_in_place_h00000000'
		'_ZN4core3ptr13drop_in_place17h0000000022222222E': 'core__ptr__drop_in_place_h00000000_2'
		'_ZN4core3ptr13drop_in_place17h1234567833333333E': 'core__ptr__drop_in_place_h12345678'
	}
	keys := expect.keys()
	assert identifier_fixture(&keys) == expect
}

fn test_source_identifier_resolution_is_independent_of_input_order_and_addresses() {
	names := ['_ZN4Rect4areaEv', '_ZN4Rect4areaEi', '_ZN5Shape4nameEv', 'main', 'main.cold', 'main_cold',
		'_Z3foov', 'foo', '_Z3foov.isra.0']
	base := identifier_fixture(&names)
	mut reversed := names.clone()
	reversed.reverse_in_place()
	reversed << ['_ZN5Other4areaEv', 'unrelated', '_ZN5Shape4sizeEv']
	expanded := identifier_fixture(&reversed)
	mut distinct := map[string]bool{}
	for raw in names {
		assert base[raw] == expanded[raw]
		distinct[base[raw]] = true
	}
	assert distinct.len == names.len
	assert base['foo'] == 'foo'
	assert base['_Z3foov'] == 'foo_void'
	assert base['main_cold'] == 'main_cold'
	assert base['main.cold'].starts_with('main_cold_h')
}

fn test_source_disambiguator_spellings_and_emitter_reserved_names() {
	raw := 'raw'
	for params, expected in {
		'(int)':                        'int'
		'()':                           'void'
		'() const':                     'void_const'
		'(char const*, unsigned long)': 'char_const_ptr_unsigned_long'
		'(void) const':                 'void_const'
		'h0123456789abcdef':            'h01234567'
	} {
		assert name_disambiguator(&params, &raw) == expected
	}
	empty := ''
	long := '(' + 'std::vector<int, std::allocator<int> >, '.repeat(3) + ')'
	assert name_disambiguator(&empty, &raw) == name_disambiguator(&long, &raw)
	rules := c_name_rules()
	for name in ['main', '_ZN4core3fmt5write17h', '__libc_start_main', 'sqlite3_open', 'value',
		'subtract', 'v', 'a1b', 'sub_main', 'g_xyz', 'shl', 'shlx'] {
		assert rules.usable(&name), name
	}
	for name in ['foo.cold', 'memcpy@plt', '3d', '', 'v1', 'a12', 'rdi', 'xmm0', 'local_18',
		'stack_arg_8', 'ret_addr', 'sub_401000', 'g_14000a0c0', 'int', 'uint64_t', 'shl32', 'clz_w',
		'parity8', 'sext', '__undef64', '__clobbered_rax', '__trap', 'v_add32x4', 'f64_to_i32_trunc',
		'__load64', '__intrinsic', 'xmm0_lo64'] {
		assert !rules.usable(&name), name
	}
	for name, expected in {
		'v1':            'v1_'
		'local_counter': 'x_local_counter_'
		'main':          'main'
	} {
		assert rules.unreserved(&name) == expected
	}
}

fn test_runtime_function_names_use_the_overload_resolution_and_preserve_unnamed_fallbacks() {
	mut program := discover.Program{
		functions: [
			discover.Function{ address: 0x1000, name: '_ZN4Rect4areaEv', source: 'symbol' },
			discover.Function{ address: 0x2000, name: '_ZN4Rect4areaEi', source: 'symbol' },
			discover.Function{ address: 0x3000, name: 'sub_3000', source: 'call' },
		]
	}
	index := metadata.Index{}
	apply_function_names(mut program, &index, .elf)
	assert program.functions.map(it.c_name) == ['Rect__area_void', 'Rect__area_int', 'sub_3000']
}
