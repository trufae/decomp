// Copyright (c) 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
// Proven reverse jump threading from fd-opt/src/unthread.rs. Redirects are
// planned together, checked for conflicts, then reproved on the changed graph.
module ir

enum ControlArgKind {
	free
	value
	constant
}

struct ControlArg {
mut:
	kind     ControlArgKind
	value    int = -1
	constant u64
}

struct ControlRedirect implements IClone {
mut:
	edge    int
	source  int
	test    int
	target  int
	through int
	args    []ControlArg
	passed  []int
	reads   []int
}

fn candidate_test_values(f &Function, test int, bits int) []u64 {
	mask := width_mask(bits)
	mut candidates := [u64(0), u64(1) & mask, mask]
	for id in f.blocks[test].instructions {
		i := f.insts[id]
		if i.op == .nop { continue }
		for j in 0 .. i.op.arity() {
			if value := konst(f, i.operand(j)) {
				for candidate in [value, value + 1, value - 1] {
					item := candidate & mask
					if candidates.len < 16 && item !in candidates { candidates << item }
				}
			}
		}
	}
	return candidates
}

fn decide_redirect(f &Function, cfg &Cfg, owners &[]int, source int, edge int, test int) ?ControlRedirect {
	target := edge_target(f, edge)
	branch := f.blocks[test].term
	if branch.kind != .branch || branch.target == branch.other { return none }
	if target !in [branch.target, branch.other] { return none }
	want := u64(branch.target == target)
	through := test * 2 + int(want == 0)
	params := block_phis(f, test)
	mut args := []ControlArg{len: params.len}
	mut passed := []int{}
	for phi in block_phis(f, target) {
		value := phi_from(f, phi, test)?
		wanted := phi_from(f, phi, source)?
		passed << wanted
		index := params.index(value)
		if index >= 0 {
			if args[index].kind == .free {
				args[index] = ControlArg{ kind: .value, value: wanted }
			} else if args[index].kind != .value || args[index].value != wanted {
				return none
			}
		} else if value != wanted {
			return none
		}
	}
	mut facts := collect_condition_facts(f, cfg, source, edge)
	for index, arg in args {
		if arg.kind != .value { continue }
		if value := konst(f, arg.value) {
			facts.params[params[index]] = value
		} else if value := facts.facts[arg.value] {
			facts.params[params[index]] = value
		}
	}
	mut decided := false
	if value := evaluate_condition_fact(f, test, branch.cond, &facts, owners) {
		if value & 1 != want { return none }
		decided = true
	} else {
		for index in 0 .. params.len {
			if args[index].kind != .free { continue }
			for candidate in candidate_test_values(f, test, f.insts[params[index]].bits) {
				facts.params[params[index]] = candidate
				if value := evaluate_condition_fact(f, test, branch.cond, &facts, owners) {
					if value & 1 == want {
						args[index] = ControlArg{ kind: .constant, constant: candidate }
						decided = true
						break
					}
				}
			}
			if decided { break }
			facts.params.delete(params[index])
		}
	}
	if !decided { return none }
	for index in 0 .. args.len {
		if args[index].kind != .free { continue }
		for input in f.phis[int(f.insts[params[index]].imm)].inputs {
			owner := owners[input.value]
			if owner != test && cfg.dominates(owner, source) {
				args[index] = ControlArg{ kind: .value, value: input.value }
				break
			}
		}
		if args[index].kind == .free { args[index] = ControlArg{ kind: .constant } }
	}
	mut reads := []int{}
	for value, _ in facts.facts {
		if f.insts[value].op == .phi && owners[value] !in reads { reads << owners[value] }
	}
	return ControlRedirect{ edge: edge, source: source, test: test, target: target, through: through, args: args, passed: passed, reads: reads }
}

fn reaches_without_backedge(cfg &Cfg, from int, to int) bool {
	mut seen := []bool{len: cfg.rank.len}
	mut stack := [from]
	seen[from] = true
	mut count := 0
	for stack.len > 0 {
		block := stack.pop()
		count++
		if block == to || count > 512 { return true }
		for next in cfg.successors[block] {
			if !seen[next] && !cfg.dominates(next, block) {
				seen[next] = true
				stack << next
			}
		}
	}
	return false
}

fn ends_within_eight_blocks(cfg &Cfg, block int) bool {
	mut seen := [block]
	mut at := 0
	for at < seen.len {
		here := seen[at]
		at++
		for next in cfg.successors[here] {
			if cfg.rank[next] <= cfg.rank[here] { return false }
			if next !in seen {
				if seen.len >= 8 { return false }
				seen << next
			}
		}
	}
	return true
}

fn plan_redirects(f &Function, cfg &Cfg, owners &[]int, escapes &[]bool, focus &[]bool) []ControlRedirect {
	mut tests := []bool{len: f.blocks.len}
	for block in cfg.order {
		mut body := 0
		for id in f.blocks[block].instructions { if f.insts[id].op !in [.nop, .phi] { body++ } }
		tests[block] = body <= 24 && retestable_block(f, cfg, block, owners, escapes)
	}
	mut plans := []ControlRedirect{}
	for source in cfg.order {
		term := f.blocks[source].term
		if term.kind == .branch && term.target == term.other { continue }
		for edge in block_edges(f, source) {
			target := edge_target(f, edge)
			if focus.len > 0 && !focus[target] { continue }
			if ends_within_eight_blocks(cfg, target) { continue }
			mut best := -1
			for test in cfg.predecessors[target] {
				if test == source || !tests[test] || (best >= 0 && cfg.rank[best] <= cfg.rank[test]) {
					continue
				}
				if test in cfg.successors[source] { continue } // one incoming value per predecessor
				if cfg.dominates(target, test) || cfg.dominates(test, source) { continue }
				if cfg.rank[test] <= cfg.rank[source] && reaches_without_backedge(cfg, test, source) {
					continue
				}
				parent := cfg.idom[test]
				if parent < 0 || !cfg.dominates(parent, source) { continue }
				if _ := decide_redirect(f, cfg, owners, source, edge, test) { best = test }
			}
			if best >= 0 {
				if plan := decide_redirect(f, cfg, owners, source, edge, best) { plans << plan }
			}
		}
	}
	return plans
}

