// vtest vflags: -ownership
module metadata

fn test_source_name_format_decorations_and_plain_fallback() {
	version := '_Znwm@GLIBCXX_3.4'
	n := demangle_for(&version, .elf)
	assert n.full == 'operator new(unsigned long)@GLIBCXX_3.4'
	assert n.short == 'operator new'
	assert n.ident == 'operator_new'
	assert n.params == '(unsigned long)'
	stdout := 'stdout@GLIBC_2.2.5'
	plain := demangle_for(&stdout, .elf)
	assert plain.scheme == 'plain'
	assert plain.full == stdout
	assert plain.short == 'stdout'
	assert plain.ident == 'stdout'
	versioned := 'stdout@@GLIBC_2.2.5'
	assert canonical_name(&versioned, .elf) == 'stdout'
	mach_cpp := '__ZN4Rect4areaEv'
	assert demangle_for(&mach_cpp, .macho).full == 'Rect::area()'
	mach_c := '_main'
	assert demangle_for(&mach_c, .macho).full == 'main'
	assert canonical_name(&mach_c, .macho) == 'main'
	pe := '__imp__ZN4Rect4areaEv'
	imported := demangle_for(&pe, .pe)
	assert imported.full == '__imp_Rect::area()'
	assert imported.ident == '__imp_Rect__area'
	assert imported.kind & 131072 != 0
	assert imported.kind_names() == ['function', 'import-slot']
	msvc := '?f@@YAXXZ'
	assert demangle_for(&msvc, .pe).full == 'void f(void)'
	for raw in ['_Z', '_ZN', '_Z3fo', '_ZN3fooE3', '_Z1fS_', '_Z1fT_v', '_ZTV', '_Z3fooILi', '?',
		'??@', '_R', '_RNv', 'main'] {
		fallback := demangle_for(&raw, .elf)
		assert fallback.scheme == 'plain', raw
		assert fallback.full == raw
	}
	three := '3d'
	assert demangle_for(&three, .elf).ident == '_3d'
	clone := 'yy_reduce.isra.0'
	assert demangle_for(&clone, .elf).ident == 'yy_reduce_isra_0'
}

fn test_source_complete_rtti_name_api_and_itanium_diagnostics() {
	for raw, expected in {
		'9Separator':                    'Separator'
		'N5Godot4NodeE':                 'Godot::Node'
		'St9type_info':                  'std::type_info'
		'N12_GLOBAL__N_15LocalE':        '(anonymous namespace)::Local'
		'6VectorIiE':                    'Vector<int>'
		'.?AVWindow@@':                  'Window'
		'.?AV?$Pool@UStation@@$0BAA@@@': 'Pool<struct Station, 256>'
		'.?AVI2@@':                      'I2'
		'.?AUInner@Outer@ns@@':          'ns::Outer::Inner'
		'.?AVSpriteLoader8bpp@@':        'SpriteLoader8bpp'
	} {
		name := rtti_class_name(&raw)?
		assert name.full == expected, raw
	}
	for raw in ['', '9Sep', 'N5Godot', '.?AV', '.?AVWin' + u8(255).ascii_str() + 'dow@@', '\x00'] {
		if name := rtti_class_name(&raw) {
			assert false, '${raw}: unexpected ${name.full}'
		}
	}
	invalid := '_Z3fo'
	assert itanium_failure(&invalid)?.starts_with('parse stopped at byte ')
	valid := '_ZN4Rect4areaEv'
	if message := itanium_failure(&valid) {
		assert false, message
	}
}

fn test_source_identifier_sanitization_hashes_and_short_output_bound() {
	for raw, expected in {
		'char const*':           'char_const_ptr'
		'std::pair<int, int>&&': 'std_pair_int_int_ref_ref'
		'  (x)  ':               'x'
	} {
		assert sanitize_name(&raw) == expected
	}
	empty := ''
	a := 'a'
	assert fnv1a(&empty) == 0x811c9dc5
	assert fnv1a(&a) == 0xe40c292c
	args := 'std::basic_string<char, std::char_traits<char> >'
	name := 'std::map<${args}>::find'
	assert qualified_identifier(&name) == 'std__map_T${fnv1a(&args):08x}__find'
	long := 'Pool<' + 'x'.repeat(50) + '>::Get'
	assert abbreviated_name(&long) == 'Pool<…>::Get'
	operator := 'std::operator<<<char>'
	assert abbreviated_name(&operator) == operator
	repeated := 'a::'.repeat(1000)
	short := abbreviated_name(&repeated)
	assert short.len <= 1027 && short.ends_with('…')
}
