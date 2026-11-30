// vtest vflags: -ownership
module ir

fn test_ieee_floating_operations_and_no_host_constant_folding() {
	assert eval_scalar(.fadd, 32, 0x3fc00000, 0x40100000, 0, 32, 32, 0)! == 0x40700000
	assert eval_scalar(.fdiv, 32, 0x3f800000, 0, 0, 32, 32, 0)! == 0x7f800000
	assert eval_scalar(.fsqrt, 64, 0x4010000000000000, 0, 0, 64, 64, 0)! == 0x4000000000000000
	assert eval_scalar(.feq, 1, 0x7fc00000, 0x7fc00000, 0, 32, 32, 0)! == 0
	assert eval_scalar(.funordered, 1, 0x7fc00000, 0x3f800000, 0, 32, 32, 0)! == 1
	assert eval_scalar(.fle, 1, 0x80000000, 0, 0, 32, 32, 0)! == 1
	mut f := new_function('float_constants', 0x7100, .sysv)
	b := f.add_block(0x7100)
	x := f.append(b, Inst{ op: .constant, bits: 32, imm: 0x3fc00000 })
	y := f.append(b, Inst{ op: .constant, bits: 32, imm: 0x40100000 })
	added := f.append(b, Inst{ op: .fadd, bits: 32, a: x, b: y })
	f.set_term(b, Term{ kind: .ret, value: added })
	optimize(mut f)!
	assert f.insts[added].op == .fadd
	assert emit(&f).contains('__fadd(0x3fc00000ULL, 0x40100000ULL, 32)')
}

fn test_vector_lane_liveness_and_abi_clobbers() {
	mut f := new_function('vector_lanes', 0x7200, .sysv)
	b := f.add_block(0x7200)
	x := f.append(b, Inst{ op: .get_reg, reg: 70 })
	y := f.append(b, Inst{ op: .get_reg, reg: 74 })
	added := f.append(b, Inst{ op: .add, a: x, b: y })
	f.set_term(b, Term{ kind: .ret, value: added })
	f.infer_parameters()
	assert f.params == [70, 74]
	assert register_name(70) == 'xmm0_lo64'
	assert register_name(133) == 'ymm15_hi_hi64'
	assert 94 !in caller_saved_registers(.win64)
	assert 96 in caller_saved_registers(.win64)
	assert 94 in caller_saved_registers(.sysv)
	assert 58 in caller_saved_registers(.win64)
	assert 69 in caller_saved_registers(.sysv)
	assert 66 !in caller_saved_registers(.sysv)
}

fn test_float_conversions_rounding_and_masked_invalid() {
	assert eval_scalar(.sitofp, 32, 0xfffffffd, 0, 0, 32, 32, 0)! == 0xc0400000
	assert eval_scalar(.sitofp, 64, 0xfffffffd, 0, 0, 32, 32, 0)! == 0xc008000000000000
	assert eval_scalar(.fconvert, 64, 0x3fc00000, 0, 0, 32, 32, 0)! == 0x3ff8000000000000
	assert eval_scalar(.fconvert, 32, 0x3ff8000000000000, 0, 0, 64, 64, 0)! == 0x3fc00000
	assert eval_scalar(.fptosi_trunc, 32, 0xc006000000000000, 0, 0, 64, 64, 0)! == 0xfffffffe
	assert eval_scalar(.fptosi_round, 32, 0x4004000000000000, 0, 0, 64, 64, 0)! == 2
	assert eval_scalar(.fptosi_round, 32, 0x400c000000000000, 0, 0, 64, 64, 0)! == 4
	assert eval_scalar(.fptosi_round, 32, 0xc004000000000000, 0, 0, 64, 64, 0)! == 0xfffffffe
	assert eval_scalar(.fptosi_round, 32, 0x7ff8000000000000, 0, 0, 64, 64, 0)! == 0x80000000
	assert eval_scalar(.fptosi_trunc, 64, 0x7ff0000000000000, 0, 0, 64, 64, 0)! == 0x8000000000000000
	assert eval_scalar(.fptosi_trunc, 64, 0x43e0000000000000, 0, 0, 64, 64, 0)! == 0x8000000000000000
	assert eval_scalar(.fptosi_trunc, 64, 0x43dfffffffffffff, 0, 0, 64, 64, 0)! == 0x7ffffffffffffc00
	assert eval_scalar(.fptosi_trunc, 64, 0xc3e0000000000000, 0, 0, 64, 64, 0)! == 0x8000000000000000
}