fn apply_redirect(mut f Function, plan &ControlRedirect, mut log ControlUndo) {
	params := block_phis(f, plan.test)
	for index, arg in plan.args {
		value := if arg.kind == .value {
			arg.value
		} else {
			log.block(f, plan.source)
			f.append(plan.source, Inst{ op: .constant, bits: f.insts[params[index]].bits, imm: arg.constant, address: f.blocks[plan.source].term.address })
		}
		set_phi_from(mut f, params[index], plan.source, value, mut log)
	}
	replace_edge(mut f, plan.edge, plan.test, mut log)
	mut still_enters := false
	for edge in block_edges(f, plan.source) {
		if edge_target(f, edge) == plan.target { still_enters = true }
	}
	if !still_enters {
		for phi in block_phis(f, plan.target) { remove_phi_from(mut f, phi, plan.source, mut log) }
	}
}

fn redirect_still_holds(f &Function, cfg &Cfg, owners &[]int, plan &ControlRedirect) bool {
	if edge_target(f, plan.edge) != plan.test || edge_target(f, plan.through) != plan.target {
		return false
	}
	branch := f.blocks[plan.test].term
	if branch.kind != .branch { return false }
	params := block_phis(f, plan.test)
	mut args := []int{}
	for phi in params { args << phi_from(f, phi, plan.source) or { return false } }
	phis := block_phis(f, plan.target)
	if phis.len != plan.passed.len { return false }
	for index, phi in phis {
		value := phi_from(f, phi, plan.test) or { return false }
		position := params.index(value)
		actual := if position >= 0 { args[position] } else { value }
		if actual != plan.passed[index] { return false }
	}
	mut facts := collect_condition_facts(f, cfg, plan.source, plan.edge)
	for index, arg in args {
		if value := konst(f, arg) {
			facts.params[params[index]] = value
		} else if value := facts.facts[arg] {
			facts.params[params[index]] = value
		}
	}
	value := evaluate_condition_fact(f, plan.test, branch.cond, &facts, owners) or { return false }
	return value & 1 == u64(plan.through % 2 == 0)
}

fn redirect_skipped_tests(mut f Function, focus &[]bool, mut log ControlUndo, mut stats ControlRecoveryStats) int {
	cfg := control_flow(f)
	owners := instruction_owners(f)
	escapes := escaped_values(f, &owners)
	mut plans := plan_redirects(f, &cfg, &owners, &escapes, focus)
	mut targets := []bool{len: f.blocks.len}
	for plan in plans { targets[plan.test] = true }
	mut unconflicted := []ControlRedirect{}
	for plan in plans {
		mut conflict := false
		for block in plan.reads { if block != plan.test && targets[block] { conflict = true } }
		if conflict { stats.conflicts++ } else { unconflicted << plan.clone() }
	}
	plans = unconflicted.clone()
	plans.sort(a.edge < b.edge)
	for {
		old_len := plans.len
		mut single := []ControlRedirect{}
		for plan in plans {
			mut valid := true
			for pred in cfg.predecessors[plan.target] {
				if pred == plan.test { continue }
				for edge in block_edges(f, pred) {
					if edge_target(f, edge) != plan.target { continue }
					mut redirected := false
					for other in plans {
						if other.edge == edge && other.test == plan.test {
							redirected = true
							break
						}
					}
					if !redirected { valid = false }
				}
			}
			if valid { single << plan.clone() }
		}
		mut uncrossed := []ControlRedirect{}
		for plan in single {
			mut crossed := false
			for other in uncrossed {
				if other.edge == plan.through || other.through == plan.edge { crossed = true }
			}
			if crossed { stats.dropped++ } else { uncrossed << plan.clone() }
		}
		plans = uncrossed.clone()
		if plans.len == old_len { break }
	}
	for plans.len > 0 {
		mut trial := control_checkpoint(f)
		for plan in plans { apply_redirect(mut f, &plan, mut trial) }
		new_cfg := control_flow(f)
		new_owners := instruction_owners(f)
		mut kept := []ControlRedirect{}
		mut reachable := true
		for block in cfg.order { if new_cfg.rank[block] < 0 { reachable = false } }
		for plan in plans {
			if redirect_still_holds(f, &new_cfg, &new_owners, &plan) { kept << plan.clone() }
		}
		mut verified := true
		verify(f) or { verified = false }
		if reachable && verified && kept.len == plans.len {
			log.absorb(&trial)
			return plans.len
		}
		trial.rollback(mut f)
		if !reachable || !verified || kept.len == plans.len { kept.clear() }
		stats.refused += plans.len - kept.len
		plans = kept.clone()
	}
	return 0
}
