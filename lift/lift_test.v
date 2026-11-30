// vtest vflags: -ownership
module lift

import discover
import image
import ir

fn machine_function(code []u8) !ir.Function {
	size := u64(code.len)
	img := image.Image{ data: code, arch: .x86_64, format: .elf, abi: .sysv, entry: 0x1000, mappings: [image.Mapping{ va: 0x1000, size: size, file_size: size, readable: true, executable: true }] }
	p := discover.discover(&img, &discover.Options{ gap_scan: false, pointer_scan: false })!
	return function(&img, &p, &p.functions[0])
}

fn test_add_wraps_at_operand_width_before_and_after_optimization() {
	original := machine_function([u8(0x89), 0xf8, 0x01, 0xf0, 0xc3])!
	ir.verify(&original)!
	mut optimized := original.clone()
	ir.optimize(mut optimized)!
	mem := map[u64]u8{}
	for x in [u64(0), 1, 0x7fffffff, 0xffffffff, 0x1234567800000001] {
		for y in [u64(0), 1, 0x80000000, 0xffffffff] {
			mut regs := []u64{len: 70}
			regs[7] = x
			regs[6] = y
			expected := (x + y) & 0xffffffff
			before := ir.evaluate(&original, &regs, &mem, 1000)!
			after := ir.evaluate(&optimized, &regs, &mem, 1000)!
			assert before.return_value == expected
			assert after.return_value == expected
		}
	}
}

fn test_loop_matches_reference_sum() {
	original := machine_function([u8(0x31), 0xc0, 0x85, 0xff, 0x7e, 0x06, 0x01, 0xf8, 0xff, 0xcf,
		0x75, 0xfa, 0xc3])!
	mut optimized := original.clone()
	ir.optimize(mut optimized)!
	mem := map[u64]u8{}
	for n in 0 .. 101 {
		mut regs := []u64{len: 70}
		regs[7] = u64(n)
		before := ir.evaluate(&original, &regs, &mem, 100000)!
		after := ir.evaluate(&optimized, &regs, &mem, 100000)!
		assert before.return_value == u64(n * (n + 1) / 2)
		assert after.return_value == before.return_value
	}
}

fn test_subregister_writes_and_sign_extension() {
	mem := map[u64]u8{}
	// mov ah,0x12; mov al,0x34; ret, preserving the upper 48 bits.
	f := machine_function([u8(0xb4), 0x12, 0xb0, 0x34, 0xc3])!
	mut regs := []u64{len: 70}
	regs[0] = 0xabcdef9876543210
	r := ir.evaluate(&f, &regs, &mem, 1000)!
	assert r.return_value == 0xabcdef9876541234
	// movsxd rax,edi; ret
	g := machine_function([u8(0x48), 0x63, 0xc7, 0xc3])!
	regs[7] = 0xffffffff
	result := ir.evaluate(&g, &regs, &mem, 1000)!
	assert result.return_value == ~u64(0)
}

fn test_unsupported_instruction_is_an_observable_effect() {
	f := machine_function([u8(0x0f), 0xa2, 0xc3])! // cpuid
	ir.verify(&f)!
	assert f.effects.len == 1
	assert f.effects[0].writes.len > 0
	text := ir.emit(&f)
	assert text.contains('__unknown(')
	assert text.contains('cpuid')
}
