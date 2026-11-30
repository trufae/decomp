// SPDX-License-Identifier: MIT
// fd-discover/x86.rs and fd-image/eh_frame.rs unwind proof regressions.
module image

fn unwind_put32(mut bytes []u8, off int, value u32) {
	for i in 0 .. 4 { bytes[off + i] = u8(value >> (8 * i)) }
}

fn unwind_words(words []u16) Image {
	mut data := []u8{}
	for word in words {
		data << u8(word)
		data << u8(word >> 8)
	}
	size := u64(data.len)
	return Image{ data: data, mappings: [Mapping{ va: 0x1000, size: size, file_size: size, readable: true }] }
}

fn test_win64_fixed_frame_decoder_matches_unwind_slot_semantics() {
	cases := [[u16(0x3205), 0x3001], [u16(0x3400), 4, 0x4200], [u16(0x0100), 0x200],
		[u16(0x1100), 0x2345, 1], [u16(0x6800), 1, 0x7900, 0, 0, 0x0200], []u16{}]
	expected := [i32(0x28), 0x28, 0x1000, 0x12345, 8, 0]
	for i, words in cases {
		img := unwind_words(words.clone())
		assert unwind_frame_size(&img, 0x1000, words.len)? == expected[i]
	}
	for words in [[u16(0x0300), 0x3200], [u16(0x0a00)], [u16(0x0100)], [u16(0x1100), 0xffff, 0xffff],
		[u16(0x6800)]] {
		img := unwind_words(words.clone())
		if _ := unwind_frame_size(&img, 0x1000, words.len) {
			assert false
		}
	}
}

fn test_pe_unwind_prologue_anchors_and_chained_primary_are_retained() {
	base := u64(0x140000000)
	mut data := []u8{len: 1024}
	// Directory: ordinary frame, chained part, then an odd shared record pointer.
	for i, begin in [u32(0x40), 0x60, 0x80] {
		unwind_put32(mut data, 0x100 + i * 12, begin)
		unwind_put32(mut data, 0x104 + i * 12, begin + 0x10)
	}
	unwind_put32(mut data, 0x108, 0x200)
	unwind_put32(mut data, 0x114, 0x220)
	unwind_put32(mut data, 0x120, 0x101)
	data[0x200] = 1
	data[0x201] = 5
	data[0x202] = 2
	data[0x204] = 5
	data[0x205] = 0x32 // alloc 32
	data[0x206] = 1
	data[0x207] = 0x30 // push rbx
	data[0x220] = 1 | (4 << 3)
	data[0x222] = 1
	data[0x225] = 0x30
	unwind_put32(mut data, 0x228, 0x40)
	unwind_put32(mut data, 0x22c, 0x50)
	unwind_put32(mut data, 0x230, 0x200)
	mut img := Image{
		image_base: base
		data:       data
		format:     .pe
		abi:        .win64
		mappings:   [Mapping{ va: base, size: 1024, file_size: 1024, readable: true, executable: true }]
	}
	pe_pdata(mut img, PeDirectory{ address: base + 0x100, size: 36 })!
	assert img.functions.len == 3
	assert img.functions[0].frame_depth == 0x28
	assert img.functions[0].prologue_offset == 5
	assert !img.functions[0].frame_at_start
	assert img.functions[1].chained
	assert img.functions[1].chain_parent == base + 0x40
	assert img.functions[1].frame_at_start
	assert img.functions[1].frame_depth == i32(-2147483648)
	assert img.functions[2].unwind_record == base + 0x200
	assert img.functions[2].frame_depth == 0x28
}

fn test_pe_unreadable_and_cyclic_chain_does_not_invent_a_parent() {
	base := u64(0x1000)
	mut data := []u8{len: 64}
	data[0] = 1 | (4 << 3)
	unwind_put32(mut data, 4, 0x20)
	unwind_put32(mut data, 12, 0) // missing record
	mut img := Image{
		data:       data
		image_base: base
		functions:  [FunctionHint{ address: base + 0x20, source: 'pdata' }]
		mappings:   [Mapping{ va: base, size: 64, file_size: 64, readable: true }]
	}
	annotate_pe_unwind(mut img, base + 0x20, base, 33, 0)
	assert img.functions[0].chained
	assert img.functions[0].chain_parent == 0
	unwind_put32(mut img.data, 12, 0x10)
	img.data[16] = 33
	unwind_put32(mut img.data, 20, 0x20)
	unwind_put32(mut img.data, 28, 0x10)
	annotate_pe_unwind(mut img, base + 0x20, base, 33, 0)
	assert img.functions[0].chain_parent == 0
}

fn unwind_record(mut bytes []u8, body []u8) int {
	start := bytes.len
	length := u32(body.len)
	for i in 0 .. 4 { bytes << u8(length >> (8 * i)) }
	bytes << body
	return start
}

fn unwind_cie(mut bytes []u8) int {
	return unwind_record(mut bytes, [u8(0), 0, 0, 0, 1, `z`, `L`, `R`, 0, 1, 0x78, 16, 2, 0x1b,
		0x1b])
}

fn unwind_fde(mut bytes []u8, cie int, function u32, lsda u32, first_cfi u8, malformed bool) {
	start := bytes.len
	mut body := []u8{len: 17}
	unwind_put32(mut body, 0, u32(start + 4 - cie))
	unwind_put32(mut body, 4, function - u32(0x2000 + start + 8))
	unwind_put32(mut body, 8, 16)
	body[12] = if malformed { u8(127) } else { u8(4) }
	unwind_put32(mut body, 13, if lsda == 0 { u32(0) } else { lsda - u32(0x2000 + start + 17) })
	body << first_cfi
	body << u8(16)
	unwind_record(mut bytes, body)
}

fn test_fde_null_relative_lsda_and_initial_cfa_are_distinguished() {
	mut data := []u8{}
	cie := unwind_cie(mut data)
	unwind_fde(mut data, cie, 0x1100, 0, 0x41, false)
	unwind_fde(mut data, cie, 0x1200, 0, 0x0e, false)
	unwind_fde(mut data, cie, 0x1300, 0x2468, 0x0c, false)
	unwind_fde(mut data, cie, 0x1400, 0x2468, 0x0c, true)
	size := u64(data.len)
	mut img := Image{
		data:     data
		mappings: [Mapping{ va: 0x1000, size: 0x500, executable: true },
			Mapping{ va: 0x2000, size: size, file_size: size, readable: true }]
	}
	load_eh_frame(mut img, 0x2000, size)!
	assert img.functions.len == 3
	assert !img.functions[0].lsda
	assert !img.functions[0].frame_at_start
	assert !img.functions[1].lsda
	assert img.functions[1].frame_at_start
	assert img.functions[2].lsda
	assert img.functions[2].frame_at_start
	assert img.warnings.len == 1
}
