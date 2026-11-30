// vtest vflags: -ownership
module ir

import os

// Lowered fd-emit rotated-loop fixture, with independent return storage.
fn rotation_counter(swapped bool, inverted bool, mismatch bool, live_skip bool, impure_entry bool) Function {
	mut f := new_function('rotated_sum', 0x1000, .sysv)
	fill_rotation_counter(mut f, swapped, inverted, mismatch, live_skip, impure_entry)
	return f
}

fn fill_rotation_counter(mut f Function, swapped bool, inverted bool, mismatch bool, live_skip bool, impure_entry bool) {
	f.form = .unthreaded
	f.local_bits = [64, 64, 64]
	f.params = [7, 6]
	for i in 0 .. 7 { f.add_block(0x1000 + u64(i * 16)) }
	n := f.append(0, Inst{ op: .entry_reg, reg: 7 })
	address := f.append(0, Inst{ op: .entry_reg, reg: 6 })
	zero := f.append(0, Inst{ op: .constant })
	other := if mismatch { f.append(0, Inst{ op: .constant, imm: 9 }) } else { n }
	guard_op := if swapped {
		if inverted { Op.ule } else { Op.ugt }
	} else {
		if inverted { Op.uge } else { Op.ult }
	}
	guard := f.append(0, Inst{
		op:   guard_op
		bits: 1
		a:    if swapped { other } else { zero }
		b:    if swapped {
			zero
		} else {
			other
		}
	})
	if live_skip { f.append(0, Inst{ op: .copy_out, imm: 0, a: n }) }
	f.set_term(0, Term{
		kind:   .branch
		cond:   guard
		target: if inverted { 5 } else { 1 }
		other:  if inverted {
			1
		} else {
			5
		}
	})
	f.append(1, Inst{ op: .copy_out, imm: 0, a: zero })
	f.append(1, Inst{ op: .copy_out, imm: 1, a: zero })
	if impure_entry { f.append(1, Inst{ op: .store, a: address, b: zero }) }
	f.set_term(1, Term{ kind: .jump, target: 2 })
	i := f.append(2, Inst{ op: .copy_in, imm: 0 })
	sum := f.append(2, Inst{ op: .copy_in, imm: 1 })
	one := f.append(2, Inst{ op: .constant, imm: 1 })
	next := f.append(2, Inst{ op: .add, a: i, b: one })
	total := f.append(2, Inst{ op: .add, a: sum, b: next })
	f.append(2, Inst{ op: .store, a: address, b: total, address: 0x1024 })
	latch := f.append(2, Inst{ op: .ult, bits: 1, a: next, b: n })
	f.set_term(2, Term{ kind: .branch, cond: latch, target: 3, other: 4 })
	f.append(3, Inst{ op: .copy_out, imm: 0, a: next })
	f.append(3, Inst{ op: .copy_out, imm: 1, a: total })
	f.set_term(3, Term{ kind: .jump, target: 2 })
	f.append(4, Inst{ op: .copy_out, imm: 2, a: total })
	f.set_term(4, Term{ kind: .jump, target: 6 })
	f.append(5, Inst{ op: .copy_out, imm: 2, a: zero })
	f.set_term(5, Term{ kind: .jump, target: 6 })
	result := f.append(6, Inst{ op: .copy_in, imm: if live_skip { u64(0) } else { u64(2) } })
	f.set_term(6, Term{ kind: .ret, value: result })
}

fn test_guarded_rotation_matches_counter_traces_and_retains_ids() {
	for swapped in [false, true] {
		for inverted in [false, true] {
			f := rotation_counter(swapped, inverted, false, false, false)
			mut lowered := f.clone()
			stats := rotate_guarded_loops(mut lowered)
			assert stats.rotated == 1, '${swapped} ${inverted}: ${stats}'
			assert lowered.blocks.len == f.blocks.len + 2
			verify(&lowered) or { panic(err) }
			ast := lower_plain_ast(&lowered) or { panic(err) }
			for count in 0 .. 20 {
				mut regs := []u64{len: register_count}
				regs[7] = u64(count)
				regs[6] = 0x10000
				memory := map[u64]u8{}
				left := evaluate(&f, &regs, &memory, 10000) or { panic(err) }
				right := evaluate_ast(&ast, &regs, &memory, 10000) or { panic(err) }
				assert left.return_value == u64(count * (count + 1) / 2)
				assert left.return_value == right.return_value
				assert left.registers == right.registers
				assert left.stores == right.stores
				assert left.memory == right.memory
				immutable := ConstMemory(EmptyConstMemory{})
				lt := evaluate_trace(&f, &regs, &memory, 10000, EvalOptions{}, &immutable) or { panic(err) }
				rt := evaluate_ast_trace(&ast, &regs, &memory, 10000, EvalOptions{}, &immutable) or { panic(err) }
				assert lt.events == rt.events
			}
		}
	}
}

fn test_guarded_rotation_rejects_different_tests_and_observed_copies() {
	for kind in 0 .. 3 {
		f := rotation_counter(false, false, kind == 0, kind == 1, kind == 2)
		mut lowered := f.clone()
		stats := rotate_guarded_loops(mut lowered)
		assert stats.rotated == 0
		assert lowered == f
	}
}

