// Copyright (c) 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
// fd-opt/src/simplify/cse.rs: one dominator-preorder hash-table walk.
module ir

fn cse_key(f &Function, id int) ?Inst {
	mut i := f.insts[id]
	if !f.instruction_is_pure(id) || i.op in [.phi, .copy] || (i.op == .undef && i.undef_kind != .clobber) {
		return none
	}
	if i.a >= 0 { i.a = f.resolve_value(i.a) }
	if i.b >= 0 { i.b = f.resolve_value(i.b) }
	if i.c >= 0 { i.c = f.resolve_value(i.c) }
	if commutative(i.op) && i.a > i.b {
		tmp := i.a
		i.a = i.b
		i.b = tmp
	}
	i.address = 0
	i.note = -1
	if i.op == .intrinsic { i.imm = 0 }
	return i
}

fn mix_cse(hash u64, value u64) u64 {
	return (((hash << 5) | (hash >> 59)) ^ value) * u64(0x517cc1b727220a95)
}

fn cse_hash(i Inst) u64 {
	mut hash := mix_cse(u64(i.op), u64(i.bits))
	for word in [i.imm, u64(i.a + 1), u64(i.b + 1), u64(i.c + 1), u64(i.reg + 1), u64(i.undef_kind)] {
		hash = mix_cse(hash, word)
	}
	return hash
}

fn common_subexpressions(mut f Function) int {
	cfg := control_flow(f)
	mut children := [][]int{len: f.blocks.len}
	mut owners := []int{len: f.insts.len, init: -1}
	for bid in cfg.order {
		if bid != f.entry { children[cfg.idom[bid]] << bid }
		for id in f.blocks[bid].instructions { owners[id] = bid }
	}
	mut capacity := 64
	for capacity < f.insts.len * 2 { capacity *= 2 }
	mut table := []int{len: capacity, init: -1}
	mut stack := [f.entry]
	mut removed := 0
	for stack.len > 0 {
		block := stack.pop()
		for j := children[block].len - 1; j >= 0; j-- { stack << children[block][j] }
		for id in f.blocks[block].instructions {
			key := cse_key(f, id) or { continue }
			hash := if key.op == .intrinsic {
				intrinsic_hash(f, &f.intrinsics[int(f.insts[id].imm)])
			} else {
				cse_hash(key)
			}
			mut slot := int(hash & u64(capacity - 1))
			for {
				other := table[slot]
				if other < 0 {
					table[slot] = id
					break
				}
				other_key := cse_key(f, other) or {
					table[slot] = id
					break
				}
				if key == other_key && (key.op != .intrinsic || same_intrinsic(f, &f.intrinsics[int(f.insts[id].imm)], &f.intrinsics[int(f.insts[other].imm)])) {
					if cfg.dominates(owners[other], block) {
						f.insts[id] = as_copy(f.insts[id], other)
						removed++
					} else {
						table[slot] = id
					}
					break
				}
				slot = (slot + 1) & (capacity - 1)
			}
		}
	}
	return removed
}
