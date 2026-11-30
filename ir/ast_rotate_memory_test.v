// vtest vflags: -ownership
module ir

import os

fn rotation_memory(intervening_store bool, observed_load bool) Function {
	mut f := new_function('rotated_length', 0x3000, .sysv)
	fill_rotation_memory(mut f, intervening_store, observed_load)
	return f
}

fn fill_rotation_memory(mut f Function, intervening_store bool, observed_load bool) {
	f.form = .unthreaded
	f.params = [7]
	f.local_bits = [64, 64]
	for i in 0 .. 7 { f.add_block(0x3000 + u64(i * 16)) }
	p := f.append(0, Inst{ op: .entry_reg, reg: 7 })
	zero := f.append(0, Inst{ op: .constant, bits: 8 })
	byte := f.append(0, Inst{ op: .load, bits: 8, a: p, address: 0x3002 })
	guard := f.append(0, Inst{ op: .ne, bits: 1, a: byte, b: zero })
	f.set_term(0, Term{ kind: .branch, cond: guard, target: 1, other: 5 })
	f.append(1, Inst{ op: .copy_out, imm: 0, a: p })
	f.set_term(1, Term{ kind: .jump, target: 2 })
	current := f.append(2, Inst{ op: .copy_in, imm: 0 })
	one := f.append(2, Inst{ op: .constant, imm: 1 })
	next := f.append(2, Inst{ op: .add, a: current, b: one })
	loaded := f.append(2, Inst{ op: .load, bits: 8, a: next, address: 0x3023 })
	latch := f.append(2, Inst{ op: .ne, bits: 1, a: loaded, b: zero })
	if intervening_store { f.append(2, Inst{ op: .store, bits: 8, a: p, b: zero }) }
	if observed_load { f.append(2, Inst{ op: .set_reg, bits: 8, reg: 0, a: loaded }) }
	f.set_term(2, Term{ kind: .branch, cond: latch, target: 3, other: 4 })
	f.append(3, Inst{ op: .copy_out, imm: 0, a: next })
	f.set_term(3, Term{ kind: .jump, target: 2 })
	f.append(4, Inst{ op: .copy_out, imm: 1, a: next })
	f.set_term(4, Term{ kind: .jump, target: 6 })
	f.append(5, Inst{ op: .copy_out, imm: 1, a: p })
	f.set_term(5, Term{ kind: .jump, target: 6 })
	end := f.append(6, Inst{ op: .copy_in, imm: 1 })
	result := f.append(6, Inst{ op: .sub, a: end, b: p })
	f.set_term(6, Term{ kind: .ret, value: result })
}

fn test_memory_test_rotation_preserves_reads_and_traps() {
	f := rotation_memory(false, false)
	ast := lower_plain_ast(&f) or { panic(err) }
	assert ast.rotations.rotated == 1
	assert ast.regions.loops.any(it.form == .while_loop)
	text := emit_ast(&ast, &Presentation{})
	assert text.contains('while (') && !text.contains('for (;;)')
	immutable := ConstMemory(EmptyConstMemory{})
	for count in 0 .. 33 {
		mut regs := []u64{len: register_count}
		regs[7] = 0x10000
		mut memory := map[u64]u8{}
		for i in 0 .. count + 1 {
			memory[0x10000 + u64(i)] = if i == count { u8(0) } else { u8(i + 1) }
		}
		before := evaluate(&f, &regs, &memory, 10000) or { panic(err) }
		after := evaluate_ast(&ast, &regs, &memory, 10000) or { panic(err) }
		assert after.return_value == u64(count) && before.return_value == after.return_value
		assert before.registers == after.registers && before.memory == after.memory
		left := evaluate_trace(&f, &regs, &memory, 10000, EvalOptions{}, &immutable) or { panic(err) }
		right := evaluate_ast_trace(&ast, &regs, &memory, 10000, EvalOptions{}, &immutable) or { panic(err) }
		assert left.events == right.events
		// Without a terminator byte, the same next address must trap.
		memory.delete(0x10000 + u64(count))
		bad_left := evaluate_trace(&f, &regs, &memory, 10000, EvalOptions{}, &immutable) or { panic(err) }
		bad_right := evaluate_ast_trace(&ast, &regs, &memory, 10000, EvalOptions{}, &immutable) or { panic(err) }
		assert bad_left.failure == bad_right.failure
		assert bad_left.events == bad_right.events
	}
	rotation_memory_c(&text)
}

fn rotation_memory_c(text &string) {
	dir := os.join_path(os.vtmp_dir(), 'rotate-memory-${os.getpid()}')
	os.mkdir_all(dir) or { panic(err) }
	defer { os.rmdir_all(dir) or {} }
	source := os.join_path(dir, 'test.c')
	binary := os.join_path(dir, 'test')
	code := prelude() + *text + r'
uint64_t __entry_register(const char *name) { (void)name; return 0; }
uint64_t __load8(uint64_t address) { return *(const uint8_t *)(uintptr_t)address; }
int main(void) {
    unsigned char bytes[65];
    for (unsigned n = 0; n < 64; ++n) {
        for (unsigned i = 0; i < n; ++i) bytes[i] = (unsigned char)(i + 1);
        bytes[n] = 0;
        if (rotated_length((uint64_t)(uintptr_t)bytes) != n) return 1;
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

fn test_rotation_refuses_observed_loads_and_intervening_memory_effects() {
	for kind in 0 .. 2 {
		f := rotation_memory(kind == 0, kind == 1)
		mut lowered := f.clone()
		stats := rotate_guarded_loops(mut lowered)
		assert stats.rotated == 0
		assert lowered == f
	}
}

fn test_rotation_keeps_tail_indirect_target_observations() {
	mut f := rotation_memory(false, false)
	guard := f.blocks[0].term.cond
	load := f.insts[guard].a
	f.insts[load].bits = 64
	f.insts[f.insts[guard].b].bits = 64
	f.insts[f.insts[f.blocks[2].term.cond].a].bits = 64
	site := f.add_call(CallSite{ indirect: load })
	f.set_term(6, Term{ kind: .tail_call, site: site })
	verify(&f) or { panic(err) }
	before := f.clone()
	stats := rotate_guarded_loops(mut f)
	assert stats.rotated == 0 && f == before
}
