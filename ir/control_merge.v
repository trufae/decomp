// Copyright (c) 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
// fd-opt/src/merge.rs: factor a duplicated branch suffix into a common block.
module ir

struct TestPair {
	representative int
	member         int
}

struct TestMatch implements IClone {
	block int
	pairs []TestPair
}

struct MergePlace implements IClone {
mut:
	inst        int = -1
	operand     int
	phi         int = -1
	values      []int
	replacement int = -1
}

fn suffix_movable(i Inst) bool {
	if i.op in [.nop, .phi, .entry_reg, .undef, .copy_in, .copy_out] { return false }
	return i.op == .load || (i.op.is_pure() && !i.op.may_trap())
}

fn matching_shape(a Inst, b Inst, inverse bool) bool {
	if a.bits != b.bits || a.op.arity() != b.op.arity() { return false }
	if inverse { return integer_comparison(a.op) && inverse_comparison(a.op) == b.op }
	return a.op == b.op && a.imm == b.imm && a.reg == b.reg && a.undef_kind == b.undef_kind
}

fn paired_value(pairs &[]TestPair, value int) ?int {
	for pair in pairs { if pair.representative == value { return pair.member } }
	return none
}

fn paired_operand(f &Function, pairs &[]TestPair, a int, b int) bool {
	if member := paired_value(pairs, a) { return member == b }
	for pair in pairs { if pair.member == b { return false } }
	return f.insts[a].bits == f.insts[b].bits
}

fn consistent_suffix(f &Function, representative int, member int, pairs &[]TestPair) bool {
	for pair in pairs {
		a := f.insts[pair.representative]
		b := f.insts[pair.member]
		for j in 0 .. a.op.arity() {
			if !paired_operand(f, pairs, a.operand(j), b.operand(j)) { return false }
		}
	}
	for target in [f.blocks[representative].term.target, f.blocks[representative].term.other] {
		for phi in block_phis(f, target) {
			a := phi_from(f, phi, representative) or { return false }
			b := phi_from(f, phi, member) or { return false }
			if !paired_operand(f, pairs, a, b) { return false }
		}
	}
	return true
}

fn match_test_suffix(f &Function, representative int, member int, escapes &[]bool) []TestPair {
	r := f.blocks[representative].term
	m := f.blocks[member].term
	if r.kind != .branch || m.kind != .branch || r.target == r.other { return []TestPair{} }
	if !((r.target == m.target && r.other == m.other) || (r.target == m.other && r.other == m.target)) {
		return []TestPair{}
	}
	swapped := r.target != m.target
	mut ri := f.blocks[representative].instructions.len - 1
	mut mi := f.blocks[member].instructions.len - 1
	mut pairs := []TestPair{}
	for ri >= 0 && mi >= 0 && pairs.len < 16 {
		a := f.blocks[representative].instructions[ri]
		b := f.blocks[member].instructions[mi]
		if f.insts[a].op == .nop {
			ri--
			continue
		}
		if f.insts[b].op == .nop {
			mi--
			continue
		}
		if !suffix_movable(f.insts[a]) || !suffix_movable(f.insts[b]) || escapes[a] || escapes[b] {
			break
		}
		inverse := swapped && a == r.cond
		if inverse != (swapped && b == m.cond) || !matching_shape(f.insts[a], f.insts[b], inverse) {
			break
		}
		pairs << TestPair{a, b}
		ri--
		mi--
	}
	mut condition := -1
	for j, pair in pairs {
		if pair.representative == r.cond && pair.member == m.cond { condition = j }
	}
	if condition < 0 { return []TestPair{} }
	for length := pairs.len; length > condition; length-- {
		candidate := pairs[..length].clone()
		if consistent_suffix(f, representative, member, &candidate) { return candidate }
	}
	return []TestPair{}
}

fn collect_merge_places(f &Function, representative int, matches &[]TestMatch, length int) ?[]MergePlace {
	mut places := []MergePlace{}
	rep_pairs := &matches[0].pairs
	for j := length - 1; j >= 0; j-- {
		id := (*rep_pairs)[j].representative
		i := f.insts[id]
		for operand in 0 .. i.op.arity() {
			value := i.operand(operand)
			if _ := paired_value(rep_pairs, value) { continue }
			mut values := [value]
			for member in matches { values << f.insts[member.pairs[j].member].operand(operand) }
			places << MergePlace{ inst: id, operand: operand, values: values }
		}
	}
	for target in [f.blocks[representative].term.target, f.blocks[representative].term.other] {
		for phi in block_phis(f, target) {
			value := phi_from(f, phi, representative)?
			if _ := paired_value(rep_pairs, value) { continue }
			mut values := [value]
			for member in matches { values << phi_from(f, phi, member.block)? }
			places << MergePlace{ phi: phi, values: values }
		}
	}
	for place in places {
		mut all_constants := true
		mut same_constant := true
		first := f.insts[place.values[0]]
		for value in place.values {
			i := f.insts[value]
			all_constants = all_constants && i.op == .constant
			same_constant = same_constant && i.bits == first.bits && i.imm == first.imm
		}
		if all_constants && !same_constant { return none }
	}
	return places
}

