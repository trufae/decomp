// SPDX-License-Identifier: MIT
module ir

fn test_source_generator_structured_and_stress_programs_across_all_passes() {
	immutable := ConstMemory(EmptyConstMemory{})
	mut skip := [register_count]bool{}
	skip[4] = true
	mut events := u64(0)
	mut limits := 0
	for shape in [GenerateShape.stress, .lifted] {
		for seed in 1 .. 101 {
			before := generate_function(u64(seed), GenerateConfig{
				shape:                  shape
				blocks:                 2 + seed % 9
				instructions_per_block: 3 + seed % 5
				abi:                    if seed % 2 == 0 {
					Abi.sysv
				} else {
					Abi.win64
				}
			})
			verify(&before) or { panic('generated ${shape} seed ${seed}: ${err}\n${format_ir(&before)}') }
			mut after := before.clone()
			build_ssa(mut after) or { panic('SSA ${shape} seed ${seed}: ${err}\n${format_ir(&before)}') }
			options := EquivOptions{ runs: 8, seed: u64(seed * 731 + 19), step_limit: 2400, scribble_skip: skip }
			check_equivalent(&before, &after, &options, &immutable) or { panic('SSA ${shape} seed ${seed}: ${err}\n${format_ir(&before)}\n${format_ir(&after)}') }
			optimize(mut after) or { panic('optimize ${shape} seed ${seed}: ${err}\n${format_ir(&before)}') }
			stats := check_equivalent(&before, &after, &options, &immutable) or { panic('optimize ${shape} seed ${seed}: ${err}\n${format_ir(&before)}\n${format_ir(&after)}') }
			events += stats.events
			limits += stats.step_limited
			first := after.clone()
			optimize(mut after) or { panic(err) }
			assert first == after, 'optimizer did not reach fixed point for ${shape} seed ${seed}'
			prepare_structure(mut after) or { panic('recover ${shape} seed ${seed}: ${err}') }
			lowered := unthread(&after) or { panic('unthread ${shape} seed ${seed}: ${err}') }
			check_equivalent(&before, &lowered, &options, &immutable) or { panic('lowered ${shape} seed ${seed}: ${err}\n${format_ir(&before)}\n${format_ir(&after)}') }
		}
	}
	assert events > 1000
	assert limits > 0
}

fn test_division_magic_generator_exhaustive_eight_bit_values() {
	for divisor in 2 .. 256 {
		multiplier, extra, shift := unsigned_division_magic(u64(divisor), 8) or { panic('missing unsigned magic') }
		for value in 0 .. 256 {
			high := u64(value) * multiplier >> 8
			q := if extra {
				(high + ((u64(value) - high) >> 1)) >> (shift - 1)
			} else {
				high >> shift
			}
			assert q == u64(value / divisor), 'unsigned divisor ${divisor}, value ${value}'
		}
	}
	for divisor in 2 .. 128 {
		multiplier, shift := signed_division_magic(u64(divisor), 8) or { panic('missing signed magic') }
		for value in -128 .. 128 {
			mut high := (i64(value) * sign_extend(multiplier, 8)) >> 8
			if multiplier & 0x80 != 0 { high += value }
			q := (high >> shift) - (i64(value) >> 7)
			assert q == value / divisor, 'signed divisor ${divisor}, value ${value}'
		}
	}
}

fn test_epoch_scheduler_skips_unchanged_dependency_cones() {
	mut f := new_function('sparse_rewrite', 0, .sysv)
	b := f.add_block(0)
	x := f.append(b, Inst{ op: .entry_reg, bits: 64, reg: 7 })
	zero := f.append(b, Inst{ op: .constant, bits: 64 })
	changed := f.append(b, Inst{ op: .add, bits: 64, a: x, b: zero })
	for i in 0 .. 300 {
		address := f.append(b, Inst{ op: .constant, bits: 64, imm: u64(0x10000 + 8 * i) })
		value := f.append(b, Inst{ op: .constant, bits: 64, imm: u64(1000 + i) })
		f.append(b, Inst{ op: .store, bits: 64, a: address, b: value })
	}
	f.set_term(b, Term{ kind: .ret, value: changed })
	count := f.insts.len
	immutable := ConstMemory(EmptyConstMemory{})
	stats := optimize_with(mut f, &immutable) or { panic(err) }
	assert stats.rounds >= 2
	assert stats.visits < u64(count * 2), 'unchanged cones were revisited: ${stats.visits}/${count}'
}
