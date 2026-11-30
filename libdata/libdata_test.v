// vtest vflags: -ownership
module libdata

fn test_sysv_prototypes_versions_and_family_identity() {
	cat := builtin(.sysv_amd64) or { panic(err) }
	assert cat.prototypes.len >= 2800
	empty := ''
	name := 'memcpy@@GLIBC_2.14'
	copy := cat.lookup(&name, &empty) or { panic('memcpy was not found') }
	assert copy.params.len == 3
	assert copy.params[0].typ.kind == .pointer
	assert copy.params[2].typ.bits == 64
	assert copy.return_type.kind == .pointer
	assert copy.family == 'glibc'
	assert copy.declaration() == 'void *memcpy(void *dest, const void *src, size_t n)'
	for library in ['libc.so.6', '/lib/x86_64-linux-gnu/libm.so.6', 'libpthread.so.0'] {
		assert cat.lookup_index(&name, &library) != none
	}
	for library in ['libplugin.so.1', 'libc.so', 'libc.so.x'] {
		assert cat.lookup_index(&name, &library) == none
	}
	unknown_version := 'memcpy@PLUGIN_1.0'
	assert cat.lookup_index(&unknown_version, &empty) == none
	fortified_name := '__printf_chk'
	fortified := cat.lookup(&fortified_name, &empty) or { panic('fortified printf missing') }
	assert fortified.params.len == 2
	assert fortified.variadic
	assert fortified.arg_rule.kind == .printf_format
	assert fortified.arg_rule.param == 1
	exit_name := 'exit@GLIBC_2.2.5'
	assert cat.is_noreturn(&exit_name, &empty)
	plugin := 'libplugin.so.1'
	assert !cat.is_noreturn(&exit_name, &plugin)
	stdout_name := 'stdout'
	variable := cat.variable(&stdout_name, &empty) or { panic('stdout missing') }
	assert variable.typ.kind == .pointer
	assert variable.typ.spelling.contains('FILE')
}

fn test_windows_dlls_aliases_and_widths() {
	cat := builtin(.win64) or { panic(err) }
	assert cat.prototypes.len >= 10000
	name := '__imp_CreateFileW'
	for dll in ['KERNEL32.dll', 'Kernel32', 'C:\\Windows\\System32\\KERNEL32.DLL', 'kernelbase.dll',
		'api-ms-win-core-file-l1-1-0.dll', 'ntdll.dll'] {
		prototype := cat.lookup(&name, &dll) or { panic('CreateFileW did not resolve from ${dll}') }
		assert prototype.family == 'kernel32'
		assert prototype.params.len == 7
		assert prototype.return_type.kind == .pointer
		assert prototype.params[0].typ.spelling == 'LPCWSTR'
		assert prototype.params[0].typ.pointee_bits == 16
		assert !prototype.params[0].typ.pointee_signed
		assert prototype.params[1].typ.bits == 32
		assert prototype.header == 'fileapi.h'
		assert prototype.provenance.contains('mingw-w64')
	}
	plugin := 'game_helpers.dll'
	assert cat.lookup_index(&name, &plugin) == none
	crt := 'ucrtbase.dll'
	alias := 'wcsnset_s'
	prototype := cat.lookup(&alias, &crt) or { panic('CRT alias missing') }
	assert prototype.name == '_wcsnset_s'
	wrong_alias := '_CreateFileW'
	kernel := 'kernel32.dll'
	assert cat.lookup_index(&wrong_alias, &kernel) == none
	throw_name := '__cxa_throw'
	assert cat.lookup_index(&throw_name, &kernel) == none
	cxx := 'libstdc++-6.dll'
	assert cat.lookup_index(&throw_name, &cxx) != none
	fail_fast := 'RaiseFailFastException'
	assert cat.is_noreturn(&fail_fast, &kernel)
	point := 'WindowFromPoint'
	user := 'USER32.dll'
	by_value := cat.lookup(&point, &user) or { panic('WindowFromPoint missing') }
	assert by_value.params[0].typ.kind == .record
	assert by_value.params[0].typ.bits == 0
}