fn test_scalar_widths_and_traps() {
	for bits in [8, 16, 32, 64] {
		mask := width_mask(bits)
		assert eval_scalar(.add, bits, mask, 1, 0, bits, bits, 0)! == 0
		assert eval_scalar(.sub, bits, 0, 1, 0, bits, bits, 0)! == mask
		assert eval_scalar(.rol, bits, 1, u64(bits), 0, bits, bits, 0)! == 1
		assert eval_scalar(.shl, bits, 1, u64(bits), 0, bits, bits, 0)! == 0
		assert eval_scalar(.ashr, bits, mask, u64(bits + 5), 0, bits, bits, 0)! == mask
		assert eval_scalar(.add_carry, 1, mask, 1, 0, bits, bits, 0)! == 1
		assert eval_scalar(.sub_borrow, 1, 0, 0, 1, bits, bits, 0)! == 1
		assert eval_scalar(.add_overflow, 1, mask >> 1, 1, 0, bits, bits, 0)! == 1
		assert eval_scalar(.sub_overflow, 1, u64(1) << (bits - 1), 1, 0, bits, bits, 0)! == 1
		if _ := eval_scalar(.udiv, bits, 1, 0, 0, bits, bits, 0) {
			assert false
		}
		if _ := eval_scalar(.sdiv, bits, u64(1) << (bits - 1), mask, 0, bits, bits, 0) {
			assert false
		}
		if _ := eval_scalar(.srem, bits, u64(1) << (bits - 1), mask, 0, bits, bits, 0) {
			assert false
		}
	}
	assert eval_scalar(.mul_hi_u, 64, ~u64(0), ~u64(0), 0, 64, 64, 0)! == ~u64(1)
	assert eval_scalar(.mul_hi_s, 64, ~u64(0), 2, 0, 64, 64, 0)! == ~u64(0)
	assert eval_scalar(.mul_hi_s, 64, ~u64(0), ~u64(0), 0, 64, 64, 0)! == 0
	for bits in [33, 48, 63] {
		mask := width_mask(bits)
		assert eval_scalar(.mul_hi_u, bits, mask, mask, 0, bits, bits, 0)! == mask - 1
		assert eval_scalar(.mul_hi_s, bits, mask, mask, 0, bits, bits, 0)! == 0
	}
	assert eval_scalar(.parity, 1, 0xff, 0, 0, 8, 8, 0)! == 1
	assert eval_scalar(.parity, 1, 1, 0, 0, 8, 8, 0)! == 0
}

fn test_wide_division_edges() {
	q, r := divide_wide(1, 0, 3, 64, false)!
	assert q == 6148914691236517205
	assert r == 1
	q2, r2 := divide_wide(~u64(1), ~u64(0), ~u64(0), 64, false)!
	assert q2 == ~u64(0)
	assert r2 == ~u64(1)
	q3, r3 := divide_wide(~u64(0), u64(0) - 19, 5, 64, true)!
	assert i64(q3) == -3
	assert i64(r3) == -4
	q4, r4 := divide_wide(0, 19, u64(0) - 5, 64, true)!
	assert i64(q4) == -3
	assert r4 == 4
	if _, _ := divide_wide(1, 0, 1, 64, false) {
		assert false
	}
	if _, _ := divide_wide(0, u64(1) << 63, 1, 64, true) {
		assert false
	}
	if _, _ := divide_wide(~u64(0), u64(1) << 63, ~u64(0), 64, true) {
		assert false
	}
	q5, r5 := divide_wide(~u64(0), u64(1) << 63, 1, 64, true)!
	assert q5 == u64(1) << 63
	assert r5 == 0
}

