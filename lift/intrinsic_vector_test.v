// vtest vflags: -ownership
module lift

import encoding.hex
import ir
import os
import strconv
import x86

fn vector_intrinsic_function(bytes &[]u8) !ir.Function {
	ins := x86.decode(bytes, 0x1000)!
	mut f := ir.new_function('intrinsic_vector', 0x1000, .sysv)
	b := f.add_block(0x1000)
	if !lift_instruction(mut f, b, &ins) { return error('not lifted: ${ins.text}') }
	zero := constant(mut f, b, 0, 64, 0x1000)
	f.set_term(b, ir.Term{ kind: .ret, value: zero })
	ir.verify(&f)!
	return f
}

fn test_vector_pure_intrinsics_against_native_cpu() {
	$if amd64 && linux {
		source := os.join_path(@VMODROOT, 'lift', 'testdata', 'intrinsic_vector_native.c')
		path := os.join_path(os.vtmp_dir(), 'intrinsic_vector_${os.getpid()}')
		defer { os.rm(path) or {} }
		build := os.exec(['cc', '-O2', '-mno-red-zone', source, '-o', path.clone()])
		assert build.exit_code == 0, build.output
		run := os.exec([path.clone()])
		assert run.exit_code == 0, run.output
		mut cases := 0
		for line in run.output.split_into_lines() {
			if line.len == 0 { continue }
			parts := line.fields()
			assert parts.len == 18
			code := hex.decode(parts[0].clone()) or { panic(err) }
			mut values := []u64{}
			for part in parts[1..] { values << strconv.parse_uint(part, 16, 64) or { panic(err) } }
			mut regs := []u64{len: ir.register_count}
			for index in 0 .. 12 { regs[70 + index] = values[index] }
			for index, bit in [0, 2, 4, 6, 7, 11] { regs[16 + index] = (u64(0x8d7) >> bit) & 1 }
			memory := map[u64]u8{}
			before := vector_intrinsic_function(&code) or { panic(err) }
			mut after := before.clone()
			ir.optimize(mut after) or { panic(err) }
			for f in [&before, &after] {
				result := ir.evaluate(f, &regs, &memory, 10000) or { panic('${parts[0]}: ${err}') }
				for lane in 0 .. 4 {
					assert result.registers[70 + lane] == values[12 + lane], '${parts[0]} lane${lane}'
				}
				for lane in 4 .. 12 {
					assert result.registers[70 + lane] == regs[70 + lane]
				}
				for index, bit in [0, 2, 4, 6, 7, 11] {
					assert result.registers[16 + index] == (values[16] >> bit) & 1
				}
			}
			cases++
		}
		assert cases == 0 || cases >= 192 // AVX2 is optional on the testing host.
	}
}

struct OpaqueVectorCase {
	code      string
	name      string
	left      int
	right     int = -1
	immediate int = -1
	scalar    bool
	packed    bool
}

fn test_opaque_aes_and_reciprocal_projection_and_merge_contracts() {
	cases := [
		OpaqueVectorCase{'660f38dcc1', 'aesenc', 0, 1, -1, false, false},
		OpaqueVectorCase{'660f38ddc1', 'aesenclast', 0, 1, -1, false, false},
		OpaqueVectorCase{'660f38dec1', 'aesdec', 0, 1, -1, false, false},
		OpaqueVectorCase{'660f38dfc1', 'aesdeclast', 0, 1, -1, false, false},
		OpaqueVectorCase{'c4e271dcc2', 'aesenc', 1, 2, -1, false, false},
		OpaqueVectorCase{'c4e271ddc2', 'aesenclast', 1, 2, -1, false, false},
		OpaqueVectorCase{'c4e271dec2', 'aesdec', 1, 2, -1, false, false},
		OpaqueVectorCase{'c4e271dfc2', 'aesdeclast', 1, 2, -1, false, false},
		OpaqueVectorCase{'660f38dbc1', 'aesimc', 1, -1, -1, false, false},
		OpaqueVectorCase{'c4e279dbc1', 'aesimc', 1, -1, -1, false, false},
		OpaqueVectorCase{'660f3adfc136', 'aeskeygenassist', 1, -1, 0x36, false, false},
		OpaqueVectorCase{'c4e379dfc136', 'aeskeygenassist', 1, -1, 0x36, false, false},
		OpaqueVectorCase{'f30f53c1', 'rcpss', 1, 0, -1, true, false},
		OpaqueVectorCase{'f30f52c1', 'rsqrtss', 1, 0, -1, true, false},
		OpaqueVectorCase{'c5f253c2', 'rcpss', 2, 1, -1, true, false},
		OpaqueVectorCase{'c5f252c2', 'rsqrtss', 2, 1, -1, true, false},
		OpaqueVectorCase{'0f53c1', 'rcpps', 1, -1, -1, false, true},
		OpaqueVectorCase{'0f52c1', 'rsqrtps', 1, -1, -1, false, true},
		OpaqueVectorCase{'c5f853c1', 'rcpps', 1, -1, -1, false, true},
		OpaqueVectorCase{'c5f852c1', 'rsqrtps', 1, -1, -1, false, true},
		OpaqueVectorCase{'c5fc53c1', 'rcpps', 1, -1, -1, false, true},
		OpaqueVectorCase{'c5fc52c1', 'rsqrtps', 1, -1, -1, false, true},
	]
	mut registers := []u64{len: ir.register_count}
	for index in 70 .. 82 {
		registers[index] = u64(0xfedcba9876543210) + u64(index) * u64(0x0101010101010101)
	}
	memory := map[u64]u8{}
	options := ir.EvalOptions{ model_effects: true }
	for item in cases {
		code := hex.decode(item.code.clone()) or { panic(err) }
		ins := x86.decode(&code, 0x1000) or { panic(err) }
		bits := ins.operands[0].reg.width()
		before := vector_intrinsic_function(&code) or { panic(err) }
		mut after := before.clone()
		ir.optimize(mut after) or { panic(err) }
		mut expected := registers[70..74].clone()
		mut trace := ir.EvalTrace{}
		if item.scalar {
			args := [registers[70 + 4 * item.left] & 0xffffffff]
			site := ir.IntrinsicSite{ name: item.name.clone(), pure: true, result_bits: [32] }
			value := ir.intrinsic_values(&site, &args, 0x1000, options, mut trace) or { panic(err) }
			expected[0] = (registers[70 + 4 * item.right] & 0xffffffff00000000) | value[0]
			expected[1] = registers[71 + 4 * item.right]
		} else {
			for half in 0 .. bits / 128 {
				mut args := [registers[70 + 4 * item.left + half * 2],
					registers[71 + 4 * item.left + half * 2]]
				if item.right >= 0 {
					args << registers[70 + 4 * item.right]
					args << registers[71 + 4 * item.right]
				}
				if item.immediate >= 0 { args << u64(item.immediate) }
				site := ir.IntrinsicSite{
					name:        item.name.clone()
					pure:        true
					result_bits: [
						64,
						64,
					]
				}
				values := ir.intrinsic_values(&site, &args, 0x1000, options, mut trace) or { panic(err) }
				expected[half * 2] = values[0]
				expected[half * 2 + 1] = values[1]
			}
		}
		if bits == 128 && ins.encoding == .vex {
			expected[2] = 0
			expected[3] = 0
		}
		for f in [&before, &after] {
			result := ir.evaluate_with(f, &registers, &memory, 10000, options) or { panic(err) }
			assert result.registers[70..74] == expected, item.code
			for index in 74 .. 82 {
				assert result.registers[index] == registers[index]
			}
		}
	}
}
