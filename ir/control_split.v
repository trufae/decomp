// Copyright (c) 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
// fd-opt/src/split.rs: bounded join splitting with independent site storage.
module ir

pub struct ValueCopy {
pub:
	original int
	copied   int
}

fn splittable_join(f &Function, cfg &Cfg, block int, escapes &[]bool) bool {
	if block == f.entry || cfg.predecessors[block].len < 2 || cfg.predecessors[block].len > 8 {
		return false
	}
	for pred in cfg.predecessors[block] {
		if cfg.rank[pred] < 0 || cfg.rank[pred] >= cfg.rank[block] { return false }
	}
	term := f.blocks[block].term
	if term.kind != .jump || term.target == block || cfg.predecessors[term.target].len < 2 {
		return false
	}
	mut body := 0
	mut effects := 0
	for id in f.blocks[block].instructions {
		i := f.insts[id]
		if i.op == .nop { continue }
		if escapes[id] { return false }
		if i.op == .phi { continue }
		body++
		if i.op in [.undef, .entry_reg, .copy_in, .copy_out] || body > 16 { return false }
		if i.op != .load && (!i.op.is_pure() || i.op.may_trap()) { effects++ }
		if effects > 1 { return false }
	}
	return true
}

fn clone_join_for_predecessor(mut f Function, block int, predecessor int, mut log ControlUndo, mut copies []ValueCopy) int {
	new_block := f.add_block(synthetic_address(f))
	mut mapped := map[int]int{}
	ids := f.blocks[block].instructions.clone()
	for id in ids {
		i := f.insts[id]
		if i.op == .nop { continue }
		if i.op == .phi {
			value := phi_from(f, id, predecessor) or { continue }
			new_id := f.add_phi(new_block, i.bits)
			f.set_phi_inputs(new_id, [PhiInput{predecessor, value}])
			mapped[id] = new_id
			copies << ValueCopy{id, new_id}
			remove_phi_from(mut f, id, predecessor, mut log)
			continue
		}
		mut duplicate := i
		for j in 0 .. i.op.arity() {
			value := i.operand(j)
			new_value := mapped[value] or { value }
			match j {
				0 { duplicate.a = new_value }
				1 { duplicate.b = new_value }
				else { duplicate.c = new_value }
			}
		}
		if i.op == .call {
			mut site := f.calls[int(i.imm)].clone()
			for j, value in site.args { site.args[j] = mapped[value] or { value } }
			if site.indirect >= 0 {
				old := site.indirect
				site.indirect = mapped[old] or { old }
			}
			for j, value in site.state { site.state[j] = mapped[value] or { value } }
			duplicate.imm = u64(f.add_call(site))
		} else if i.op == .unknown {
			mut site := f.effects[int(i.imm)].clone()
			for j, value in site.state { site.state[j] = mapped[value] or { value } }
			duplicate.imm = u64(f.add_effect(site))
		} else if i.op == .intrinsic {
			mut site := f.intrinsics[int(i.imm)].clone()
			for j, value in site.args { site.args[j] = mapped[value] or { value } }
			duplicate.imm = u64(f.add_intrinsic(site))
		} else if i.op == .get_reg && i.imm > 0 {
			old := int(i.imm) - 1
			duplicate.imm = u64((mapped[old] or { old }) + 1)
		}
		new_id := f.append(new_block, duplicate)
		mapped[id] = new_id
		copies << ValueCopy{id, new_id}
	}
	f.blocks[new_block].term = f.blocks[block].term
	f.blocks[new_block].register_out = f.blocks[block].register_out.clone()
	for reg, value in f.blocks[new_block].register_out {
		f.blocks[new_block].register_out[reg] = mapped[value] or { value }
	}
	target := f.blocks[block].term.target
	for phi in block_phis(f, target) {
		value := phi_from(f, phi, block) or { continue }
		set_phi_from(mut f, phi, new_block, mapped[value] or { value }, mut log)
	}
	for edge in block_edges(f, predecessor) {
		if edge_target(f, edge) == block { replace_edge(mut f, edge, new_block, mut log) }
	}
	return new_block
}

fn split_join(mut f Function, block int, budget int, mut log ControlUndo, mut copies []ValueCopy) (int, int) {
	cfg := control_flow(f)
	owners := instruction_owners(f)
	escapes := escaped_values(f, &owners)
	if !splittable_join(f, &cfg, block, &escapes) { return 0, budget }
	mut size := 1
	for id in f.blocks[block].instructions { if f.insts[id].op != .nop { size++ } }
	count := cfg.predecessors[block].len - 1
	if size * count > budget { return 0, budget }
	for index in 1 .. cfg.predecessors[block].len {
		clone_join_for_predecessor(mut f, block, cfg.predecessors[block][index], mut log, mut copies)
	}
	return count, budget - size * count
}
