module ir

fn test_statement_execution_matches_nested_loop_and_conditions() {
	mut f := new_function('countdown', 0x4000, .sysv)
	for i in 0 .. 5 { f.add_block(0x4000 + u64(i * 16)) }
	start := f.append(0, Inst{ op: .get_reg, reg: 7 })
	f.append(0, Inst{ op: .set_reg, reg: 0, a: start })
	f.set_term(0, Term{ kind: .jump, target: 1 })
	value := f.append(1, Inst{ op: .get_reg, reg: 0 })
	zero := f.append(1, Inst{ op: .constant })
	cond := f.append(1, Inst{ op: .ne, bits: 1, a: value, b: zero })
	f.set_term(1, Term{ kind: .branch, cond: cond, target: 2, other: 4 })
	current := f.append(2, Inst{ op: .get_reg, reg: 0 })
	one := f.append(2, Inst{ op: .constant, imm: 1 })
	minus := f.append(2, Inst{ op: .sub, a: current, b: one })
	f.append(2, Inst{ op: .set_reg, reg: 0, a: minus })
	f.set_term(2, Term{ kind: .jump, target: 3 })
	address := f.append(3, Inst{ op: .constant, imm: 0x10000 })
	f.append(3, Inst{ op: .store, a: address, b: minus })
	f.set_term(3, Term{ kind: .jump, target: 1 })
	result := f.append(4, Inst{ op: .get_reg, reg: 0 })
	f.set_term(4, Term{ kind: .ret, value: result })
	ast := lower_plain_ast(&f) or { panic(err) }
	assert ast.regions.metrics().loops == 1
	for input in 0 .. 16 {
		mut regs := []u64{len: register_count}
		regs[7] = u64(input)
		mem := map[u64]u8{}
		before := evaluate(&f, &regs, &mem, 10000) or { panic(err) }
		after := evaluate_ast(&ast, &regs, &mem, 10000) or { panic(err) }
		assert before.return_value == after.return_value
		assert before.registers == after.registers
		assert before.memory == after.memory
		assert before.stores == after.stores
	}
}

fn test_statement_short_circuit_does_not_speculate_a_load() {
	mut f := new_function('guarded_load', 0x1000, .sysv)
	for i in 0 .. 4 { f.add_block(0x1000 + u64(i * 16)) }
	pointer := f.append(0, Inst{ op: .get_reg, reg: 7 })
	zero := f.append(0, Inst{ op: .constant })
	guard := f.append(0, Inst{ op: .ne, bits: 1, a: pointer, b: zero })
	f.set_term(0, Term{ kind: .branch, cond: guard, target: 1, other: 3 })
	value := f.append(1, Inst{ op: .load, a: pointer })
	condition := f.append(1, Inst{ op: .ne, bits: 1, a: value, b: zero })
	f.set_term(1, Term{ kind: .branch, cond: condition, target: 2, other: 3 })
	one := f.append(2, Inst{ op: .constant, imm: 1 })
	f.set_term(2, Term{ kind: .ret, value: one })
	f.set_term(3, Term{ kind: .ret, value: zero })
	ast := lower_plain_ast(&f) or { panic(err) }
	assert ast.regions.metrics().condition_operands == 1
	assert emit_ast(&ast, &Presentation{}).contains(' && ')
	mut regs := []u64{len: register_count}
	mut mem := map[u64]u8{}
	zero_result := evaluate_ast(&ast, &regs, &mem, 100) or { panic(err) }
	assert zero_result.return_value == 0
	regs[7] = 0x10000
	for i in 0 .. 8 { mem[0x10000 + u64(i)] = if i == 0 { u8(1) } else { u8(0) } }
	one_result := evaluate_ast(&ast, &regs, &mem, 100) or { panic(err) }
	assert one_result.return_value == 1
}

fn test_statement_checker_rejects_dangling_jumps() {
	mut f := new_function('bad_jump', 0x1000, .sysv)
	for i in 0 .. 3 { f.add_block(0x1000 + u64(i * 16)) }
	condition := f.append(0, Inst{ op: .constant, bits: 1, imm: 1 })
	f.set_term(0, Term{ kind: .branch, cond: condition, target: 1, other: 2 })
	for i in 1 .. 3 {
		value := f.append(i, Inst{ op: .constant, imm: u64(i) })
		f.set_term(i, Term{ kind: .ret, value: value })
	}
	mut ast := lower_plain_ast(&f) or { panic(err) }
	for i in 0 .. ast.statements.len {
		if ast.statements[i].kind != .branch { continue }
		ast.statements[i].other = ast.statements.len + 1
		if _ := check_ast(&ast) {
			assert false, 'statement checker accepted a dangling jump'
		}
		break
	}
}
