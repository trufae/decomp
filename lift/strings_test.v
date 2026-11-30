// vtest vflags: -ownership
module lift

import encoding.hex
import ir
import os
import strconv
import x86
import image
import discover

fn string_test_function(bytes &[]u8) !ir.Function {
	ins := x86.decode(bytes, 0x1000)!
	mut f := ir.new_function('strings', 0x1000, .sysv)
	start := f.add_block(0x1000)
	end := lift_string(mut f, start, &ins) or { return error('not lifted: ${ins.text}') }
	zero := constant(mut f, end, 0, 64, ins.address)
	f.set_term(end, ir.Term{ kind: .ret, value: zero })
	return f
}

fn test_string_lifter_against_native_cpu() {
	$if amd64 && linux {
		source := os.join_path(@VMODROOT, 'lift', 'testdata', 'strings_native.c')
		path := os.join_path(os.vtmp_dir(), 'decomp_strings_${os.getpid()}')
		defer { os.rm(path) or {} }
		build := os.exec(['cc', '-O2', '-mno-red-zone', source, '-o', path.clone()])
		assert build.exit_code == 0, build.output
		run := os.exec([path.clone()])
		assert run.exit_code == 0, run.output
		mut cases := 0
		for line in run.output.split_into_lines() {
			parts := line.fields()
			assert parts.len == 14, line
			code := hex.decode(parts[0].clone()) or { panic(err) }
			instruction := x86.decode(&code, 0x1000) or { panic(err) }
			form := string_form(&instruction) or { panic('not a string instruction') }
			mut numbers := []u64{}
			for part in parts[1..12] {
				numbers << strconv.parse_uint(part, 16, 64) or { panic(err) }
			}
			original_bytes := hex.decode(parts[12].clone()) or { panic(err) }
			expected_bytes := hex.decode(parts[13].clone()) or { panic(err) }
			mut regs := []u64{len: ir.register_count}
			for index, root in [0, 1, 6, 7] { regs[root] = numbers[index] }
			for index, bit in [0, 2, 4, 6, 7, 11, 10] { regs[16 + index] = (numbers[4] >> bit) & 1 }
			mut memory := map[u64]u8{}
			for offset, byte in original_bytes { memory[numbers[10] + u64(offset)] = byte }
			before := string_test_function(&code) or { panic(err) }
			mut after := before.clone()
			ir.optimize(mut after) or { panic('${parts[0]}: ${err}') }
			for f in [&before, &after] {
				result := ir.evaluate(f, &regs, &memory, 10000) or { panic('${parts[0]} ${line}: ${err}') }
				for index, root in [0, 1, 6, 7] {
					mut expected := numbers[5 + index]
					// Upstream explicitly assumes the Haswell zero-count behavior.
					// Other CPUs preserve these upper halves, so check the source's
					// stated contract here and native results for every other case.
					if form.pointer_bits == 32 && (instruction.rep || instruction.repne)
						&& u32(numbers[1]) == 0 && (root == 1 || (form.kind == 0 && root in [
						6,
						7,
					]) || (form.kind == 1 && root == 7)) {
						assert expected == numbers[index] || expected == u64(u32(numbers[index]))
						expected = u64(u32(expected))
					}
					assert result.registers[root] == expected, '${parts[0]} r${root}: got ${result.registers[root]:x}, expected ${expected:x}'
				}
				for index, bit in [0, 2, 4, 6, 7, 11, 10] {
					assert result.registers[16 + index] == (numbers[9] >> bit) & 1, '${parts[0]} flag ${index}'
				}
				for offset, byte in expected_bytes {
					assert result.memory[numbers[10] + u64(offset)] == byte, '${parts[0]} memory ${offset}'
				}
			}
			cases++
		}
		assert cases == 960
	}
}

fn test_string_loop_continuation_and_ret_stack_adjustment() {
	code := [u8(0xf3), 0xa4, 0xb8, 0x2a, 0, 0, 0, 0xc2, 0x10, 0]
	img := image.Image{
		data:     code.clone()
		arch:     .x86_64
		format:   .elf
		abi:      .sysv
		entry:    0x1000
		mappings: [image.Mapping{ va: 0x1000, size: u64(code.len), file_size: u64(code.len), readable: true, executable: true }]
	}
	program := discover.discover(&img, &discover.Options{ gap_scan: false, pointer_scan: false }) or { panic(err) }
	f := function(&img, &program, &program.functions[0]) or { panic(err) }
	ir.verify(&f) or { panic(err) }
	mut regs := []u64{len: ir.register_count}
	regs[4] = 0x8000
	regs[1] = 2
	regs[6] = 0x2000
	regs[7] = 0x3000
	memory := {
		u64(0x2000): u8(7)
		u64(0x2001): u8(9)
	}
	result := ir.evaluate(&f, &regs, &memory, 10000) or { panic(err) }
	assert result.return_value == 42
	assert result.registers[4] == 0x8018
	assert result.memory[0x3000] == 7
	assert result.memory[0x3001] == 9
}

fn test_fs_gs_string_sources_remain_explicit_unknown_and_sse_movsd_is_not_string() {
	for code in [[u8(0x64), 0xf3, 0xa4], [u8(0x65), 0xac], [u8(0xf2), 0x0f, 0x10, 0xc1]] {
		ins := x86.decode(&code, 0x1000) or { panic(err) }
		assert string_form(&ins) == none
	}
}
