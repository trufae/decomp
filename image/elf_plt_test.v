module image

fn plt_jump(end u64, slot u64) []u8 {
	mut bytes := [u8(0xff), 0x25]
	displacement := u32(slot - end)
	for i in 0 .. 4 { bytes << u8(displacement >> (i * 8)) }
	return bytes
}

fn plt_image(code []u8, slots int) Image {
	size := u64(code.len)
	mut img := Image{ data: code, mappings: [Mapping{ va: 0x1000, size: size, file_size: size, readable: true, executable: true }] }
	for i in 0 .. slots { img.imports << Import{ name: 'import_${i}', slot: 0x4000 + u64(8 * i) } }
	elf_scan_plt(mut img, 0x1000, size)
	return img
}

fn test_elf_plt_uses_actual_slots_for_all_upstream_entry_flavours() {
	mut classic := [u8(0xff), 0x35, 0, 0, 0, 0]
	classic << plt_jump(0x100c, 0x3ff8)
	classic << [u8(0x0f), 0x1f, 0x40, 0]
	for i in 0 .. 2 {
		classic << plt_jump(0x1016 + u64(16 * i), 0x4000 + u64(8 * i))
		classic << [u8(0x68), u8(i), 0, 0, 0, 0xe9, 0, 0, 0, 0]
	}
	a := plt_image(classic, 2)
	assert a.import_stubs == {
		u64(0x1010): u64(0x4000)
		u64(0x1020): u64(0x4008)
	}
	assert a.imports[0].stub == 0x1010 && a.imports[1].stub == 0x1020
	ibt := plt_image([u8(0xf3), 0x0f, 0x1e, 0xfa, 0x68, 0, 0, 0, 0, 0xf2, 0xe9, 0xe1, 0xff, 0xff,
		0xff, 0x90], 2)
	assert ibt.import_stubs.len == 0
	mut sec := [u8(0xf3), 0x0f, 0x1e, 0xfa, 0xf2]
	sec << plt_jump(0x100b, 0x4000)
	sec << [u8(0x0f), 0x1f, 0x44, 0, 0, 0xf3, 0x0f, 0x1e, 0xfa]
	sec << plt_jump(0x101a, 0x4008)
	sec << [u8(0x66), 0x0f, 0x1f, 0x44, 0, 0]
	b := plt_image(sec, 2)
	assert b.import_stubs == {
		u64(0x1000): u64(0x4000)
		u64(0x1010): u64(0x4008)
	}
	mut got := plt_jump(0x1006, 0x4008)
	got << [u8(0x66), 0x90]
	got << plt_jump(0x100e, 0x4000)
	got << [u8(0x66), 0x90]
	c := plt_image(got, 2)
	assert c.import_stubs == {
		u64(0x1000): u64(0x4008)
		u64(0x1008): u64(0x4000)
	}
	mut mpx := [u8(0xf2)]
	mpx << plt_jump(0x1007, 0x4000)
	mpx << u8(0x90)
	d := plt_image(mpx, 1)
	assert d.import_stubs == {
		u64(0x1000): u64(0x4000)
	}
}

fn test_elf_plt_rejects_unknown_unaligned_and_truncated_entries() {
	mut other := plt_jump(0x1006, 0x4010)
	other << [u8(0x66), 0x90, 0x90]
	other << plt_jump(0x100f, 0x4000)
	other << [u8(0x90), 0xff, 0x25, 0]
	img := plt_image(other, 2)
	assert img.import_stubs.len == 0
	empty := plt_image([]u8{}, 1)
	assert empty.import_stubs.len == 0
}

fn test_elf_multiple_callable_stubs_share_one_import_and_negative_displacements() {
	mut code := plt_jump(0x1006, 0x4000)
	code << [u8(0x66), 0x90]
	code << plt_jump(0x100e, 0x4000)
	mut img := plt_image(code, 1)
	assert img.imports.len == 1 && img.import_stubs.len == 2
	assert (img.import_index(0x1000, 0) or { -1 }) == 0
	assert (img.import_index(0x1008, 0) or { -1 }) == 0
	assert (img.import_index(0, 0x4000) or { -1 }) == 0
	img.imports[0].stub = 0
	assert (img.import_index(0x1008, 0) or { -1 }) == 0
	negative := plt_jump(0x9006, 0x4000)
	mut high := Image{ data: negative, mappings: [Mapping{ va: 0x9000, size: 6, file_size: 6, readable: true, executable: true }], imports: [Import{ slot: 0x4000 }] }
	elf_scan_plt(mut high, 0x9000, 1000)
	assert high.import_stubs == {
		u64(0x9000): u64(0x4000)
	}
}
