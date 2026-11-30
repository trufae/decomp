// vtest vflags: -ownership
// Source cases: fd-names/tests.rs at b64727aded1f6bcd60d866de425a349978522f7b.
module metadata

import os

fn output_kind_words(kind u32) string {
	names := ['function', 'ctor', 'dtor', 'operator', 'conversion', 'vtable', 'vtt', 'typeinfo',
		'typeinfo-name', 'thunk', 'guard', 'tls', 'lambda', 'local', 'clone', 'template', 'truncated',
		'import-slot', 'string']
	mut out := []string{}
	for index, name in names { if kind & (u32(1) << index) != 0 { out << name.clone() } }
	return out.join(',')
}

fn test_upstream_itanium_full_short_identifier_and_kind_fixtures() {
	contents := os.read_file(os.join_path(@VMODROOT, 'metadata/testdata/names_itanium.tsv'))!
	for line in contents.trim_right('\n').split('\n') {
		fields := line.split('\t')
		assert fields.len == 5
		name := itanium_tree(&fields[0]) or { panic('${fields[0]}: ${err}') }
		assert name.full == fields[1], '${fields[0]}: ${name.full} != ${fields[1]}'
		assert name.short == fields[2], '${fields[0]}: ${name.short} != ${fields[2]}'
		assert name.ident == fields[3], '${fields[0]}: ${name.ident} != ${fields[3]}'
		assert output_kind_words(name.kind) == fields[4], '${fields[0]}: ${output_kind_words(name.kind)} != ${fields[4]}'
	}
}

fn test_itanium_overload_parameters_and_rtti_types() {
	for raw, params in {
		'_ZN4Rect4areaEi':   '(int)'
		'_ZNK4Rect4areaEv':  '() const'
		'_ZN4Rect4areaEOS_': '(Rect&&)'
		'_ZTV4Rect':         ''
	} {
		name := itanium_tree(&raw)!
		assert name.params == params
	}
	for raw, full in {
		'9Separator':             'Separator'
		'N5Godot4NodeE':          'Godot::Node'
		'St9type_info':           'std::type_info'
		'N12_GLOBAL__N_15LocalE': '(anonymous namespace)::Local'
		'6VectorIiE':             'Vector<int>'
	} {
		name := itanium_type_tree(&raw)!
		assert name.full == full
	}
}

fn name_substitution(index int) string {
	if index == 0 { return 'S_' }
	mut value := index - 1
	mut digits := []u8{}
	alphabet := '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ'
	for {
		digits << alphabet[value % 36]
		value /= 36
		if value == 0 { break }
	}
	return 'S' + digits.reverse().bytestr() + '_'
}

fn test_itanium_expansion_and_malformed_bounds() {
	mut raw := '_Z1fSt4pairIiiE'
	for index in 1 .. 20 {
		substitution := name_substitution(2 * index - 1)
		raw += 'St4pairI${substitution}${substitution}E'
	}
	name := itanium_tree(&raw)!
	assert name.kind & 65536 != 0
	assert name.full.len <= 4099 && name.full.ends_with('…')
	assert name.full.starts_with('f(std::pair<int, int>, std::pair<std::pair<int, int>, std::pair<int, int> >')
	for bad in ['_Z', '_ZN', '_Z3fo', '_ZN3fooE3', '_Z1fS_', '_Z1fT_v', '_ZTV', '_Z3fooILi',
		'_Z1fSZZZZZZ_', '_Z1f' + 'P'.repeat(200), '_Z1f1' + 'a'.repeat(16384)] {
		if parsed := itanium_tree(&bad) {
			assert false, '${bad}: unexpected ${parsed.full}'
		}
	}
}

fn test_source_qualified_identifier_and_abbreviation_rules() {
	for raw, expected in {
		'Rect::area':                                        'Rect__area'
		'Window::~Window':                                   'Window__dtor'
		'Vec::operator[]':                                   'Vec__operator_index'
		'std::operator<<<char>':                             'std__operator_shl_char'
		'A::operator<':                                      'A__operator_lt'
		'A::operator int':                                   'A__operator_int'
		"`anonymous namespace'::f":                          'anon__f'
		'std::rt::lang_start::{{closure}}':                  'std__rt__lang_start__closure'
		'<i32 as core::fmt::Display>::fmt':                  'i32_as_core_fmt_Display__fmt'
		'core::ptr::drop_in_place::<alloc::string::String>': 'core__ptr__drop_in_place_alloc_string_String'
		'std::vector<int, std::allocator<int> >::push_back': 'std__vector_int_std_allocator_int__push_back'
	} {
		assert qualified_identifier(&raw) == expected, raw
	}
}
