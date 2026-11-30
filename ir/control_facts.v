// Copyright (c) 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
// fd-opt/src/cond.rs: path facts, chosen phi arguments, and safe retesting.
module ir

struct ConditionFacts {
mut:
	facts  map[int]u64
	params map[int]u64
}

fn collect_condition_facts(f &Function, cfg &Cfg, source int, edge int) ConditionFacts {
	mut facts := ConditionFacts{}
	term := f.blocks[source].term
	if edge >= 0 && term.kind == .branch { facts.facts[term.cond] = u64(edge % 2 == 0) }
	mut here := source
	for _ in 0 .. 32 {
		idom := cfg.idom[here]
		if idom < 0 || idom == here { break }
		mut incoming := 0
		for pred in cfg.predecessors[here] { if !cfg.dominates(here, pred) { incoming++ } }
		parent := f.blocks[idom].term
		if incoming == 1 && parent.kind == .branch {
			a := parent.target == here
			b := parent.other == here
			if a != b && parent.cond !in facts.facts { facts.facts[parent.cond] = u64(a) }
		}
		here = idom
	}
	return facts
}

fn fact_operand(f &Function, value int, facts &ConditionFacts, local &map[int]u64) ?u64 {
	if result := local[value] { return result }
	if result := facts.params[value] { return result }
	if result := konst(f, value) { return result }
	if result := facts.facts[value] { return result }
	return none
}

fn evaluate_condition_fact(f &Function, test int, value int, facts &ConditionFacts, owners &[]int) ?u64 {
	mut local := map[int]u64{}
	for id in f.blocks[test].instructions {
		i := f.insts[id]
		if i.op in [.nop, .phi] { continue }
		mut reads_test := false
		for j in 0 .. i.op.arity() { if owners[i.operand(j)] == test { reads_test = true } }
		mut found := false
		if !reads_test && i.op.is_pure() && i.op !in [.undef, .entry_reg] {
			if key := cse_key(f, id) {
				for fact, known in facts.facts {
					other := cse_key(f, fact) or { continue }
					if key == other {
						local[id] = known
						found = true
						break
					}
				}
			}
		}
		if found { continue }
		if !i.op.is_pure() || i.op.is_float() { continue }
		if i.op == .constant {
			local[id] = i.imm
			continue
		}
		if i.op.arity() == 0 { continue }
		mut args := [3]u64{}
		mut known := true
		for j in 0 .. i.op.arity() {
			args[j] = fact_operand(f, i.operand(j), facts, &local) or {
				known = false
				u64(0)
			}
		}
		if !known { continue }
		a_bits := f.insts[i.a].bits
		b_bits := if i.b >= 0 { f.insts[i.b].bits } else { i.bits }
		result := eval_scalar(i.op, i.bits, args[0], args[1], args[2], a_bits, b_bits, i.imm) or { continue }
		local[id] = result
	}
	if owners[value] == test && f.insts[value].op != .phi { return local[value] or { return none } }
	return fact_operand(f, value, facts, &local)
}

fn retestable_block(f &Function, cfg &Cfg, block int, owners &[]int, escapes &[]bool) bool {
	if f.blocks[block].term.kind != .branch { return false }
	entry_once := cfg.predecessors[f.entry].len == 0
	mut invariant := []int{}
	for id in f.blocks[block].instructions {
		i := f.insts[id]
		if i.op in [.nop, .phi] { continue }
		// Unknown memory reads can fault here, so retesting does not speculate them.
		if !i.op.is_pure() || i.op.may_trap() || i.op in [.undef, .entry_reg] { return false }
		mut stable := true
		for j in 0 .. i.op.arity() {
			arg := i.operand(j)
			if f.insts[arg].op != .constant && arg !in invariant && !(entry_once && owners[arg] == f.entry && f.insts[arg].op != .load) {
				stable = false
			}
		}
		if stable {
			invariant << id
		} else if escapes[id] {
			return false
		}
	}
	for target in cfg.successors[block] {
		for phi in block_phis(f, target) {
			arg := phi_from(f, phi, block) or { return false }
			if owners[arg] == block && f.insts[arg].op != .phi && arg !in invariant { return false }
		}
	}
	return true
}
