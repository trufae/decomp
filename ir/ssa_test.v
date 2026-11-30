// vtest vflags: -ownership
// Directed cases adapted from fd-opt/tests/ssa.rs, plus parallel-copy cycles.
module ir

fn ssa_constant(mut f Function, block int, value u64, bits int) int {
	return f.append(block, Inst{ op: .constant, bits: bits, imm: value })
}

fn compare_ssa_execution(before &Function, after &Function, registers &[]u64) {
	mem := map[u64]u8{}
	a := evaluate(before, registers, &mem, 100000) or { panic(err) }
	b := evaluate(after, registers, &mem, 100000) or { panic(err) }
	assert a.return_value == b.return_value
	assert a.registers == b.registers
	assert a.undefined_registers == b.undefined_registers
	assert a.stores == b.stores
	assert a.memory == b.memory
}

fn test_ssa_merges_paths_and_keeps_unchanged_registers_global() {
	mut f := new_function('diamond', 0, .sysv)
	for i in 0 .. 4 { f.add_block(u64(i)) }
	cond := f.append(0, Inst{ op: .get_reg, bits: 1, reg: 19 })
	f.set_term(0, Term{ kind: .branch, cond: cond, target: 1, other: 2 })
	for block in [1, 2] {
		v := ssa_constant(mut f, block, u64(block), 64)
		f.append(block, Inst{ op: .set_reg, bits: 64, reg: 0, a: v })
		f.set_term(block, Term{ kind: .jump, target: 3 })
	}
	a := f.append(3, Inst{ op: .get_reg, bits: 64, reg: 0 })
	b := f.append(3, Inst{ op: .get_reg, bits: 64, reg: 1 })
	sum := f.append(3, Inst{ op: .add, bits: 64, a: a, b: b })
	f.set_term(3, Term{ kind: .ret, value: sum })
	mut ssa := f.clone()
	build_ssa(mut ssa)!
	assert ssa.form == .ssa
	mut count := 0
	for inst in ssa.insts { if inst.op == .phi { count++ } }
	assert count == 1
	for condition in [u64(0), 1] {
		mut regs := []u64{len: register_count}
		regs[19] = condition
		regs[1] = 99
		compare_ssa_execution(&f, &ssa, &regs)
	}
	copy := ssa.clone()
	build_ssa(mut ssa)!
	assert ssa == copy
}

fn test_ssa_entry_loop_and_parallel_phi_swap_keep_old_iteration_values() {
	mut f := new_function('swap_loop', 0, .sysv)
	f.add_block(0)
	f.add_block(1)
	a := f.append(0, Inst{ op: .get_reg, bits: 64, reg: 0 })
	b := f.append(0, Inst{ op: .get_reg, bits: 64, reg: 1 })
	counter := f.append(0, Inst{ op: .get_reg, bits: 64, reg: 2 })
	one := ssa_constant(mut f, 0, 1, 64)
	zero := ssa_constant(mut f, 0, 0, 64)
	next := f.append(0, Inst{ op: .sub, bits: 64, a: counter, b: one })
	f.append(0, Inst{ op: .set_reg, bits: 64, reg: 0, a: b })
	f.append(0, Inst{ op: .set_reg, bits: 64, reg: 1, a: a })
	f.append(0, Inst{ op: .set_reg, bits: 64, reg: 2, a: next })
	cond := f.append(0, Inst{ op: .ne, bits: 1, a: next, b: zero })
	f.set_term(0, Term{ kind: .branch, cond: cond, target: 0, other: 1 })
	result := f.append(1, Inst{ op: .get_reg, bits: 64, reg: 0 })
	f.set_term(1, Term{ kind: .ret, value: result })
	mut ssa := f.clone()
	build_ssa(mut ssa)!
	assert ssa.entry != 0
	assert control_flow(&ssa).predecessors[ssa.entry].len == 0
	lowered := unthread(&ssa)!
	assert lowered.form == .unthreaded
	for inst in lowered.insts {
		assert inst.op != .phi
	}
	for iterations in 1 .. 12 {
		mut regs := []u64{len: register_count}
		regs[0] = 123
		regs[1] = 456
		regs[2] = u64(iterations)
		compare_ssa_execution(&f, &ssa, &regs)
		compare_ssa_execution(&f, &lowered, &regs)
	}
}