fn test_wide_division_against_small_native_arithmetic() {
	for signed in [false, true] {
		for numerator := -32768; numerator < 32768; numerator += 137 {
			for denominator := -128; denominator < 128; denominator += 17 {
				if denominator == 0 { continue }
				hi := u64((numerator >> 8) & 255)
				lo := u64(numerator & 255)
				den := u64(denominator & 255)
				x := if signed { numerator } else { numerator & 65535 }
				y := if signed { denominator } else { denominator & 255 }
				expect_q := x / y
				expect_r := x % y
				fits := if signed { expect_q >= -128 && expect_q <= 127 } else { expect_q <= 255 }
				if q, r := divide_wide(hi, lo, den, 8, signed) {
					assert fits
					assert q == u64(expect_q & 255)
					assert r == u64(expect_r & 255)
				} else {
					assert !fits
				}
			}
		}
	}
}

fn arithmetic_fixture() Function {
	mut f := new_function('arithmetic', 0x1000, .sysv)
	b := f.add_block(0x1000)
	x := f.append(b, Inst{ op: .get_reg, reg: 7 })
	y := f.append(b, Inst{ op: .get_reg, reg: 6 })
	zero := f.append(b, Inst{ op: .constant, imm: 0 })
	one := f.append(b, Inst{ op: .constant, imm: 1 })
	added := f.append(b, Inst{ op: .add, a: x, b: y })
	_ = f.append(b, Inst{ op: .set_reg, reg: 0, a: added })
	read := f.append(b, Inst{ op: .get_reg, reg: 0 })
	identity := f.append(b, Inst{ op: .add, a: read, b: zero })
	multiply := f.append(b, Inst{ op: .mul, a: identity, b: one })
	_ = f.append(b, Inst{ op: .set_reg, reg: 0, a: multiply })
	result := f.append(b, Inst{ op: .get_reg, reg: 0 })
	f.set_term(b, Term{ kind: .ret, value: result })
	return f
}

fn test_optimizer_equivalence_and_parameter_borrows() {
	original := arithmetic_fixture()
	mut optimized := original.clone()
	optimize(mut optimized)!
	assert optimized.live_instructions() < original.live_instructions()
	assert optimized.params == [7, 6]
	mut state := u64(0xabcdef0123456789)
	mem := map[u64]u8{}
	for _ in 0 .. 200 {
		mut regs := []u64{len: register_count}
		state ^= state << 13
		state ^= state >> 7
		state ^= state << 17
		regs[7] = state
		state ^= state << 13
		state ^= state >> 7
		state ^= state << 17
		regs[6] = state
		before := evaluate(&original, &regs, &mem, 1000)!
		after := evaluate(&optimized, &regs, &mem, 1000)!
		assert after.return_value == before.return_value
		assert after.registers == before.registers
	}
	text := emit(&optimized)
	assert text.contains('uint64_t a1, uint64_t a2')
	assert text.contains('return')
	assert text.contains(' + ')
	assert text.contains('entry_rdi') && text.contains('entry_rsi')
	assert format_ir(&optimized).contains('function arithmetic')
	mut independent := arithmetic_fixture()
	optimize(mut independent)!
	assert emit(&independent) == text
}

fn test_emitter_prints_borrowed_expressions_as_text() {
	mut f := new_function('narrow', 0x6000, .sysv)
	b := f.add_block(0x6000)
	value := f.append(b, Inst{ op: .constant, imm: 0x12345678 })
	narrow := f.append(b, Inst{ op: .trunc, bits: 8, a: value })
	f.set_term(b, Term{ kind: .ret, value: narrow })
	assert emit(&f).contains('return (uint8_t)(0x12345678ULL);')
	expression_text := 'v3 + 1ULL'
	flag_text := 'v4'
	assert truncate_expr(&expression_text, 32) == '(uint32_t)(v3 + 1ULL)'
	assert truncate_expr(&flag_text, 1) == '(v4 & 0x1ULL)'
}