fn test_rotated_counter_prints_executable_c_and_can_be_disabled() {
	f := rotation_counter(false, false, false, false, false)
	ast := lower_plain_ast(&f) or { panic(err) }
	assert ast.rotations.rotated == 1
	plain := lower_plain_ast_with(&f, &RegionOptions{ rotate_loops: false }) or { panic(err) }
	assert plain.rotations.rotated == 0 && plain.function == f
	text := emit_ast(&ast, &Presentation{})
	assert text.contains('while (') && !text.contains('for (;;)')
	dir := os.join_path(os.vtmp_dir(), 'rotate-counter-${os.getpid()}')
	os.mkdir_all(dir) or { panic(err) }
	defer { os.rmdir_all(dir) or {} }
	source := os.join_path(dir, 'test.c')
	binary := os.join_path(dir, 'test')
	code := prelude() + text + r'
uint64_t __entry_register(const char *name) { (void)name; return 0; }
void __store64(uint64_t address, uint64_t value) { memcpy((void *)(uintptr_t)address, &value, 8); }
int main(void) {
    for (uint64_t n = 0; n < 100; ++n) {
        uint64_t stored = 999;
        uint64_t result = rotated_sum(n, (uint64_t)(uintptr_t)&stored);
        if (result != n * (n + 1) / 2) return 1;
        if (stored != (n ? result : 999)) return 2;
    }
    return 0;
}
'
	os.write_file(source, code) or { panic(err) }
	cc := os.exec(['cc', '-std=c11', '-O2', '-Werror', source.clone(), '-lm', '-o', binary.clone()])
	assert cc.exit_code == 0, cc.output
	run := os.exec([binary])
	assert run.exit_code == 0, run.output
}

fn test_rotation_rejects_unknown_and_intrinsic_snapshot_observers() {
	for intrinsic in [false, true] {
		mut f := rotation_counter(false, false, false, false, false)
		guard := f.blocks[0].term.cond
		if intrinsic {
			site := f.add_intrinsic(IntrinsicSite{ name: 'observe_guard', args: [guard], result_bits: [64], pure: true })
			f.prepend(2, Inst{ op: .intrinsic, imm: u64(site) })
		} else {
			mut state := []int{len: register_count, init: -1}
			state[17] = guard
			site := f.add_effect(EffectSite{ name: 'observe_guard', reads: [17], state: state })
			f.prepend(2, Inst{ op: .unknown, bits: 0, imm: u64(site) })
		}
		verify(&f) or { panic(err) }
		before := f.clone()
		stats := rotate_guarded_loops(mut f)
		assert stats.rotated == 0 && f == before
	}
}

// The 64-way matrix in fd-emit/tests/shapes.rs: signed/unsigned/equality
// predicates, input/constant starts, live/dead results, loads and swapped tests.
fn test_rotated_source_variants_use_the_same_statement_trace() {
	immutable := ConstMemory(EmptyConstMemory{})
	mut accepted := 0
	for op in [Op.ult, .slt, .ne, .sle] {
		for input_start in [false, true] {
			for live_after in [false, true] {
				for memory_test in [false, true] {
					for swapped in [false, true] {
						mut f := rotation_counter(false, false, false, false, false)
						rotation_variant(mut f, op, input_start, live_after, memory_test, swapped)
						ast := lower_plain_ast(&f) or { panic(err) }
						assert ast.rotations.rotated == 1, '${op} ${input_start} ${live_after} ${memory_test} ${swapped}'
						accepted++
						mut regs := []u64{len: register_count}
						regs[7] = 4
						regs[6] = 0x10000
						regs[2] = 2
						mut memory := map[u64]u8{}
						for i in 0 .. 32 { memory[u64(i)] = 0 }
						left := evaluate_trace(&f, &regs, &memory, 10000, EvalOptions{}, &immutable) or { panic(err) }
						right := evaluate_ast_trace(&ast, &regs, &memory, 20000, EvalOptions{}, &immutable) or { panic(err) }
						assert left.failure == right.failure
						assert left.events == right.events
					}
				}
			}
		}
	}
	assert accepted == 64
}

fn rotation_variant(mut f Function, op Op, input_start bool, live_after bool, memory_test bool, swapped bool) {
	guard := f.blocks[0].term.cond
	latch := f.blocks[2].term.cond
	bound := f.insts[guard].b
	zero := f.insts[guard].a
	start := if input_start { f.insert_before(guard, Inst{ op: .entry_reg, reg: 2 }) } else { zero }
	next := f.insts[latch].a
	f.insts[f.blocks[1].instructions[0]].a = start
	guard_value := if memory_test {
		f.insert_before(guard, Inst{ op: .load, a: start })
	} else {
		start
	}
	latch_value := if memory_test {
		f.insert_before(latch, Inst{ op: .load, a: next })
	} else {
		next
	}
	f.insts[guard].op = if swapped { rotation_swapped(op) or { panic('comparison') } } else { op }
	f.insts[guard].a = if swapped { bound } else { guard_value }
	f.insts[guard].b = if swapped { guard_value } else { bound }
	f.insts[latch].op = op
	f.insts[latch].a = latch_value
	if !live_after {
		f.insts[f.blocks[6].term.value].op = .nop
		f.blocks[6].term.value = bound
	}
}