fn merge_test_class(mut f Function, representative int, matches &[]TestMatch, length int, mut log ControlUndo) bool {
	mut places := collect_merge_places(f, representative, matches, length) or { return false }
	join := f.add_block(synthetic_address(f))
	mut members := [representative]
	for member in matches { members << member.block }
	for row in 0 .. places.len {
		values := &places[row].values
		first := (*values)[0]
		mut same := true
		mut constants := true
		for value in *values {
			same = same && value == first
			constants = constants && f.insts[value].op == .constant
		}
		if same {
			places[row].replacement = first
			continue
		}
		if constants {
			places[row].replacement = f.append(join, f.insts[first])
			continue
		}
		mut previous := -1
		for earlier in 0 .. row {
			if places[earlier].values == *values {
				previous = places[earlier].replacement
				break
			}
		}
		if previous >= 0 {
			places[row].replacement = previous
			continue
		}
		phi := f.add_phi(join, f.insts[first].bits)
		mut inputs := []PhiInput{}
		for column, block in members { inputs << PhiInput{block, (*values)[column]} }
		f.set_phi_inputs(phi, inputs)
		places[row].replacement = phi
	}
	for place in places {
		if place.inst >= 0 {
			log.instruction(f, place.inst)
			match place.operand {
				0 { f.insts[place.inst].a = place.replacement }
				1 { f.insts[place.inst].b = place.replacement }
				else { f.insts[place.inst].c = place.replacement }
			}
		}
	}
	old_term := f.blocks[representative].term
	f.blocks[join].term = old_term
	for target in [old_term.target, old_term.other] {
		for phi in block_phis(f, target) {
			mut value := phi_from(f, phi, representative) or { return false }
			for place in places {
				if place.phi == phi {
					value = place.replacement
					break
				}
			}
			for block in members { remove_phi_from(mut f, phi, block, mut log) }
			set_phi_from(mut f, phi, join, value, mut log)
		}
	}
	for column, block in members {
		log.block(f, block)
		mut removed := []int{}
		for j in 0 .. length {
			id := if column == 0 {
				matches[0].pairs[j].representative
			} else {
				matches[column - 1].pairs[j].member
			}
			removed << id
			if column > 0 {
				log.instruction(f, id)
				f.insts[id].op = .nop
			}
		}
		mut retained := []int{}
		for id in f.blocks[block].instructions { if id !in removed { retained << id } }
		f.blocks[block].instructions = retained
		if column == 0 {
			for j := removed.len - 1; j >= 0; j-- { f.blocks[join].instructions << removed[j] }
		}
		for reg, value in f.blocks[block].register_out {
			if value in removed { f.blocks[block].register_out[reg] = -1 }
		}
		f.blocks[block].term = Term{ kind: .jump, target: join, address: f.blocks[block].term.address }
	}
	return true
}

fn merge_duplicated_tests(mut f Function, focus &[]bool, mut log ControlUndo) int {
	cfg := control_flow(f)
	owners := instruction_owners(f)
	escapes := escaped_values(f, &owners)
	mut taken := []bool{len: f.blocks.len}
	mut merged := 0
	for representative in cfg.order {
		if taken[representative] { continue }
		r := f.blocks[representative].term
		if r.kind != .branch || r.target == r.other || representative in [r.target, r.other] {
			continue
		}
		if focus.len > 0 && !focus[r.target] && !focus[r.other] { continue }
		mut matches := []TestMatch{}
		mut length := 16
		for member in cfg.order {
			if member <= representative || taken[member] { continue }
			pairs := match_test_suffix(f, representative, member, &escapes)
			if pairs.len == 0 { continue }
			if pairs.len < length { length = pairs.len }
			matches << TestMatch{ block: member, pairs: pairs }
		}
		if matches.len == 0 { continue }
		mut kept := []TestMatch{}
		for member in matches {
			pairs := member.pairs[..length].clone()
			mut has_cond := false
			for pair in pairs {
				if pair.representative == r.cond && pair.member == f.blocks[member.block].term.cond {
					has_cond = true
				}
			}
			if has_cond && consistent_suffix(f, representative, member.block, &pairs) {
				kept << TestMatch{ block: member.block, pairs: pairs }
			}
		}
		if kept.len == 0 { continue }
		class_size := kept.len + 1
		if cfg.predecessors[r.target].len != class_size && cfg.predecessors[r.other].len != class_size {
			continue
		}
		if merge_test_class(mut f, representative, &kept, length, mut log) {
			merged += class_size
			taken[representative] = true
			for member in kept { taken[member.block] = true }
		}
	}
	return merged
}
