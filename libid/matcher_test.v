module libid

import discover
import image
import x86

fn test_decoded_constant_offsets_and_signature_relocation_invariance() {
	lea := [u8(0x48), 0x8d, 0x3d, 0x10, 0, 0, 0]
	ins := x86.decode(&lea, 0x1000) or { panic(err) }
	assert ins.displacement_offset == 3 && ins.displacement_size == 4
	call := [u8(0xe8), 0x10, 0, 0, 0]
	call_ins := x86.decode(&call, 0x1000) or { panic(err) }
	assert call_ins.immediate_offset == 1 && call_ins.immediate_size == 4
	first := signature_image(0x1000, 0x300, 0x100)
	second := signature_image(0x8000, 0x500, 0x200)
	p1 := signature_program(0x1000, 0x100)
	p2 := signature_program(0x8000, 0x200)
	empty := []u32{}
	s1 := compute(&first, &p1, &empty)
	s2 := compute(&second, &p2, &empty)
	assert s1.sigs == s2.sigs
	assert s1.sigs[0].len == 13
	assert s1.sigs[0].masked == 8
	assert s1.sigs[0].refs == 1
	assert s1.callees_of(0) == [u32(1)]
	assert s1.sigs[1].len == 1
	wanted := [u32(13)]
	filtered := compute(&first, &p1, &wanted)
	assert filtered.sigs[0] == s1.sigs[0]
	assert filtered.sigs[1].len == 0
}

fn signature_image(base u64, data_rva u32, callee_rva u32) image.Image {
	mut bytes := []u8{len: 96}
	bytes[0] = 0x48
	bytes[1] = 0x8d
	bytes[2] = 0x3d
	for i in 0 .. 4 {
		bytes[3 + i] = u8((data_rva - 7) >> (8 * i))
		bytes[8 + i] = u8((callee_rva - 12) >> (8 * i))
	}
	bytes[7] = 0xe8
	bytes[12] = 0xc3
	bytes[32] = `h`
	bytes[33] = `i`
	bytes[34] = 0
	bytes[64] = 0xc3
	return image.Image{
		data:       bytes
		image_base: base
		mappings:   [
			image.Mapping{ va: base, size: 13, file_size: 13, readable: true, executable: true },
			image.Mapping{ va: base + u64(callee_rva), size: 1, file_offset: 64, file_size: 1, readable: true, executable: true },
			image.Mapping{ va: base + u64(data_rva), size: 16, file_offset: 32, file_size: 16, readable: true },
		]
	}
}

fn signature_program(base u64, callee_rva u32) discover.Program {
	return discover.Program{
		functions: [
			discover.Function{ address: base, name: 'sub_a', blocks: [discover.Block{ address: base, end_address: base + 13 }] },
			discover.Function{ address: base + u64(callee_rva), name: 'sub_b', blocks: [discover.Block{ address: base + u64(callee_rva), end_address: base + u64(callee_rva) + 1 }] },
		]
	}
}

fn add_match_entry(mut builder Builder, sig Signature, name string, call_hash u64, valid_calls bool) {
	lib := 'libcmt'
	name_id := builder.intern_name(&name)
	lib_id := builder.intern_library(&lib) or { panic(err) }
	builder.entries << Entry{
		code:    sig.code
		data:    sig.data
		len:     sig.len
		name:    name_id
		library: lib_id
		calls:   call_hash
		flags:   if valid_calls {
			calls
		} else {
			u16(0)
		}
	}
}

