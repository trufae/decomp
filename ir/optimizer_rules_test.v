// vtest vflags: -ownership
// Direct scalar regression cases from fd-opt/tests/rules.rs, kept as source text.
module ir

import os
import strconv

fn rule_register(name string) int {
	return match name {
		'sp' { 4 }
		'zf' { 19 }
		'cf' { 16 }
		'sf' { 20 }
		'of' { 21 }
		'pf' { 17 }
		'df' { 22 }
		else { name.trim_left('r').int() }
	}
}

fn rule_op(name &string) Op {
	return match *name {
		'const' { .constant }
		'entryreg' { .entry_reg }
		'undef.value', 'undef.clobber' { .undef }
		'and' { .band }
		'or' { .bor }
		'xor' { .bxor }
		'not' { .bit_not }
		'mulhiu' { .mul_hi_u }
		'mulhis' { .mul_hi_s }
		'addcarry' { .add_carry }
		'addoverflow' { .add_overflow }
		'subborrow' { .sub_borrow }
		'suboverflow' { .sub_overflow }
		'fcmp.oeq' { .feq }
		'fcmp.olt' { .flt }
		'add' { .add }
		'sub' { .sub }
		'mul' { .mul }
		'neg' { .neg }
		'udiv' { .udiv }
		'sdiv' { .sdiv }
		'urem' { .urem }
		'srem' { .srem }
		'shl' { .shl }
		'lshr' { .lshr }
		'ashr' { .ashr }
		'rol' { .rol }
		'ror' { .ror }
		'bswap' { .bswap }
		'trunc' { .trunc }
		'zext' { .zext }
		'sext' { .sext }
		'extract' { .extract }
		'insert' { .insert }
		'concat' { .concat }
		'select' { .select }
		'eq' { .eq }
		'ne' { .ne }
		'ult' { .ult }
		'ule' { .ule }
		'ugt' { .ugt }
		'uge' { .uge }
		'slt' { .slt }
		'sle' { .sle }
		'sgt' { .sgt }
		'sge' { .sge }
		'load' { .load }
		'fadd' { .fadd }
		'fsub' { .fsub }
		'fmul' { .fmul }
		'fdiv' { .fdiv }
		else { panic('unsupported upstream rule operation ${name}') }
	}
}

fn parse_rule(body string) Function {
	mut f := new_function('upstream_rule', 0, .sysv)
	f.form = .ssa
	f.add_block(0)
	mut ids := map[string]int{}
	for source in body.split(';') {
		line := source.trim_space()
		if line.len == 0 { continue }
		if line.starts_with('return ') {
			snapshot := line.all_after('[').all_before(']').trim_space()
			mut value := -1
			if snapshot.len > 0 {
				for pair in snapshot.split(',') {
					parts := pair.trim_space().split('=')
					v := ids[parts[1]] or { panic('missing ${parts[1]}') }
					f.append(0, Inst{ op: .set_reg, bits: f.insts[v].bits, reg: rule_register(parts[0]), a: v })
					if value < 0 { value = v }
				}
			}
			f.set_term(0, Term{ kind: .ret, value: value })
			continue
		}
		if line.starts_with('store ') {
			args := line.all_after('store ').split(',').map(it.trim_space())
			a := ids[args[0]] or { panic('missing store address') }
			b := ids[args[1]] or { panic('missing store value') }
			f.append(0, Inst{ op: .store, bits: f.insts[b].bits, a: a, b: b })
			continue
		}
		declaration := line.all_before(' = ').split(':')
		name := declaration[0]
		bits := declaration[1].int()
		rhs := line.all_after(' = ')
		op_name := rhs.all_before(' ')
		op := rule_op(&op_name)
		tail := if rhs.contains(' ') { rhs.all_after(' ') } else { '' }
		mut i := Inst{ op: op, bits: bits }
		if op == .constant {
			i.imm = strconv.parse_uint(tail, 0, 64) or { panic(err) }
		} else if op == .entry_reg {
			i.reg = rule_register(tail)
		} else if op == .undef {
			if op_name == 'undef.clobber' {
				i.undef_kind = .clobber
				i.reg = rule_register(tail)
			}
		} else {
			args := tail.split(',').map(it.trim_space())
			for j in 0 .. op.arity() {
				v := ids[args[j]] or { panic('missing ${args[j]} in ${line}') }
				match j {
					0 { i.a = v }
					1 { i.b = v }
					else { i.c = v }
				}
			}
			if op in [.extract, .insert] { i.imm = args.last().u64() }
		}
		ids[name] = f.append(0, i)
	}
	verify(&f) or { panic('${err}: ${body}') }
	return f
}