fn test_asserted_names_change_presentation_only() {
	mut f := arithmetic_fixture()
	optimize(mut f)!
	presentation := Presentation{
		function_name:   'add quantities'
		parameter_names: {
			7: 'left'
			6: 'right'
		}
	}
	text := emit_with(&f, &presentation)
	assert text.contains('uint64_t add_quantities(uint64_t left, uint64_t right)')
	assert text.contains('uint64_t rdi = left;')
	assert text.contains('uint64_t rsi = right;')
	assert text.contains('entry_rdi') && text.contains('entry_rsi') && text.contains(' + ')
	assert emit_with(&f, &presentation) == text
	assert f.name == 'arithmetic'
	assert presentation.parameter_names[7] == 'left'
	collisions := Presentation{
		parameter_names: {
			7: 'rax'
			6: 'rax'
		}
	}
	assert emit_with(&f, &collisions).contains('uint64_t arg_rax, uint64_t arg_rax_2')
}

fn test_address_comments_follow_emitted_statements_and_terminators() {
	mut f := arithmetic_fixture()
	for id in 0 .. f.insts.len { f.insts[id].address = 0x1000 + u64(id) }
	f.blocks[0].term.address = 0x1010
	optimize(mut f)!
	marked := emit_with(&f, &Presentation{ addresses: true })
	assert marked.contains('    // 0x1010\n    return ')
	assert marked.contains('entry_rdi') && marked.contains('entry_rsi')
	assert !emit(&f).contains('    // 0x1010\n')
	assert prelude().contains('fd_divide_wide')
	assert prelude().contains('__fptosi_round')
}

fn test_call_clobbers_are_materialized_only_when_observed() {
	mut f := new_function('call_result', 0x8100, .sysv)
	b := f.add_block(0x8100)
	site := f.add_call(CallSite{
		name:          'external'
		writes:        [0]
		clobbers:      caller_saved_registers(.sysv).filter(it != 0)
		effects_known: true
	})
	call := f.append(b, Inst{ op: .call, imm: u64(site) })
	f.set_term(b, Term{ kind: .ret, value: call })
	text := emit(&f)
	assert text.count('external(') == 1
	assert text.contains('uint64_t call_result_${call} = external();')
	assert text.contains('v${call} = call_result_${call};')
	assert text.contains('return v${call};')
	assert !text.contains('__clobbered_register')
	assert !text.contains('avx512_state')
	observed := f.append(b, Inst{ op: .get_reg, reg: 74 })
	f.set_term(b, Term{ kind: .ret, value: observed })
	observed_text := emit(&f)
	assert observed_text.contains('xmm1_lo64 = __clobbered_register("xmm1_lo64")')
	assert !observed_text.contains('avx512_state')
	f.set_term(b, Term{ kind: .indirect_jump, value: observed })
	assert emit(&f).contains('avx512_state = __clobbered_register512')
}

fn test_poison_only_rejects_observable_undefined_values() {
	mut f := new_function('defined_result', 0x2000, .sysv)
	b := f.add_block(0x2000)
	unknown := f.append(b, Inst{ op: .undef, bits: 1 })
	_ = f.append(b, Inst{ op: .set_reg, bits: 1, reg: 18, a: unknown })
	condition := f.append(b, Inst{ op: .constant, bits: 1, imm: 0 })
	known := f.append(b, Inst{ op: .constant, bits: 1, imm: 1 })
	selected := f.append(b, Inst{ op: .select, bits: 1, a: condition, b: unknown, c: known })
	f.set_term(b, Term{ kind: .ret, value: selected })
	regs := []u64{len: register_count}
	mem := map[u64]u8{}
	result := evaluate(&f, &regs, &mem, 100)!
	assert result.return_value == 1
	assert result.undefined_registers[18]
	f.set_term(b, Term{ kind: .ret, value: unknown })
	if _ := evaluate(&f, &regs, &mem, 100) {
		assert false
	}
}

