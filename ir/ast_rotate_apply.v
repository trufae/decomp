// Copyright (c) 2026 Dimitri Fourny and V decomp contributors. MIT license.
module ir

fn apply_rotation(mut f Function, plan &GuardRotation) {
	head := f.add_block(synthetic_address(&f))
	exit_block := f.add_block(synthetic_address(&f))
	mut values := []int{len: plan.exprs.len, init: -1}
	for i, expr in plan.exprs {
		if expr.kind == .value {
			values[i] = expr.value
			continue
		}
		mut inst := expr.inst
		inst.a = if expr.a >= 0 { values[expr.a] } else { -1 }
		inst.b = if expr.b >= 0 { values[expr.b] } else { -1 }
		inst.c = if expr.c >= 0 { values[expr.c] } else { -1 }
		values[i] = f.append(head, inst)
	}
	for assignment in plan.exits {
		f.append(exit_block, Inst{ op: .copy_out, bits: f.local_bits[assignment.local], imm: u64(assignment.local), a: values[assignment.expr] })
	}
	f.set_term(head, Term{ kind: .branch, cond: values[plan.condition], target: plan.header, other: exit_block, address: f.blocks[plan.guard].term.address })
	for id in plan.remove { f.insts[id].op = .nop }
	for block in [plan.guard, plan.latch] {
		for reg, value in f.blocks[block].register_out {
			if value in plan.remove { f.blocks[block].register_out[reg] = -1 }
		}
	}
	entry := if plan.entry.blocks.len > 0 { plan.entry.blocks[0] } else { head }
	back := if plan.back.blocks.len > 0 { plan.back.blocks[0] } else { head }
	f.set_term(plan.guard, Term{ kind: .jump, target: entry, address: f.blocks[plan.guard].term.address })
	f.set_term(plan.latch, Term{ kind: .jump, target: back, address: f.blocks[plan.latch].term.address })
	if plan.entry.blocks.len > 0 { f.blocks[plan.entry.blocks.last()].term.target = head }
	if plan.back.blocks.len > 0 { f.blocks[plan.back.blocks.last()].term.target = head }
	// Both former exit paths remain reachable and keep their IDs. Their copy
	// effects have been proved equal and are emitted once in the new exit block.
	for id in plan.skip.copies { f.insts[id].op = .nop }
	for id in plan.leave.copies { f.insts[id].op = .nop }
	mut chain := plan.leave.blocks.clone()
	chain << plan.skip.blocks
	f.set_term(exit_block, Term{
		kind:   .jump
		target: if chain.len > 0 {
			chain[0]
		} else {
			plan.follow
		}
	})
	for i, block in chain {
		f.blocks[block].term.target = if i + 1 < chain.len { chain[i + 1] } else { plan.follow }
	}
}
