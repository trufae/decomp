// vtest vflags: -ownership
module pipeline

import ir

fn test_conservative_poison_is_skipped_but_known_mismatches_fail() {
	mut f := ir.new_function('poison_zero', 0x1000, .sysv)
	b := f.add_block(0x1000)
	unknown := f.append(b, ir.Inst{ op: .undef, bits: 64 })
	zero := f.append(b, ir.Inst{ op: .constant, bits: 64, imm: 0 })
	product := f.append(b, ir.Inst{ op: .band, bits: 64, a: unknown, b: zero })
	f.append(b, ir.Inst{ op: .set_reg, reg: 2, bits: 64, a: product })
	result := f.append(b, ir.Inst{ op: .constant, bits: 64, imm: 7 })
	f.set_term(b, ir.Term{ kind: .ret, value: result })
	mut after := f.clone()
	ir.optimize(mut after)!
	check := check_equivalence(&f, &after, 3)!
	assert check.matched == 0
	assert check.skipped == 3
	assert check.trace_matched == 3 && check.ast_trace_matched == 3
	assert check.skip_reasons == ['undefined machine value']
	after.insts[result].imm = 9
	if _ := check_equivalence(&f, &after, 1) {
		assert false
	} else {
		assert err.msg().contains('different return values')
	}
}