fn test_ssa_deep_predecessor_walk_and_unreachable_block() {
	mut f := new_function('deep_chain', 0, .sysv)
	count := 1200
	for i in 0 .. count + 1 { f.add_block(u64(i)) }
	v := ssa_constant(mut f, 0, 17, 64)
	f.append(0, Inst{ op: .set_reg, bits: 64, reg: 0, a: v })
	for i in 0 .. count - 1 { f.set_term(i, Term{ kind: .jump, target: i + 1 }) }
	read := f.append(count - 1, Inst{ op: .get_reg, bits: 64, reg: 0 })
	f.set_term(count - 1, Term{ kind: .ret, value: read })
	dead := f.append(count, Inst{ op: .get_reg, bits: 64, reg: 7 })
	f.set_term(count, Term{ kind: .ret, value: dead })
	build_ssa(mut f)!
	assert f.insts[dead].op == .nop
	assert f.blocks[count].term.kind == .unreachable
	regs := []u64{len: register_count}
	mem := map[u64]u8{}
	assert evaluate(&f, &regs, &mem, 100000)!.return_value == 17
	assert 7 !in f.params
}

fn test_phi_scc_collapses_mutually_redundant_irreducible_parameters() {
	mut f := new_function('irreducible_parameters', 0, .sysv)
	for i in 0 .. 4 { f.add_block(u64(i)) }
	value := f.append(0, Inst{ op: .entry_reg, bits: 64, reg: 7 })
	cond := f.append(0, Inst{ op: .entry_reg, bits: 1, reg: 19 })
	a := f.add_phi(1, 64)
	b := f.add_phi(2, 64)
	c := f.add_phi(3, 64)
	f.set_phi_inputs(a, [PhiInput{0, value}, PhiInput{2, b}])
	f.set_phi_inputs(b, [PhiInput{0, value}, PhiInput{1, a}])
	f.set_phi_inputs(c, [PhiInput{1, a}, PhiInput{2, b}])
	f.set_term(0, Term{ kind: .branch, cond: cond, target: 1, other: 2 })
	f.set_term(1, Term{ kind: .branch, cond: cond, target: 2, other: 3 })
	f.set_term(2, Term{ kind: .branch, cond: cond, target: 1, other: 3 })
	f.set_term(3, Term{ kind: .ret, value: c })
	f.form = .ssa
	verify(&f)!
	assert simplify_phis(mut f)
	resolve_all_copies(mut f)
	remove_dead_values(mut f)
	verify(&f)!
	assert f.blocks[3].term.value == value
	for inst in f.insts {
		assert inst.op != .phi
	}
}

fn test_ssa_fixed_entry_values_and_effect_snapshots() {
	mut f := new_function('snapshot', 0, .sysv)
	f.add_block(0)
	sp := f.append(0, Inst{ op: .get_reg, bits: 64, reg: 4 })
	amount := ssa_constant(mut f, 0, 32, 64)
	frame := f.append(0, Inst{ op: .sub, bits: 64, a: sp, b: amount })
	f.append(0, Inst{ op: .set_reg, bits: 64, reg: 4, a: frame })
	f.append(0, Inst{ op: .set_reg, bits: 64, reg: 7, a: frame })
	site := f.add_effect(EffectSite{ name: 'io', reads: [7], writes: [0], reads_memory: true })
	f.append(0, Inst{ op: .unknown, bits: 0, imm: u64(site) })
	flag := f.append(0, Inst{ op: .get_reg, bits: 1, reg: 22 })
	f.set_term(0, Term{ kind: .ret, value: flag })
	fixed := {
		22: u64(0)
	}
	build_ssa_with(mut f, &fixed)!
	assert f.effects[site].state[7] >= 0
	assert f.insts[f.effects[site].state[7]].op == .sub
	assert f.insts[f.blocks[0].term.value].op == .constant
	assert f.insts[f.blocks[0].term.value].imm == 0
	assert f.blocks[0].register_out[4] >= 0
}
