// vtest vflags: -ownership
module lift

import encoding.hex
import ir
import os
import strconv
import x86

fn extra_function(bytes &[]u8) !ir.Function {
	ins := x86.decode(bytes, 0x1000)!
	mut f := ir.new_function('extra', 0x1000, .sysv)
	b := f.add_block(0x1000)
	if !lift_instruction(mut f, b, &ins) {
		return error('not lifted: ${ins.text}; ${ins.operands}')
	}
	zero := constant(mut f, b, 0, 64, 0x1000)
	f.set_term(b, ir.Term{ kind: .ret, value: zero })
	ir.verify(&f)!
	return f
}

fn extra_native_output(name string) !string {
	source := os.join_path(@VMODROOT, 'lift', 'testdata', '${name}_native.c')
	path := os.join_path(os.vtmp_dir(), 'decomp_${name}_${os.getpid()}')
	defer { os.rm(path) or {} }
	build := os.exec(['cc', '-O2', '-mno-red-zone', source, '-o', path.clone()])
	if build.exit_code != 0 { return error(build.output) }
	run := os.exec([path.clone()])
	if run.exit_code != 0 { return error('native oracle failed (${run.exit_code}): ${run.output}') }
	return run.output
}

fn test_remaining_scalar_families_against_native_cpu() {
	$if amd64 && linux {
		output := extra_native_output('scalar_extra') or { panic(err) }
		memory := map[u64]u8{}
		mut cases := 0
		for line in output.split_into_lines() {
			parts := line.fields()
			assert parts.len == 12
			code := hex.decode(parts[0].clone()) or { panic(err) }
			mut values := []u64{}
			for part in parts[1..] { values << strconv.parse_uint(part, 16, 64) or { panic(err) } }
			mut regs := []u64{len: ir.register_count}
			for index, root in [0, 3, 1, 2] { regs[root] = values[index] }
			for root, bit in [0, 2, 4, 6, 7, 11] { regs[16 + root] = (values[4] >> bit) & 1 }
			before := extra_function(&code) or { panic(err) }
			mut after := before.clone()
			ir.optimize(mut after) or { panic('${parts[0]}: ${err}') }
			for f in [&before, &after] {
				result := ir.evaluate(f, &regs, &memory, 10000) or { panic('${parts[0]}: ${err}') }
				for index, root in [0, 3, 1, 2] {
					assert result.registers[root] == values[5 + index], '${line} r${root} got ${result.registers[root]:x}'
				}
				for root, bit in [0, 2, 4, 6, 7, 11] {
					if values[10] & (u64(1) << bit) != 0 {
						assert !result.undefined_registers[16 + root], '${parts[0]} flag${root} unexpectedly undefined'
						assert result.registers[16 + root] == (values[9] >> bit) & 1, '${line} flag${root}'
					}
				}
			}
			cases++
		}
		assert cases >= 168
	}
}

fn test_remaining_scalar_memory_and_enter_against_native_cpu() {
	$if amd64 && linux {
		output := extra_native_output('scalar_memory') or { panic(err) }
		mut cases := 0
		for line in output.split_into_lines() {
			parts := line.fields()
			assert parts.len == 20
			code := hex.decode(parts[0].clone()) or { panic(err) }
			mut values := []u64{}
			for part in parts[1..18] {
				values << strconv.parse_uint(part, 16, 64) or { panic(err) }
			}
			original := hex.decode(parts[18].clone()) or { panic(err) }
			expected := hex.decode(parts[19].clone()) or { panic(err) }
			mut regs := []u64{len: ir.register_count}
			for index, root in [0, 3, 1, 2, 6, 5, 4] { regs[root] = values[index] }
			for root, bit in [0, 2, 4, 6, 7, 11] { regs[16 + root] = (values[7] >> bit) & 1 }
			mut memory := map[u64]u8{}
			for offset, byte in original { memory[values[16] + u64(offset)] = byte }
			before := extra_function(&code) or { panic(err) }
			mut after := before.clone()
			ir.optimize(mut after) or { panic('${parts[0]}: ${err}') }
			for f in [&before, &after] {
				result := ir.evaluate(f, &regs, &memory, 10000) or { panic('${parts[0]}: ${err}') }
				for index, root in [0, 3, 1, 2, 6, 5, 4] {
					assert result.registers[root] == values[8 + index], '${parts[0]} r${root} got ${result.registers[root]:x}, expected ${values[8 + index]:x}'
				}
				for root, bit in [0, 2, 4, 6, 7, 11] {
					assert result.registers[16 + root] == (values[15] >> bit) & 1, '${parts[0]} flag${root}'
				}
				for offset, byte in expected {
					assert result.memory[values[16] + u64(offset)] == byte, '${parts[0]} memory${offset}'
				}
			}
			cases++
		}
		assert cases >= 40
	}
}

fn test_named_impure_intrinsics_keep_results_order_and_register_widths() {
	for bytes in [[u8(0x0f), 0xa2], [u8(0x0f), 0x31], [u8(0x0f), 0x01, 0xf9], [u8(0x0f), 0x01,
		0xd0], [u8(0x48), 0x0f, 0xc7, 0xf0], [u8(0x66), 0x0f, 0xc7, 0xf8], [u8(0xf3), 0x90],
		[u8(0x0f), 0xae, 0xe8], [u8(0x0f), 0xae, 0xf0], [u8(0x0f), 0xae, 0xf8]] {
		before := extra_function(&bytes) or { panic(err) }
		assert before.intrinsics.len == 1
		assert !before.intrinsics[0].pure
		mut after := before.clone()
		ir.optimize(mut after) or { panic(err) }
		regs := []u64{len: ir.register_count, init: ~u64(0)}
		memory := map[u64]u8{}
		a := ir.evaluate_with(&before, &regs, &memory, 1000, ir.EvalOptions{ model_effects: true }) or { panic(err) }
		b := ir.evaluate_with(&after, &regs, &memory, 1000, ir.EvalOptions{ model_effects: true }) or { panic(err) }
		assert a.registers == b.registers
		name := &before.intrinsics[0].name
		if *name == 'cpuid' {
			for reg in [0, 3, 1, 2] {
				assert a.registers[reg] <= 0xffffffff
			}
		}
		if *name in ['rdtsc', 'rdtscp', 'xgetbv'] {
			assert a.registers[0] <= 0xffffffff
			assert a.registers[2] <= 0xffffffff
		}
		if *name == 'rdtscp' {
			assert a.registers[1] <= 0xffffffff
		}
		if *name == 'rdseed' {
			assert a.registers[0] & 0xffffffffffff0000 == 0xffffffffffff0000
		}
		if *name in ['rdrand', 'rdseed'] {
			for root in 17 .. 22 {
				assert a.registers[root] == 0
			}
		}
	}
}
