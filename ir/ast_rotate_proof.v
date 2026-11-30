// Copyright (c) 2026 Dimitri Fourny and V decomp contributors. MIT license.
module ir

fn rotation_unwrap(f &Function, value int) int {
	mut at := value
	for _ in 0 .. 128 {
		inst := f.insts[at]
		if inst.op != .copy || f.insts[inst.a].bits != inst.bits { return at }
		at = inst.a
	}
	return at
}

fn rotation_same_value(f &Function, left int, right int, depth int, mut proof RotationProof) bool {
	proof.budget--
	if depth > 96 || proof.budget <= 0 { return false }
	a := rotation_unwrap(f, left)
	b := rotation_unwrap(f, right)
	if a == b { return true }
	x := f.insts[a]
	y := f.insts[b]
	if x.bits != y.bits || x.op != y.op || x.imm != y.imm || x.reg != y.reg { return false }
	if x.op == .entry_reg { return true }
	if !x.op.is_pure() || x.op.may_trap() || x.op in [.undef, .phi, .intrinsic_result] {
		return false
	}
	for i in 0 .. x.op.arity() {
		if !rotation_same_value(f, x.operand(i), y.operand(i), depth + 1, mut proof) {
			return false
		}
	}
	return true
}

fn rotation_mark(f &Function, value int, unwrapped int, test bool, proof &RotationProof, mut plan GuardRotation) {
	if !test { return }
	mut at := value
	for _ in 0 .. 128 {
		if at !in plan.remove && proof.owners[at] in [proof.guard, proof.latch] {
			plan.remove << at
		}
		if at == unwrapped { break }
		at = f.insts[at].a
	}
}

fn rotation_push(expr RotationExpr, mut plan GuardRotation) int {
	for i, old in plan.exprs {
		if old.kind == expr.kind && old.value == expr.value && old.guard_value == expr.guard_value && old.local == expr.local && old.inst == expr.inst && old.a == expr.a && old.b == expr.b && old.c == expr.c {
			return i
		}
	}
	id := plan.exprs.len
	plan.exprs << expr
	return id
}

fn rotation_match(f &Function, latch int, guard int, test bool, depth int, mut proof RotationProof, mut plan GuardRotation) ?int {
	proof.budget--
	if depth > 96 || proof.budget <= 0 { return none }
	l := rotation_unwrap(f, latch)
	g := rotation_unwrap(f, guard)
	x := f.insts[l]
	y := f.insts[g]
	if x.bits != y.bits { return none }
	for local, source in proof.back {
		if rotation_unwrap(f, source) != l || local !in proof.entry { continue }
		if rotation_same_value(f, proof.entry[local], g, 0, mut proof) {
			return rotation_push(RotationExpr{ kind: .local, local: local, inst: Inst{ op: .copy_in, bits: x.bits, imm: u64(local) } }, mut plan)
		}
	}
	if l == g && proof.stable[l] {
		return rotation_push(RotationExpr{ kind: .value, value: l, inst: x }, mut plan)
	}
	if x.op == .constant && y.op == .constant && (x.imm & width_mask(x.bits)) == (y.imm & width_mask(y.bits)) {
		return rotation_push(RotationExpr{ kind: .operation, inst: Inst{ op: .constant, bits: x.bits, imm: x.imm & width_mask(x.bits) } }, mut plan)
	}
	if x.op == .entry_reg && y.op == .entry_reg && x.reg == y.reg {
		return rotation_push(RotationExpr{ kind: .value, value: g, inst: y }, mut plan)
	}
	if x.op != y.op || x.imm != y.imm || x.reg != y.reg { return none }
	if x.op in [.load, .get_reg] {
		if !test { return none }
	} else if !x.op.is_pure() || x.op.may_trap() || x.op in [.undef, .phi, .intrinsic_result] {
		return none
	}
	if proof.owners[l] != proof.latch || proof.owners[g] != proof.guard { return none }
	mut args := [-1, -1, -1]!
	for i in 0 .. x.op.arity() {
		args[i] = rotation_match(f, x.operand(i), y.operand(i), test, depth + 1, mut proof, mut plan)?
	}
	rotation_mark(f, latch, l, test, &proof, mut plan)
	rotation_mark(f, guard, g, test, &proof, mut plan)
	return rotation_push(RotationExpr{ kind: .operation, value: l, guard_value: g, inst: x, a: args[0], b: args[1], c: args[2] }, mut plan)
}

fn rotation_complement(op Op) ?Op {
	return match op {
		.eq { Op.ne }
		.ne { Op.eq }
		.ult { Op.uge }
		.ule { Op.ugt }
		.ugt { Op.ule }
		.uge { Op.ult }
		.slt { Op.sge }
		.sle { Op.sgt }
		.sgt { Op.sle }
		.sge { Op.slt }
		else { none }
	}
}

