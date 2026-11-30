module image

fn constant_test_image(writable bool, relro bool) Image {
	return Image{ data: []u8{len: 256, init: u8(index)}, mappings: [Mapping{ va: 0x1000, size: 512, file_size: 256, readable: true, writable: writable, relro: relro }] }
}

fn test_immutable_bytes_and_zero_fill() {
	img := constant_test_image(false, false)
	assert img.read_constant(0x1004, 32)? == 0x07060504
	assert img.read_constant(0x10fc, 64)? == 0xfffefdfc
	assert img.read_constant(0x1100, 64)? == 0
	assert img.constant_bytes(0x1010, 16)? == []u8{len: 16, init: u8(index + 16)}
	if _ := img.read_constant(0x11fc, 64) {
		assert false
	}
	if _ := img.read_constant(~u64(0) - 2, 64) {
		assert false
	}
	if _ := img.constant_bytes(0x1000, 65) {
		assert false
	}
	writable := constant_test_image(true, false)
	if _ := writable.read_constant(0x1000, 8) {
		assert false
	}
}

fn test_loader_relocations_and_runtime_slot_overlap() {
	mut img := constant_test_image(false, true)
	img.pointers << PointerSlot{ slot: 0x1010, target: 0x4242 }
	img.pointers << PointerSlot{ slot: 0x1040, target: 0x5555, ifunc: true }
	img.imports << Import{ slot: 0x1020, name: 'puts' }
	assert img.read_constant(0x1010, 64)? == 0x4242
	for address in [u64(0x1020), 0x1030, 0x100c, 0x1040, 0x1044] {
		if _ := img.read_constant(address, 64) {
			assert false
		}
	}
	if _ := img.read_constant(0x1010, 32) {
		assert false
	}
	if _ := img.read_constant(0x1014, 32) {
		assert false
	}
	if _ := img.constant_bytes(0x1008, 16) {
		assert false
	}
}

fn test_loader_private_sections_and_cross_section_reads() {
	mut img := constant_test_image(false, false)
	img.sections << Section{ name: '.rdata', address: 0x1000, size: 0x80, kind: .readonly }
	img.sections << Section{ name: '.00cfg', address: 0x1080, size: 0x40, kind: .readonly }
	img.sections << Section{ name: '.tdata', address: 0x10c0, size: 0x40, kind: .other }
	assert img.read_constant(0x1000, 64)? == 0x0706050403020100
	for address in [u64(0x1080), 0x10c0, 0x107c] {
		if _ := img.read_constant(address, 64) {
			assert false
		}
	}
}