fn rule_expression(f &Function, id int) string {
	if id < 0 { return 'none' }
	i := f.insts[id]
	mut args := []string{}
	for j in 0 .. i.op.arity() { args << rule_expression(f, i.operand(j)) }
	if commutative(i.op) { args.sort() }
	return '${i.op}:${i.bits}:${i.imm}:${i.reg}:${i.undef_kind}(${args.join(',')})'
}

fn rule_outputs(f &Function) []string {
	mut out := []string{}
	for block in f.blocks {
		for id in block.instructions {
			i := f.insts[id]
			if i.op in [.set_reg, .store] { out << rule_expression(f, id) }
		}
		if block.term.kind == .ret { out << rule_expression(f, block.term.value) }
	}
	return out
}

fn test_upstream_scalar_rules_and_side_conditions() {
	path := os.join_path(@VMODROOT, 'ir', 'fixtures', 'optimizer_rules.tsv')
	text := os.read_file(path)!
	mut cases := 0
	for line in text.split_into_lines() {
		if line.len == 0 || line.starts_with('#') { continue }
		parts := line.split('\t')
		before := parse_rule(parts[1])
		expected := parse_rule(parts[2])
		mut after := before.clone()
		optimize(mut after) or { panic('upstream line ${parts[0]}: ${err}') }
		got := rule_outputs(&after)
		want := rule_outputs(&expected)
		assert got == want, 'upstream line ${parts[0]}\n${parts[1]}\nexpected ${parts[2]}\ngot ${format_ir(&after)}\n${got}\n${want}'
		for run in 0 .. 48 {
			mut regs := []u64{len: register_count}
			for reg in 0 .. register_count {
				edges := [u64(0), 1, ~u64(0), u64(1) << 63, (u64(1) << 63) - 1, 0x80000000, 0xffffffff,
					0xff]
				regs[reg] = if run < 16 {
					edges[(run + reg * (run / 8)) % edges.len]
				} else {
					oracle_mix(u64(run * 139 + reg) + 1234567)
				}
			}
			memory := map[u64]u8{}
			options := EvalOptions{ seed: u64(run + 1), unknown_memory: true, sample_undef: true }
			mut error_a := ''
			mut error_b := ''
			a := evaluate_with(&before, &regs, &memory, 10000, options) or {
				error_a = err.msg()
				EvalResult{}
			}
			b := evaluate_with(&after, &regs, &memory, 10000, options) or {
				error_b = err.msg()
				EvalResult{}
			}
			assert error_a == error_b, 'upstream line ${parts[0]} run ${run}: ${error_a} != ${error_b}'
			if error_a.len == 0 {
				assert a.return_value == b.return_value, 'upstream line ${parts[0]} run ${run}'
				assert a.registers == b.registers, 'upstream line ${parts[0]} run ${run}'
				assert a.stores == b.stores, 'upstream line ${parts[0]} run ${run}'
				assert a.memory == b.memory, 'upstream line ${parts[0]} run ${run}'
			}
		}
		snapshot := after.clone()
		optimize(mut after)!
		assert snapshot == after, 'upstream line ${parts[0]}: second pass changed the function\nBEFORE ${format_ir(&snapshot)}\nAFTER ${format_ir(&after)}\n${snapshot.insts}\n${after.insts}'
		cases++
	}
	assert cases == 228
}

fn test_known_bit_adder_exhaustive_four_bit_patterns() {
	mut patterns := []KnownBits{}
	for number in 0 .. 81 {
		mut code := number
		mut zero := ~u64(15)
		mut one := u64(0)
		for bit in 0 .. 4 {
			if code % 3 == 0 {
				zero |= u64(1) << bit
			} else if code % 3 == 1 {
				one |= u64(1) << bit
			}
			code /= 3
		}
		patterns << KnownBits{zero, one}
	}
	for a in patterns {
		for b in patterns {
			for carry in [false, true] {
				sum := known_add(a, b, carry)
				assert sum.zero & sum.one == 0
				for x in u64(0) .. 16 {
					for y in u64(0) .. 16 {
						if x & a.zero != 0 || x & a.one != a.one || y & b.zero != 0 || y & b.one != b.one {
							continue
						}
						value := x + y + u64(carry)
						assert value & sum.zero == 0 && value & sum.one == sum.one
					}
				}
			}
		}
	}
}
