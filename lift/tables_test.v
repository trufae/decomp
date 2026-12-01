// vtest vflags: -ownership
module lift

import discover
import image
import ir

fn test_recovered_switch_uses_runtime_pointer_and_retains_fallback() {
	mut data := []u8{len: 0x118}
	// The mask proves the two-entry selector bound before the indirect jump.
	for i, b in [u8(0x83), 0xe7, 1, 0xff, 0x24, 0xfd, 0, 0x11, 0, 0] { data[i] = b }
	for offset, value in {
		0x10: u8(17)
		0x18: u8(34)
	} {
		data[offset] = 0xb8
		data[offset + 1] = value
		data[offset + 5] = 0xc3
	}
	for i in 0 .. 8 {
		data[0x100 + i] = u8(u64(0x1010) >> (8 * i))
		data[0x108 + i] = u8(u64(0x1018) >> (8 * i))
	}
	mut img := image.Image{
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
	p := discover.discover(&img, &discover.Options{ gap_scan: false, pointer_scan: false, unproven_tables: false })!
	assert p.functions[0].tables.len == 1
	assert p.functions[0].tables[0].bound_proven
	assert p.functions[0].tables[0].targets == [u64(0x1010), 0x1018]
	mut f := function(&img, &p, &p.functions[0])!
	ir.verify(&f)!
	ir.optimize(mut f)!
	mut static_ir := static_function(&img, &p, &p.functions[0])!
	ir.verify(&static_ir)!
	ir.optimize_with(mut static_ir, &img)!
	assert static_ir.blocks.all(it.term.kind != .indirect_jump)
	assert static_ir.insts.all(it.op != .load)
	mut unproven := p.functions[0].clone()
	unproven.tables[0].bound_proven = false
	fallback := static_function(&img, &p, &unproven)!
	assert fallback.blocks.any(it.term.kind == .indirect_jump)
	mut regs := []u64{len: ir.register_count}
	mut memory := map[u64]u8{}
	for i in 0 .. 0x18 { memory[u64(0x1100 + i)] = img.data[0x100 + i] }
	for index, expected in [u64(17), 34] {
		regs[7] = u64(index)
		result := ir.evaluate(&f, &regs, &memory, 1000)!
		assert result.return_value == expected
		static_result := ir.evaluate(&static_ir, &regs, &memory, 1000)!
		assert static_result.return_value == expected
	}
	// Change the evaluator's table-memory snapshot: retain the dynamic fallback.
	for i in 0 .. 8 { memory[u64(0x1100 + i)] = u8(u64(0x12345678) >> (8 * i)) }
	regs[7] = 0
	if _ := ir.evaluate(&f, &regs, &memory, 1000) {
		assert false
	} else {
		assert err.msg().contains('indirect_jump')
	}
	text := ir.emit(&f)
	assert text.contains('__indirect_jump(')
	img.mappings[1] = image.Mapping{ va: 0x1100, size: 0x18, file_offset: 0x100, file_size: 0x18, readable: true, writable: true }
	writable := static_function(&img, &p, &p.functions[0])!
	assert writable.blocks.any(it.term.kind == .indirect_jump)
}
