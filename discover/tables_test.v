// vtest vflags: -ownership
module discover

import image

fn switch_fixture(relative bool) image.Image {
	mut data := []u8{len: 0x118}
	if relative {
		code := [u8(0x48), 0x8d, 0x15, 0xf9, 0, 0, 0, 0x48, 0x63, 0x04, 0xba, 0x48, 0x01, 0xd0,
			0xff, 0xe0]
		for i, b in code { data[i] = b }
		for i, b in [u8(0x10), 0xff, 0xff, 0xff, 0x18, 0xff, 0xff, 0xff] { data[0x100 + i] = b }
	} else {
		code := [u8(0x83), 0xff, 0x01, 0x77, 0x1b, 0xff, 0x24, 0xfd, 0x00, 0x11, 0, 0]
		for i, b in code { data[i] = b }
		for i in 0 .. 8 {
			data[0x100 + i] = u8(u64(0x1010) >> (8 * i))
			data[0x108 + i] = u8(u64(0x1018) >> (8 * i))
		}
	}
	for offset, value in {
		0x10: u8(17)
		0x18: u8(34)
		0x20: u8(99)
	} {
		data[offset] = 0xb8
		data[offset + 1] = value
		data[offset + 5] = 0xc3
	}
	return image.Image{
		data:     data
		arch:     .x86_64
		format:   .elf
		abi:      .sysv
		entry:    0x1000
		mappings: [
			image.Mapping{ va: 0x1000, size: 0x40, file_size: 0x40, readable: true, executable: true },
			image.Mapping{ va: 0x1100, size: 0x18, file_offset: 0x100, file_size: 0x18, readable: true },
		]
	}
}

fn test_absolute_switch_recovers_candidates_with_unknown_fallback() {
	img := switch_fixture(false)
	p := discover(&img, &Options{ gap_scan: false, pointer_scan: false })!
	assert p.functions.len == 1
	f := &p.functions[0]
	assert f.blocks.len == 5
	assert f.diagnostics.any(it.contains('dynamic fallback retained'))
	for block in f.blocks {
		if block.end == .indirect_jump {
			assert block.edges.len == 2
			assert block.edges[0].target == 0x1010
			assert block.edges[1].target == 0x1018
		}
	}
}

fn test_pic_signed_relative_table() {
	img := switch_fixture(true)
	p := discover(&img, &Options{ gap_scan: false, pointer_scan: false })!
	f := &p.functions[0]
	assert f.blocks.len == 3
	assert f.blocks[0].end == .indirect_jump
	assert f.blocks[0].edges.len == 2
	assert f.blocks[0].edges[0].target == 0x1010
	assert f.blocks[0].edges[1].target == 0x1018
}
