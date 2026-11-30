// vtest vflags: -ownership
module discover

import image

fn graph_image(code []u8) image.Image {
	size := u64(code.len)
	return image.Image{ data: code, arch: .x86_64, format: .elf, abi: .sysv, entry: 0x1000, mappings: [image.Mapping{ va: 0x1000, size: size, file_size: size, readable: true, executable: true }] }
}

fn test_recovers_loop_and_exit_without_speculative_edges() {
	img := graph_image([u8(0x31), 0xc0, 0x85, 0xff, 0x7e, 0x06, 0x01, 0xf8, 0xff, 0xcf, 0x75, 0xfa,
		0xc3])
	p := discover(&img, &Options{ gap_scan: false, pointer_scan: false })!
	assert p.functions.len == 1
	f := &p.functions[0]
	assert f.instructions.len == 7
	assert f.size == 13
	assert f.blocks.len == 3
	assert f.blocks[0].end == .branch
	assert f.blocks[0].edges[0].target == 0x100c
	assert f.blocks[1].edges[0].target == 0x1006
	assert f.blocks[2].end == .ret
}

fn test_call_discovers_callee_and_retains_fallthrough() {
	img := graph_image([u8(0xe8), 1, 0, 0, 0, 0xc3, 0xb8, 42, 0, 0, 0, 0xc3])
	p := discover(&img, &Options{ gap_scan: false, pointer_scan: false })!
	assert p.functions.len == 2
	assert p.functions[0].address == 0x1000
	assert p.functions[1].address == 0x1006
	assert p.functions[0].calls[0].target == 0x1006
	assert p.functions[0].instructions.len == 2
}

fn test_direct_tail_wrapper_is_not_an_indirect_import_thunk() {
	mut code := []u8{len: 22, init: 0xcc}
	for i, byte in [u8(0xbf), 1, 0, 0, 0, 0xe9, 6, 0, 0, 0] { code[i] = byte }
	for i, byte in [u8(0xff), 0x25, 0xea, 0x0f, 0, 0] { code[16 + i] = byte }
	img := image.Image{
		data:         code
		arch:         .x86_64
		format:       .elf
		abi:          .sysv
		entry:        0x1000
		mappings:     [image.Mapping{ va: 0x1000, size: 22, file_size: 22, readable: true, executable: true }]
		imports:      [image.Import{ name: 'fprintf', library: 'libc.so.6', slot: 0x2000, stub: 0x1010 }]
		import_stubs: {
			u64(0x1010): u64(0x2000)
		}
	}
	p := discover(&img, &Options{ gap_scan: false, pointer_scan: false })!
	wrapper := p.find_address(0x1000) or { panic('wrapper missing') }
	stub := p.find_address(0x1010) or { panic('stub missing') }
	assert !p.functions[wrapper].import_thunk
	assert p.functions[wrapper].calls[0].target == 0x1010
	assert !p.functions[wrapper].calls[0].indirect
	assert p.functions[stub].import_thunk
	assert p.functions[stub].calls[0].slot == 0x2000
}

fn test_invalid_bytes_and_indirect_jump_remain_visible() {
	img := graph_image([u8(0x0f)])
	p := discover(&img, &Options{ gap_scan: false, pointer_scan: false })!
	assert p.functions.len == 1
	assert p.functions[0].diagnostics.len > 0
	indirect := graph_image([u8(0xff), 0xe0])
	q := discover(&indirect, &Options{ gap_scan: false, pointer_scan: false })!
	// A pointer-shaped jump with the frame released is an indirect tail call.
	assert q.functions[0].blocks[0].end == .tail_call
	assert q.functions[0].blocks[0].edges.len == 0
	assert !q.functions[0].noreturn
}

fn test_noreturn_decoration_preserves_symbol_spelling() {
	for name in ['abort', '__assert_fail', 'pthread_exit', '__imp_ExitProcess',
		'__stack_chk_fail@@GLIBC_2.4'] {
		assert default_noreturn(&name)
	}
	for name in ['important_abort', 'mabort', 'ordinary_function'] {
		assert !default_noreturn(&name)
	}
}

fn test_noreturn_requires_import_identity_evidence() {
	code := [u8(0xff), 0x15, 0xfa, 0x0f, 0, 0, 0xc3]
	img := image.Image{ data: code, arch: .x86_64, format: .pe, abi: .win64, entry: 0x1000, mappings: [image.Mapping{ va: 0x1000, size: 7, file_size: 7, readable: true, executable: true }], imports: [image.Import{ name: 'exit', library: 'game.dll', slot: 0x2000 }] }
	unknown := discover(&img, &Options{ gap_scan: false, pointer_scan: false })!
	assert unknown.functions[0].instructions.len == 2
	assert unknown.functions[0].blocks[0].end == .ret
	known := discover(&img, &Options{
		gap_scan:           false
		pointer_scan:       false
		noreturn_addresses: {
			u64(0x2000): true
		}
	})!
	assert known.functions[0].instructions.len == 1
	assert known.functions[0].blocks[0].end == .noreturn
}
