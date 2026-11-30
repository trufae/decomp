// Copyright (c) 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
// fd-opt/src/simplify/sink.rs and width.rs parameter-web narrowing.
module ir

fn condition_leaves(f &Function, value int, root int, block int, uses &[]int, mut leaves []int, mut budget RewriteBudget) bool {
	if budget.remaining <= 0 { return false }
	budget.remaining--
	i := f.insts[value]
	if i.op == .constant { return true }
	if i.op == .phi {
		leaves << value
		return i.bits == 1 && f.phis[int(i.imm)].block == block
	}
	if value != root && (value >= uses.len || uses[value] != 1) { return false }
	if !bit_logic(f, value) { return false }
	for j in 0 .. i.op.arity() {
		if !condition_leaves(f, i.operand(j), root, block, uses, mut leaves, mut budget) {
			return false
		}
	}
	return true
}

fn condition_for_edge(mut f Function, value int, predecessor int, address u64) int {
	i := f.insts[value]
	if i.op == .phi {
		for input in f.phis[int(i.imm)].inputs {
			if input.pred == predecessor { return input.value }
		}
		return value
	}
	mut inst := i
	for j in 0 .. i.op.arity() {
		operand := condition_for_edge(mut f, i.operand(j), predecessor, address)
		match j {
			0 { inst.a = operand }
			1 { inst.b = operand }
			else { inst.c = operand }
		}
	}
	inst.address = address
	return f.append(predecessor, inst)
}

fn sink_conditions(mut f Function) bool {
	cfg := control_flow(f)
	mut changed := false
	users := f.value_uses()
	uses := users.map(it.len)
	for block in cfg.order {
		if block in cfg.predecessors[block] || cfg.predecessors[block].len < 2 { continue }
		ids := f.blocks[block].instructions.clone()
		for id in ids {
			if !bit_logic(f, id) { continue }
			mut budget := RewriteBudget{ remaining: 12 }
			mut leaves := []int{}
			if !condition_leaves(f, id, id, block, &uses, mut leaves, mut budget) { continue }
			leaves.sort()
			mut distinct := 0
			mut start := 0
			mut valid := true
			for start < leaves.len {
				mut end := start + 1
				for end < leaves.len && leaves[end] == leaves[start] { end++ }
				if uses[leaves[start]] != end - start {
					valid = false
					break
				}
				distinct++
				start = end
			}
			if !valid || distinct < 2 { continue }
			phi := f.add_phi(block, 1)
			mut inputs := []PhiInput{}
			for pred in cfg.predecessors[block] {
				value := condition_for_edge(mut f, id, pred, f.insts[id].address)
				inputs << PhiInput{pred, value}
			}
			f.set_phi_inputs(phi, inputs)
			f.insts[id] = as_copy(f.insts[id], phi)
			changed = true
			// Recompute use counts before trying overlapping expressions.
			break
		}
	}
	return changed
}

fn narrow_phi_webs(mut f Function) bool {
	users := f.value_uses()
	mut changed := false
	for id in 0 .. users.len {
		if f.insts[id].op != .phi || f.insts[id].bits <= 1 { continue }
		old_width := f.insts[id].bits
		mut web := [id]
		mut truncs := []int{}
		mut next := 0
		mut width := 0
		mut valid := true
		for next < web.len && valid {
			member := web[next]
			next++
			if web.len > 64 || truncs.len > 128 {
				valid = false
				break
			}
			for user in users[member] {
				if user < 0 {
					valid = false
					break
				}
				i := f.insts[user]
				if i.op == .phi && i.bits == old_width {
					if user !in web { web << user }
				} else if i.op == .trunc && (width == 0 || width == i.bits) {
					width = i.bits
					if user !in truncs { truncs << user }
				} else {
					valid = false
					break
				}
			}
		}
		if !valid || width <= 0 || width >= old_width { continue }
		for member in web { f.insts[member].bits = width }
		for member in web {
			pi := int(f.insts[member].imm)
			for j in 0 .. f.phis[pi].inputs.len {
				input := f.phis[pi].inputs[j]
				if input.value in web { continue }
				low := f.append(input.pred, Inst{ op: .trunc, bits: width, a: input.value, address: f.insts[member].address })
				f.phis[pi].inputs[j] = PhiInput{input.pred, low}
			}
		}
		for user in truncs { f.insts[user] = as_copy(f.insts[user], f.insts[user].a) }
		changed = true
	}
	return changed
}
