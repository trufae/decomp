// vtest vflags: -ownership
module lift

import encoding.hex
import ir
import os
import strconv
import x86

fn run_extra_vector_test(code &[]u8, regs &[]u64, mem &map[u64]u8) !ir.EvalResult {
	ins := x86.decode(code, 0x1000)!
	mut f := ir.new_function('vector_test', 0x1000, .sysv)
	block := f.add_block(0x1000)
	if !lift_vector(mut f, block, &ins) { return error('not lifted: ${ins.text}') }
	zero := constant(mut f, block, 0, 64, 0x1000)
	f.set_term(block, ir.Term{ kind: .ret, value: zero })
	before := ir.evaluate(&f, regs, mem, 10000)!
	ir.optimize(mut f)!
	after := ir.evaluate(&f, regs, mem, 10000)!
	assert before.registers == after.registers
	assert before.stores == after.stores
	assert before.memory == after.memory
	return after
}

fn test_remaining_vector_families_against_native_cpu() {
	$if amd64 && !windows {
		source := os.join_path(@VMODROOT, 'lift', 'testdata', 'vector_extra_native.c')
		binary_path := os.join_path(os.vtmp_dir(), 'decomp_vector_extra_native_${os.getpid()}')
		defer { os.rm(binary_path) or {} }
		build := os.exec(['cc', '-O0', '-mno-red-zone', '-mavx2', '-mfma', source, '-o',
			binary_path.clone()])
		assert build.exit_code == 0, build.output
		run := os.exec([binary_path.clone()])
		assert run.exit_code == 0, run.output
		// The oracle also checks memory, flags, VEX upper lanes, and fused rounding.
		// Semantic tests below remain available on hosts without AVX2/FMA.
		if run.output.len == 0 { return }
		mut cases := 0
		for line in run.output.split_into_lines() {
			parts := line.fields()
			assert parts.len == 24
			code := hex.decode(parts[0].clone()) or { panic(err) }
			mut v := []u64{}
			for part in parts[1..] { v << strconv.parse_uint(part, 16, 64) or { panic(err) } }
			mut regs := []u64{len: ir.register_count}
			regs[0] = v[20]
			for i in 0 .. 12 { regs[70 + i] = v[i] }
			for flag in 16 .. 22 { regs[flag] = 1 }
			mut mem := map[u64]u8{}
			for lane in 0 .. 4 {
				for byte in 0 .. 8 {
					mem[v[20] + u64(lane * 8 + byte)] = u8(v[4 + lane] >> (8 * byte))
				}
			}
			result := run_extra_vector_test(&code, &regs, &mem) or { panic('${parts[0]}: ${err}') }
			for lane in 0 .. 4 {
				assert !result.undefined_registers[70 + lane]
				assert result.registers[70 + lane] == v[12 + lane], '${parts[0]} lane ${lane}: got ${result.registers[70 + lane]:x}, expected ${v[12 + lane]:x}'
				for byte in 0 .. 8 {
					assert result.memory[v[20] + u64(lane * 8 + byte)] == u8(v[16 + lane] >> (8 * byte)), '${parts[0]} memory lane ${lane} byte ${byte}'
				}
			}
			assert result.registers[0] == v[21], '${parts[0]} RAX mismatch'
			for root, bit in [0, 2, 4, 6, 7, 11] {
				assert result.registers[16 + root] == (v[22] >> bit) & 1, '${parts[0]} flag ${root}'
			}
			cases++
		}
		assert cases == 9640
	}
}

fn test_small_packed_extension_reads_only_the_declared_memory() {
	// PMOVSXBQ loads two bytes, even though its destination is an XMM register.
	code := hex.decode('660f382200') or { panic(err) }
	mut regs := []u64{len: ir.register_count}
	regs[0] = 0x1ffe
	regs[72] = 0x12345678
	regs[73] = 0x87654321
	memory := {
		u64(0x1ffe): u8(0x80)
		u64(0x1fff): u8(0x7f)
	}
	result := run_extra_vector_test(&code, &regs, &memory) or { panic(err) }
	assert result.registers[70] == 0xffffffffffffff80
	assert result.registers[71] == 0x7f
	assert result.registers[72] == 0x12345678
	assert result.registers[73] == 0x87654321
}

fn test_float_predicate_ordered_and_unordered_nan_masks() {
	mem := map[u64]u8{}
	mut regs := []u64{len: ir.register_count}
	regs[74] = 0x7ff8000012345678
	regs[75] = 0x1122334455667788
	regs[78] = 0x3ff0000000000000
	// VCMPsd xmm0,xmm1,xmm2,imm: a NaN versus 1.0, preserving source1 high64.
	for predicate in 0 .. 32 {
		code := [u8(0xc5), 0xf3, 0xc2, 0xc2, u8(predicate)]
		result := run_extra_vector_test(&code, &regs, &mem) or { panic(err) }
		true_predicates := [3, 4, 5, 6, 8, 9, 10, 15]
		expected := if predicate & 15 in true_predicates { ~u64(0) } else { u64(0) }
		assert result.registers[70] == expected
		assert result.registers[71] == regs[75]
		assert result.registers[72] == 0 && result.registers[73] == 0
	}
}

fn test_mxcsr_and_segment_base_explicit_effects() {
	mut regs := []u64{len: ir.register_count}
	regs[0] = 0x1000
	regs[56] = 0x1234567887654321
	regs[57] = 0x56789abcdef01234
	mut memory := map[u64]u8{}
	for i, value in [u8(0x80), 0x3f, 0, 0] { memory[0x1000 + u64(i)] = value }
	load := hex.decode('0fae10') or { panic(err) }
	loaded := run_extra_vector_test(&load, &regs, &memory) or { panic(err) }
	assert loaded.registers[55] == 0x3f80
	read_fs := hex.decode('f30faec0') or { panic(err) }
	fs := run_extra_vector_test(&read_fs, &regs, &memory) or { panic(err) }
	assert fs.registers[0] == 0x87654321
	read_gs := hex.decode('f3480faec8') or { panic(err) }
	gs := run_extra_vector_test(&read_gs, &regs, &memory) or { panic(err) }
	assert gs.registers[0] == regs[57]
	write_fs := hex.decode('f30faed0') or { panic(err) }
	written := run_extra_vector_test(&write_fs, &regs, &memory) or { panic(err) }
	assert written.registers[56] == 0x1000
	ins := x86.decode(&load, 0x1000) or { panic(err) }
	mut f := ir.new_function('mxcsr_write', 0x1000, .sysv)
	block := f.add_block(0x1000)
	assert lift_vector(mut f, block, &ins)
	assert f.notes.len == 1 && f.notes[0].contains('default rounding mode')
}
