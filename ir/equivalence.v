// Copyright (c) 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
// fd-opt/src/equiv.rs: deterministic execution checks, including partial traces.
module ir

// EquivRng uses SplitMix64, shared with the compiler-shaped regression generator.
pub struct EquivRng {
pub mut:
	state u64
}

pub fn (mut random EquivRng) next() u64 {
	random.state += u64(0x9e3779b97f4a7c15)
	return oracle_mix(random.state)
}

pub fn (mut random EquivRng) below(count int) int {
	return int(random.next() % u64(if count < 1 { 1 } else { count }))
}

pub fn (mut random EquivRng) chance(percent int) bool {
	return random.next() % 100 < u64(percent)
}

pub fn (mut random EquivRng) edge() u64 {
	edges := [u64(0), 1, 2, ~u64(0), ~u64(1), u64(1) << 63, (u64(1) << 63) - 1, (u64(1) << 63) + 1,
		0x7f, 0x80, 0xff, 0x100, 0x7fff, 0x8000, 0xffff, 0x7fffffff, 0x80000000, 0xffffffff,
		0x100000000, 0xffffffff80000000]
	return match random.below(10) {
		0, 1, 2, 3 { edges[random.below(edges.len)] }
		4 { random.next() % 64 }
		5 { u64(0) - random.next() % 64 }
		6 { u64(1) << random.below(64) }
		else { random.next() }
	}
}

pub fn edge_biased_registers(seed u64) []u64 {
	extremes := [u64(0), 1, ~u64(0), u64(1) << 63, (u64(1) << 63) - 1, 0xffffffff, 0x80000000,
		0x7fffffff, 0xffffffff80000000]
	mut random := EquivRng{ state: seed ^ u64(0x5bd1e9959d2c4f1b) }
	only_extremes := random.below(6) == 0
	mut regs := []u64{len: register_count}
	for reg in 0 .. register_count {
		if reg > 0 && random.chance(15) {
			other := random.below(reg)
			if register_bits(reg) == register_bits(other) {
				regs[reg] = regs[other]
				continue
			}
		}
		regs[reg] = (if only_extremes {
			extremes[random.below(extremes.len)]
		} else {
			random.edge()
		}) & width_mask(register_bits(reg))
	}
	return regs
}

pub struct EquivOptions implements IClone {
pub:
	runs          int = 32
	seed          u64 = 1
	step_limit    int = 20000
	compare       TraceCompare
	scribble_skip [register_count]bool
	entry_values  map[int]u64
}

pub struct EquivStats {
pub mut:
	runs         int
	events       u64
	step_limited int
}

// Fixed bytes are reapplied after effects, matching the source checker's P5
// premise. Callers populate them with actual input bytes, never fold results.
pub struct EquivChecker implements IClone {
pub mut:
	fixed_memory map[u64]u8
}

pub fn (mut checker EquivChecker) add_fixed(address u64, bytes &[]u8) {
	for offset, byte in *bytes { checker.fixed_memory[address + u64(offset)] = byte }
}

pub fn (mut checker EquivChecker) check(before &Function, after &Function, options &EquivOptions, immutable &ConstMemory) !EquivStats {
	verify(before)!
	verify(after)!
	if before.abi != after.abi { return error('equivalence requires the same calling convention') }
	if options.runs < 0 || options.step_limit < 1 {
		return error('invalid equivalence run or step limit')
	}
	mut stats := EquivStats{}
	mut seeds := EquivRng{ state: options.seed }
	for run in 0 .. options.runs {
		seed := if run == 0 { options.seed } else { seeds.next() }
		scribble := run % 2 == 1
		events, limited := checker.check_run(before, after, seed, scribble, options, immutable) or {
			return error('run ${run} (seed 0x${seed:x}, scribble ${scribble}): ${err.msg()}')
		}
		stats.runs++
		stats.events += events
		if limited { stats.step_limited++ }
	}
	return stats
}

pub fn check_equivalent(before &Function, after &Function, options &EquivOptions, immutable &ConstMemory) !EquivStats {
	mut checker := EquivChecker{}
	return checker.check(before, after, options, immutable)
}

pub fn (mut checker EquivChecker) check_run(before &Function, after &Function, seed u64, scribble bool, options &EquivOptions, immutable &ConstMemory) !(u64, bool) {
	mut regs := edge_biased_registers(seed)
	for reg, value in options.entry_values {
		if reg < 0 || reg >= register_count { return error('invalid fixed entry register') }
		regs[reg] = value & width_mask(register_bits(reg))
	}
	eval_options := EvalOptions{
		seed:                   seed
		unknown_memory:         true
		sample_undef:           true
		model_effects:          true
		scribble:               scribble
		scribble_skip:          options.scribble_skip
		restore_initial_memory: true
	}
	mut left := evaluate_trace(before, &regs, &checker.fixed_memory, options.step_limit, eval_options, immutable)!
	mut right := evaluate_trace(after, &regs, &checker.fixed_memory, options.step_limit, eval_options, immutable)!
	mut endless := ''
	if left.step_limited() && !right.step_limited() {
		ended := right.steps
		limit := one_sided_limit(ended, before, options.step_limit)
		left = evaluate_trace(before, &regs, &checker.fixed_memory, limit, eval_options, immutable)!
		if left.step_limited() {
			endless = 'after ends after ${ended} steps, before does not end within ${limit} steps'
			if right.events.len > 0 { right.events.pop() }
		}
	} else if right.step_limited() && !left.step_limited() {
		ended := left.steps
		limit := one_sided_limit(ended, after, options.step_limit)
		right = evaluate_trace(after, &regs, &checker.fixed_memory, limit, eval_options, immutable)!
		if right.step_limited() {
			endless = 'before ends after ${ended} steps, after does not end within ${limit} steps'
			if left.events.len > 0 { left.events.pop() }
		}
	}
	limited := left.step_limited() || right.step_limited()
	if limited {
		a := left.events.len - if left.step_limited() { 1 } else { 0 }
		b := right.events.len - if right.step_limited() { 1 } else { 0 }
		common := if a < b { a } else { b }
		left.events.trim(common)
		right.events.trim(common)
	}
	for trace in [&left, &right] {
		for event in trace.events {
			if event.kind == .malformed {
				return error('interpreter could not execute valid IR: ${event.detail}')
			}
		}
	}
	compare := TraceCompare{ ...options.compare, dropped_clobbers: true, seed: seed }
	if difference := left.first_difference(&right, &compare) { return error(difference) }
	if endless.len > 0 { return error(endless) }
	return u64(left.events.len), limited
}

pub fn one_sided_limit(ended_steps int, f &Function, step_limit int) int {
	limit := u64(if ended_steps > 0 { ended_steps } else { 0 }) * 32 + u64(live_instruction_count(f)) * 2 + u64(step_limit)
	return if limit > u64(0x7fffffff) { 0x7fffffff } else { int(limit) }
}