fn rotation_swapped(op Op) ?Op {
	return match op {
		.eq { Op.eq }
		.ne { Op.ne }
		.ult { Op.ugt }
		.ule { Op.uge }
		.ugt { Op.ult }
		.uge { Op.ule }
		.slt { Op.sgt }
		.sle { Op.sge }
		.sgt { Op.slt }
		.sge { Op.sle }
		else { none }
	}
}

fn rotation_match_condition(f &Function, latch int, guard int, latch_not bool, guard_not bool, mut proof RotationProof, mut plan GuardRotation) ?int {
	l := rotation_unwrap(f, latch)
	g := rotation_unwrap(f, guard)
	x := f.insts[l]
	y := f.insts[g]
	if x.op == .bit_not && x.bits == 1 {
		rotation_mark(f, latch, l, true, &proof, mut plan)
		return rotation_match_condition(f, x.a, guard, !latch_not, guard_not, mut proof, mut plan)
	}
	if y.op == .bit_not && y.bits == 1 {
		rotation_mark(f, guard, g, true, &proof, mut plan)
		return rotation_match_condition(f, latch, y.a, latch_not, !guard_not, mut proof, mut plan)
	}
	if x.op in [.eq, .ne, .ult, .ule, .ugt, .uge, .slt, .sle, .sgt, .sge] && y.op in [
		.eq,
		.ne,
		.ult,
		.ule,
		.ugt,
		.uge,
		.slt,
		.sle,
		.sgt,
		.sge,
	] {
		xop := if latch_not { rotation_complement(x.op)? } else { x.op }
		yop := if guard_not { rotation_complement(y.op)? } else { y.op }
		for swapped in [false, true] {
			guard_op := if swapped { rotation_swapped(yop)? } else { yop }
			if xop != guard_op { continue }
			expr_len := plan.exprs.len
			remove_len := plan.remove.len
			a := rotation_match(f, x.a, if swapped { y.b } else { y.a }, true, 0, mut proof, mut plan) or {
				plan.exprs.trim(expr_len)
				plan.remove.trim(remove_len)
				continue
			}
			b := rotation_match(f, x.b, if swapped { y.a } else { y.b }, true, 0, mut proof, mut plan) or {
				plan.exprs.trim(expr_len)
				plan.remove.trim(remove_len)
				continue
			}
			rotation_mark(f, latch, l, true, &proof, mut plan)
			rotation_mark(f, guard, g, true, &proof, mut plan)
			return rotation_push(RotationExpr{ kind: .operation, inst: Inst{ ...x, op: xop }, value: l, guard_value: g, a: a, b: b }, mut plan)
		}
		return none
	}
	if latch_not != guard_not { return none }
	value := rotation_match(f, latch, guard, true, 0, mut proof, mut plan)?
	return if latch_not {
		rotation_push(RotationExpr{ kind: .operation, inst: Inst{ op: .bit_not, bits: 1 }, a: value }, mut plan)
	} else {
		value
	}
}

fn rotation_removal_safe(f &Function, plan &GuardRotation) bool {
	mut removed := []bool{len: f.insts.len}
	for id in plan.remove { removed[id] = true }
	for expr in plan.exprs { if expr.kind == .value && removed[expr.value] { return false } }
	for id, inst in f.insts {
		if removed[id] || inst.op == .nop { continue }
		for operand in f.value_operands(id) { if removed[operand] { return false } }
	}
	for block, body in f.blocks {
		term := body.term
		if term.cond >= 0 && block !in [plan.guard, plan.latch] && removed[term.cond] {
			return false
		}
		if term.value >= 0 && removed[term.value] { return false }
		if term.site >= 0 {
			site := &f.calls[term.site]
			for arg in site.args { if removed[arg] { return false } }
			if site.indirect >= 0 && removed[site.indirect] { return false }
			for value in site.state { if value >= 0 && removed[value] { return false } }
		}
		if term.kind !in [.jump, .branch] {
			for value in body.register_out { if value >= 0 && removed[value] { return false } }
		}
	}
	for block in [plan.guard, plan.latch] {
		mut moving := false
		mut original_loads := []int{}
		for id in f.blocks[block].instructions {
			inst := f.insts[id]
			if removed[id] {
				moving = true
				if inst.op == .load { original_loads << id }
				continue
			}
			if moving && inst.op != .nop && (!inst.op.is_pure() || inst.op.may_trap() || inst.op == .undef) {
				return false
			}
		}
		mut moved_loads := []int{}
		for expr in plan.exprs {
			if expr.kind != .operation || expr.inst.op != .load { continue }
			moved_loads << if block == plan.guard { expr.guard_value } else { expr.value }
		}
		// Reads retain their order and multiplicity, including which read traps.
		if original_loads != moved_loads { return false }
	}
	return true
}
