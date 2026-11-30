// SPDX-License-Identifier: MIT
// SSA destruction for the structured renderer: simultaneous edge copies.
module ir

pub fn unthread(source &Function) !Function {
	verify(source)!
	mut f := source.clone()
	if f.form == .unthreaded { return f }
	mut by_block := [][]int{len: f.blocks.len}
	mut locals := []int{len: f.insts.len, init: -1}
	for id in 0 .. f.insts.len {
		inst := f.insts[id]
		if inst.op != .phi { continue }
		local := f.local_bits.len
		f.local_bits << inst.bits
		locals[id] = local
		by_block[f.phis[int(inst.imm)].block] << id
	}
	cfg := control_flow(&f)
	for target in 0 .. by_block.len {
		if by_block[target].len == 0 { continue }
		for pred in cfg.predecessors[target] {
			mut edge_block := pred
			if cfg.successors[pred].len > 1 {
				edge_block = f.add_block(synthetic_address(&f))
				f.blocks[edge_block].register_out = f.blocks[pred].register_out.clone()
				f.set_term(edge_block, Term{ kind: .jump, target: target, address: f.blocks[pred].term.address })
				if f.blocks[pred].term.target == target { f.blocks[pred].term.target = edge_block }
				if f.blocks[pred].term.other == target { f.blocks[pred].term.other = edge_block }
			}
			for phi in by_block[target] {
				mut value := -1
				for input in f.phis[int(f.insts[phi].imm)].inputs {
					if input.pred == pred {
						value = input.value
						break
					}
				}
				if value < 0 { return error('phi v${phi} is missing predecessor ${pred}') }
				f.append(edge_block, Inst{ op: .copy_out, bits: f.insts[phi].bits, a: value, imm: u64(locals[phi]), address: f.blocks[pred].term.address })
			}
		}
	}
	for id, local in locals {
		if local >= 0 {
			f.insts[id] = Inst{ ...f.insts[id], op: .copy_in, imm: u64(local), reg: -1 }
		}
	}
	f.phis.clear()
	f.form = .unthreaded
	coalesce_locals(mut f)
	verify(&f)!
	return f
}
