module ir

import os

fn test_printed_while_loop_and_typed_fields_execute_as_c() {
	mut loop := new_function('sum_down', 0x1000, .sysv)
	for i in 0 .. 4 { loop.add_block(0x1000 + u64(i * 16)) }
	zero := loop.append(0, Inst{ op: .constant, bits: 64 })
	loop.append(0, Inst{ op: .set_reg, reg: 0, bits: 64, a: zero })
	loop.set_term(0, Term{ kind: .jump, target: 1 })
	x := loop.append(1, Inst{ op: .get_reg, reg: 7, bits: 64 })
	condition := loop.append(1, Inst{ op: .ne, bits: 1, a: x, b: zero })
	loop.set_term(1, Term{ kind: .branch, cond: condition, target: 2, other: 3 })
	total := loop.append(2, Inst{ op: .get_reg, reg: 0, bits: 64 })
	sum := loop.append(2, Inst{ op: .add, bits: 64, a: total, b: x })
	loop.append(2, Inst{ op: .set_reg, reg: 0, bits: 64, a: sum })
	one := loop.append(2, Inst{ op: .constant, bits: 64, imm: 1 })
	next := loop.append(2, Inst{ op: .sub, bits: 64, a: x, b: one })
	loop.append(2, Inst{ op: .set_reg, reg: 7, bits: 64, a: next })
	loop.set_term(2, Term{ kind: .jump, target: 1 })
	result := loop.append(3, Inst{ op: .get_reg, reg: 0, bits: 64 })
	loop.set_term(3, Term{ kind: .ret, value: result })
	loop.params = [7]
	loop_text := emit(&loop)
	assert loop_text.contains('while (')
	mut field := new_function('field_roundtrip', 0x2000, .sysv)
	b := field.add_block(0x2000)
	p := field.append(b, Inst{ op: .entry_reg, reg: 7, bits: 64 })
	value := field.append(b, Inst{ op: .entry_reg, reg: 70, bits: 64 })
	offset := field.append(b, Inst{ op: .constant, bits: 64, imm: 8 })
	address := field.append(b, Inst{ op: .add, bits: 64, a: p, b: offset })
	field.append(b, Inst{ op: .store, bits: 64, a: address, b: value })
	loaded := field.append(b, Inst{ op: .load, bits: 64, a: address })
	field.set_term(b, Term{ kind: .ret, value: loaded })
	pointer := TypeHint{ kind: .pointer, bits: 64, name: 'Sample', structure: 0 }
	floating := TypeHint{ kind: .float_, bits: 64 }
	shown := Presentation{
		has_interface: true
		params:        [
			PresentedParameter{ reg: 7, name: 'sample', typ: pointer.clone() },
			PresentedParameter{ reg: 70, name: 'weight', typ: floating.clone() },
		]
		result:        floating.clone()
		value_types:   {
			p:      pointer.clone()
			loaded: floating.clone()
		}
		structures:    [PresentedStruct{ name: 'Sample', external: true, fields: [PresentedField{ offset: 8, bits: 64, name: 'nested.weight', path: true, typ: floating.clone() }] }]
	}
	field_text := emit_with(&field, &shown)
	assert field_text.contains('->nested.weight')
	assert field_text.contains('fd_bits64(') && field_text.contains('fd_float64(')
	// Signed presentation values still denote width-limited machine bitvectors.
	// A negative int32_t must zero-extend when a later IR instruction requests it.
	mut integer := new_function('signed_bits', 0x3000, .sysv)
	ib := integer.add_block(0x3000)
	input := integer.append(ib, Inst{ op: .entry_reg, reg: 7, bits: 64 })
	narrow := integer.append(ib, Inst{ op: .trunc, bits: 32, a: input })
	copy := integer.append(ib, Inst{ op: .zext, bits: 64, a: narrow })
	integer.set_term(ib, Term{ kind: .ret, value: copy })
	integer_presentation := Presentation{
		has_interface: true
		params:        [PresentedParameter{ reg: 7, name: 'number', typ: TypeHint{ bits: 64 } }]
		result:        TypeHint{ bits: 64 }
		value_types:   {
			narrow: TypeHint{ kind: .int_, bits: 32, signed: true }
		}
	}
	// Two uses keep the typed local materialized, exercising the conversion back.
	integer.append(ib, Inst{ op: .set_reg, bits: 32, reg: 0, a: narrow })
	integer_text := emit_with(&integer, &integer_presentation)
	mut tail := new_function('tail_pair', 0x4000, .sysv)
	tb := tail.add_block(0x4000)
	tail.calls << CallSite{ name: 'tail_target' }
	tail.set_term(tb, Term{ kind: .tail_call, site: 0, target_address: 0x5000 })
	tail_presentation := Presentation{
		has_interface: true
		result:        TypeHint{ bits: 64 }
		result_regs:   [
			0,
			70,
		]
		calls:         {
			-1: PresentedCall{ result: TypeHint{ bits: 64 } }
		}
	}
	tail_text := emit_with(&tail, &tail_presentation)
	dir := os.join_path(@VMODROOT, 'build', 'emit-c-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or {} }
	source := os.join_path(dir, 'check.c')
	binary := os.join_path(dir, 'check')
	code := prelude() + '\nstruct Sample { uint64_t tag; struct { double weight; } nested; };\nuint64_t tail_target(void) { return 123; }\n' + loop_text + field_text + integer_text + tail_text + r'
uint64_t __entry_register(const char *name) { (void)name; return 0; }
uint64_t __call_result(const char *name) { (void)name; return 456; }
int main(void) {
    for (uint64_t i = 0; i < 100; ++i) if (sum_down(i) != i * (i + 1) / 2) return 1;
    struct Sample sample = {0};
    const double values[] = {0.0, -0.0, 0.125, -17.5, 1.0e100};
    for (unsigned i = 0; i < sizeof(values) / sizeof(values[0]); ++i) {
        double result = field_roundtrip(&sample, values[i]);
        if (fd_bits64(result) != fd_bits64(values[i])) return 2;
        if (fd_bits64(sample.nested.weight) != fd_bits64(values[i])) return 3;
    }
    if (signed_bits(UINT64_C(0x12345678ffffffff)) != UINT64_C(0xffffffff)) return 4;
    if (signed_bits(UINT64_C(0x80000000)) != UINT64_C(0x80000000)) return 5;
    fd_result pair = tail_pair();
    if (pair.integer != 123 || pair.vector != 456) return 6;
    return 0;
}
'
	os.write_file(source, code)!
	cc := os.getenv_opt('CC') or { 'cc' }
	compiled := os.exec([cc, '-std=c11', '-O2', '-Werror', source.clone(), '-lm', '-o', binary.clone()])
	assert compiled.exit_code == 0, compiled.output
	run := os.exec([binary])
	assert run.exit_code == 0, run.output
}