fn test_loads_traps_unknown_effects_are_not_erased() {
	mut f := new_function('effects', 0x3000, .sysv)
	b := f.add_block(0x3000)
	addr := f.append(b, Inst{ op: .constant, imm: 0x5000 })
	load := f.append(b, Inst{ op: .load, bits: 32, a: addr })
	zero := f.append(b, Inst{ op: .constant, imm: 0 })
	one := f.append(b, Inst{ op: .constant, imm: 1 })
	divide := f.append(b, Inst{ op: .udiv, a: one, b: zero })
	site := f.add_effect(EffectSite{ name: 'unlifted vector', reads: [23], writes: [69], writes_memory: true })
	effect := f.append(b, Inst{ op: .unknown, bits: 0, imm: u64(site) })
	f.set_term(b, Term{ kind: .ret, value: one })
	optimize(mut f)!
	assert f.insts[load].op == .load
	assert f.insts[divide].op == .udiv
	assert f.insts[effect].op == .unknown
	text := emit(&f)
	assert text.contains('__unknown("unlifted vector", xmm0)')
	assert text.contains('avx512_state = __unknown_register')
	assert text.contains('Incomplete semantics')
}

fn test_memory_store_trace_and_width() {
	mut f := new_function('memory', 0x4000, .sysv)
	b := f.add_block(0x4000)
	addr := f.append(b, Inst{ op: .constant, imm: 0x8000 })
	value := f.append(b, Inst{ op: .constant, bits: 32, imm: 0x12345678 })
	_ = f.append(b, Inst{ op: .store, bits: 32, a: addr, b: value })
	read := f.append(b, Inst{ op: .load, bits: 32, a: addr })
	f.set_term(b, Term{ kind: .ret, value: read })
	regs := []u64{len: register_count}
	mem := map[u64]u8{}
	result := evaluate(&f, &regs, &mem, 100)!
	assert result.return_value == 0x12345678
	assert result.memory[0x8000] == 0x78
	assert result.memory[0x8003] == 0x12
	assert result.stores.len == 1
	assert result.stores[0].bits == 32
	assert mem.len == 0
}

fn test_cfg_dominance_verifier_and_loop_interpretation() {
	mut f := new_function('loop', 0x5000, .sysv)
	entry := f.add_block(0x5000)
	loop := f.add_block(0x5010)
	exit := f.add_block(0x5020)
	three := f.append(entry, Inst{ op: .constant, imm: 3 })
	_ = f.append(entry, Inst{ op: .set_reg, reg: 0, a: three })
	f.set_term(entry, Term{ kind: .jump, target: loop })
	n := f.append(loop, Inst{ op: .get_reg, reg: 0 })
	one := f.append(loop, Inst{ op: .constant, imm: 1 })
	next := f.append(loop, Inst{ op: .sub, a: n, b: one })
	_ = f.append(loop, Inst{ op: .set_reg, reg: 0, a: next })
	zero := f.append(loop, Inst{ op: .constant })
	condition := f.append(loop, Inst{ op: .ne, bits: 1, a: next, b: zero })
	f.set_term(loop, Term{ kind: .branch, cond: condition, target: loop, other: exit })
	result_id := f.append(exit, Inst{ op: .get_reg, reg: 0 })
	f.set_term(exit, Term{ kind: .ret, value: result_id })
	verify(&f)!
	cfg := control_flow(&f)
	assert cfg.dominates(entry, loop)
	assert cfg.dominates(loop, exit)
	assert !cfg.dominates(exit, loop)
	regs := []u64{len: register_count}
	mem := map[u64]u8{}
	before := evaluate(&f, &regs, &mem, 100)!
	optimize(mut f)!
	after := evaluate(&f, &regs, &mem, 100)!
	assert before.return_value == 0
	assert after.return_value == 0
	assert structure(&f)[1].kind == .self_loop
	ast := lower_ast(&f)!
	assert ast.regions.loops.len == 1
	assert emit(&f).contains('    do {') || emit(&f).contains('    for (;;) {')
	structured := evaluate_ast(&ast, &regs, &mem, 1000)!
	assert structured.return_value == after.return_value
	f.blocks[entry].term = Term{ kind: .ret, value: result_id }
	mut rejected := false
	verify(&f) or { rejected = true }
	assert rejected
}