fn test_matching_learns_call_contexts_and_exact_unchecked_rules() {
	leaf := Signature{ code: 10, data: 11, len: 64, refs: 1 }
	caller := Signature{ code: 20, data: 21, len: 24, refs: 0 }
	long := Signature{ code: 30, data: 31, len: 72, refs: 1 }
	name := 'leaf'
	mut h := new_hasher(4)
	h.u64(name_hash(&name))
	mut builder := Builder{ meta: Meta{ family: 'msvc' } }
	add_match_entry(mut builder, leaf, 'leaf', 0, false)
	add_match_entry(mut builder, caller, 'caller', h.finish(), true)
	add_match_entry(mut builder, caller, 'different', h.finish() + 1, true)
	add_match_entry(mut builder, long, 'long_fn', 0, false)
	bytes := builder.write() or { panic(err) }
	files := [parse(&bytes) or { panic(err) }]
	program := discover.Program{
		functions: [discover.Function{ name: 'sub_0' }, discover.Function{ name: 'sub_1' },
			discover.Function{ name: 'sub_2' }]
	}
	sigs := ProgramSigs{
		sigs:    [leaf, caller, long]
		calls:   [CallRange{}, CallRange{ start: 0, len: 1 }, CallRange{ start: 1, len: 1 }]
		callees: [u32(0), no_function]
	}
	known := ['', '', '']
	selection := Selection{ files: [SelectedFile{ file: 0, rule: .version }] }
	result := match_signatures(&files, &selection, &program, &sigs, &known, Rules{})
	assert result.named.len == 3
	assert (result.named_function(0) or { panic('missing leaf') }).evidence == .code
	assert (result.named_function(1) or { panic('missing caller') }).evidence == .calls
	assert (result.named_function(1) or { panic('missing caller') }).round == 1
	assert (result.named_function(2) or { panic('missing long') }).evidence == .unchecked
	fallback := Selection{ files: [SelectedFile{ file: 0, rule: .best }] }
	weak := match_signatures(&files, &fallback, &program, &sigs, &known, Rules{})
	assert weak.named.len == 2
	assert (weak.candidate_list_index(2) or { panic('missing unchecked candidate') }) == 0
}

fn test_own_code_templates_and_twins_remain_ambiguous() {
	sig := Signature{ code: 50, data: 51, len: 80, refs: 1 }
	mut builder := Builder{ meta: Meta{ family: 'msvc' } }
	add_match_entry(mut builder, sig, 'runtime_fn', 0, false)
	empty := ''
	lib := builder.intern_library(&empty) or { panic(err) }
	builder.entries << Entry{ code: 50, data: 51, len: 80, name: no_name, library: lib, flags: own }
	bytes := builder.write() or { panic(err) }
	files := [parse(&bytes) or { panic(err) }]
	program := discover.Program{ functions: [discover.Function{ name: 'sub_0' }] }
	sigs := ProgramSigs{ sigs: [sig], calls: [CallRange{}] }
	known := ['']
	selection := Selection{ files: [SelectedFile{ file: 0, rule: .version }] }
	result := match_signatures(&files, &selection, &program, &sigs, &known, Rules{})
	assert result.named.len == 0
	assert result.lists.len == 1 && result.lists[0].own
	assert result.lists[0].names[0].text == 'runtime_fn'
	template_name := 'std::swap<int>'
	assert is_template_instance(&template_name)
}

fn test_archive_symbols_module_classification_and_strings() {
	mut archive := '!<arch>\n'.bytes()
	table := [u8(0), 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, `f`, `o`, `o`, 0, `b`, `a`, `r`, 0]
	header := '${'/':-16}${'':-32}${table.len:-10}`\n'
	assert header.len == 60
	archive << header.bytes()
	archive << table
	data := archive
	assert (archive_symbols(&data) or { panic(err) }) == ['bar', 'foo']
	for cut in 0 .. data.len {
		if _ := archive_symbols(&data[..cut]) {
			assert false, 'accepted truncated archive'
		}
	}
	assert module_class(&DebugModule{ name: 'x.obj', object: 'C:\\VS\\VC\\Tools\\MSVC\\14.38\\lib\\x64\\libcpmt.lib' }) == .cxx
	assert module_class(&DebugModule{ name: 'KERNEL32.dll', object: 'C:\\Windows Kits\\10\\lib\\um\\x64\\kernel32.lib' }) == .import_module
	assert module_class(&DebugModule{ name: 'z.obj', object: 'C:\\vcpkg\\installed\\lib\\zlib.lib' }) == .other_library
	ab := [u8(`a`), `b`, 0, `x`]
	wide := [u8(`a`), 0, `b`, 0, 0, 0]
	short := [u8(`a`), 0]
	assert (string_length(&ab) or { 0 }) == 3
	assert (string_length(&wide) or { 0 }) == 6
	assert (string_length(&short) or { 0 }) == 0
}

fn test_shipped_signature_files_and_normalization() {
	infos := shipped_info()
	for i, info in infos {
		file := shipped_file(i) or { panic('${info.name}: ${err}') }
		assert file.meta.family == info.family
		assert file.entries.len > 0
		mut builder := Builder{}
		builder.add_file(&file) or { panic(err) }
		bytes := builder.write() or { panic(err) }
		parsed := parse(&bytes) or { panic(err) }
		assert parsed.entries.len == file.entries.len
	}
}
