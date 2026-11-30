// SPDX-License-Identifier: MIT
module ir

pub struct Cfg {
pub mut:
	successors   [][]int
	predecessors [][]int
	order        []int
	rank         []int
	idom         []int
}

// control_flow computes reverse postorder and immediate dominators using the
// Cooper-Harvey-Kennedy iteration. Unreachable blocks have rank/idom -1.
pub fn control_flow(f &Function) Cfg {
	n := f.blocks.len
	mut succ := [][]int{len: n}
	mut pred := [][]int{len: n}
	for bid in 0 .. n {
		term := f.blocks[bid].term
		if term.kind in [.jump, .branch] && term.target >= 0 && term.target < n {
			succ[bid] << term.target
			pred[term.target] << bid
		}
		if term.kind == .branch && term.other >= 0 && term.other < n && term.other != term.target {
			succ[bid] << term.other
			pred[term.other] << bid
		}
	}
	mut visited := []bool{len: n}
	mut post := []int{}
	mut stack := []int{}
	mut next := []int{len: n}
	if f.entry >= 0 && f.entry < n {
		stack << f.entry
		visited[f.entry] = true
	}
	for stack.len > 0 {
		bid := stack.last()
		if next[bid] < succ[bid].len {
			target := succ[bid][next[bid]]
			next[bid]++
			if !visited[target] {
				visited[target] = true
				stack << target
			}
		} else {
			post << stack.pop()
		}
	}
	post.reverse_in_place()
	mut rank := []int{len: n, init: -1}
	for i, bid in post { rank[bid] = i }
	mut idom := []int{len: n, init: -1}
	if post.len > 0 { idom[f.entry] = f.entry }
	mut changed := true
	for changed {
		changed = false
		for bid in post {
			if bid == f.entry { continue }
			mut parent := -1
			for p in pred[bid] {
				if idom[p] < 0 { continue }
				if parent < 0 {
					parent = p
				} else {
					parent = intersect_dominators(parent, p, &rank, &idom)
				}
			}
			if idom[bid] != parent {
				idom[bid] = parent
				changed = true
			}
		}
	}
	return Cfg{succ, pred, post, rank, idom}
}

fn intersect_dominators(first int, second int, rank &[]int, idom &[]int) int {
	mut a := first
	mut b := second
	for a != b {
		for rank[a] > rank[b] { a = idom[a] }
		for rank[b] > rank[a] { b = idom[b] }
	}
	return a
}

pub fn (cfg &Cfg) dominates(a int, b int) bool {
	if a < 0 || b < 0 || a >= cfg.idom.len || b >= cfg.idom.len { return false }
	if a == b { return true }
	mut cursor := b
	for cursor >= 0 && cfg.idom[cursor] != cursor {
		cursor = cfg.idom[cursor]
		if cursor == a { return true }
	}
	return false
}

// live_entry_registers solves register liveness over the CFG. A compact three-word
// bitset covers integer, flag, machine-state and 64-bit vector lane roots.
pub fn live_entry_registers(f &Function) []int {
	cfg := control_flow(f)
	n := f.blocks.len
	words := (register_count + 63) / 64
	mut uses := []u64{len: n * words}
	mut defs := []u64{len: n * words}
	for bid in 0 .. n {
		for id in f.blocks[bid].instructions {
			inst := f.insts[id]
			if inst.op in [.get_reg, .entry_reg] {
				index := bid * words + inst.reg / 64
				uses[index] |= (u64(1) << (inst.reg % 64)) & ~defs[index]
			} else if inst.op == .set_reg {
				defs[bid * words + inst.reg / 64] |= u64(1) << (inst.reg % 64)
			} else if inst.op == .unknown {
				for reg in f.effects[int(inst.imm)].reads {
					index := bid * words + reg / 64
					uses[index] |= (u64(1) << (reg % 64)) & ~defs[index]
				}
				for reg in f.effects[int(inst.imm)].writes {
					defs[bid * words + reg / 64] |= u64(1) << (reg % 64)
				}
			} else if inst.op == .call {
				for reg in f.calls[int(inst.imm)].arg_regs {
					index := bid * words + reg / 64
					uses[index] |= (u64(1) << (reg % 64)) & ~defs[index]
				}
				writes := if f.calls[int(inst.imm)].writes.len > 0 {
					f.calls[int(inst.imm)].writes.clone()
				} else {
					caller_saved_registers(f.abi)
				}
				for reg in writes { defs[bid * words + reg / 64] |= u64(1) << (reg % 64) }
			}
		}
	}
	mut live := []u64{len: n * words}
	mut changed := true
	for changed {
		changed = false
		for i := cfg.order.len - 1; i >= 0; i-- {
			bid := cfg.order[i]
			for word in 0 .. words {
				mut out := u64(0)
				for target in cfg.successors[bid] { out |= live[target * words + word] }
				index := bid * words + word
				new_live := uses[index] | (out & ~defs[index])
				if new_live != live[index] {
					live[index] = new_live
					changed = true
				}
			}
		}
	}
	mut inputs := []int{}
	if f.entry >= 0 && f.entry < n {
		for reg in 0 .. register_count {
			if live[f.entry * words + reg / 64] & (u64(1) << (reg % 64)) != 0 { inputs << reg }
		}
	}
	return inputs
}

// infer_parameters reports ABI argument registers read before a proven write.
// Vector arguments are raw low lanes; mixed integer/float ordering stays likely.
pub fn (mut f Function) infer_parameters() {
	inputs := live_entry_registers(f)
	f.params.clear()
	for reg in candidate_argument_registers(f.abi) { if reg in inputs { f.params << reg } }
}