fn test_darwin_decorations_paths_and_reexports() {
	cat := builtin(.darwin_arm64) or { panic(err) }
	assert cat.prototypes.len >= 3000
	path := '/usr/lib/libSystem.B.dylib'
	name := '_fopen$UNIX2003'
	prototype := cat.lookup(&name, &path) or { panic('Darwin fopen missing') }
	assert prototype.name == 'fopen'
	assert prototype.params.len == 2
	unknown := '/usr/local/lib/libSystem.B.dylib'
	assert cat.lookup_index(&name, &unknown) == none
	unwind := '__Unwind_Resume'
	assert cat.is_noreturn(&unwind, &path)
	underscore_exit := '__exit'
	resolved := cat.lookup(&underscore_exit, &path) or { panic('Darwin _exit missing') }
	assert resolved.name == '_exit'
	assert resolved.noreturn
}

fn test_type_codes_cover_aliases_callbacks_arrays_and_abis() {
	for abi in [Abi.sysv_amd64, .win64, .darwin_arm64] {
		mut decoder := TypeDecoder{
			abi:             abi
			definitions:     {
				'DWORD':    'm'
				'WCHAR':    'w'
				'LPCWSTR':  '^#WCHAR;'
				'Callback': '(vi)'
			}
			abi_definitions: {
				'mode_t': 'u'
			}
		}
		long_code := 'l'
		long_type := decoder.decode(&long_code) or { panic(err) }
		assert long_type.bits == if abi == .win64 { 32 } else { 64 }
		extended_code := 'e'
		extended := decoder.decode(&extended_code) or { panic(err) }
		assert extended.bits == if abi == .sysv_amd64 { 80 } else { 64 }
		callback_code := '#Callback;'
		callback := decoder.decode(&callback_code) or { panic(err) }
		assert callback.function_pointer
		assert callback.kind == .pointer
		assert callback.spelling == 'Callback'
		array_code := '*[4]#DWORD;'
		array := decoder.decode(&array_code) or { panic(err) }
		parameter_name := 'values'
		assert array.declaration(&parameter_name) == 'DWORD (*values)[4]'
		wide_code := '#LPCWSTR;'
		wide := decoder.decode(&wide_code) or { panic(err) }
		assert wide.const_pointee
		assert wide.pointee_bits == if abi == .win64 { 16 } else { 32 }
		fn_code := '(i^c.)'
		func := decoder.decode(&fn_code) or { panic(err) }
		assert func.spelling == 'int (*)(const char *, ...)'
	}
}

fn test_source_priority_identity_collisions_and_added_noreturn() {
	sources := [
		Source{ name: 'first', text: '!fd-libdata 1\n!headers first.h\n!family libc sysv-amd64 libc\nsame|i|||0\n!noreturn libc\nstop|fixture reason\n' },
		Source{ name: 'second', text: '!fd-libdata 1\n!headers second.h\n!family libc sysv-amd64 libc\nsame|d|||0\n!family cxx sysv-amd64 cxx\nsame|d|||0\n' },
	]
	cat := from_sources(.sysv_amd64, &sources) or { panic(err) }
	assert cat.prototypes.len == 2
	name := 'same'
	empty := ''
	plain := cat.lookup(&name, &empty) or { panic('first source missing') }
	assert plain.return_type.kind == .integer
	assert plain.header == 'first.h'
	cxx := 'libstdc++.so.6'
	qualified := cat.lookup(&name, &cxx) or { panic('family collision unresolved') }
	assert qualified.return_type.kind == .floating
	stop := 'stop'
	assert cat.is_noreturn(&stop, &empty)
	assert cat.lookup_index(&stop, &empty) == none
}

fn test_malformed_type_codes_and_rows_fail_explicitly() {
	mut decoder := TypeDecoder{
		abi:         .sysv_amd64
		definitions: {
			'A': '#B;'
			'B': '#A;'
		}
	}
	for code in ['', '*', '[4', '[4294967296]i', '@no_end', '#missing;', '#A;', '$missing;', '%Enum;f',
		'(vi', '(vi.x)', 'ii', 'Z'] {
		if _ := decoder.decode(&code) {
			assert false, 'invalid type code accepted: ${code}'
		}
	}
	for row in ['f|i||x|0', 'f|i||f0|0', 'f|i|arg|0', 'f|i|||z', 'f|i|x:#Missing;||0',
		'f|i|x:i|a0a0a0|0'] {
		sources := [Source{ name: 'invalid', text: '!fd-libdata 1\n!headers fixture.h\n!family libc sysv-amd64 libc\n' + row + '\n' }]
		if _ := from_sources(.sysv_amd64, &sources) {
			assert false, row
		}
	}
}
