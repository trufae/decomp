// Copyright (c) 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
// Bounded result-evidence walks from types/mod.rs, used by interface recovery.
module analysis

import ir

struct TypeDepth {
	value int
	depth int
}

pub fn float_at_every_exit(f &ir.Function, reg int) bool {
	mut found := false
	for block in f.blocks {
		if block.term.kind != .ret { continue }
		value := snapshot_value(&block.register_out, reg)
		if value < 0 { return false }
		mut pending := [TypeDepth{ value: value }]
		for pending.len > 0 {
			item := pending.pop()
			id := resolved(f, item.value)
			if id < 0 || item.depth > 16 { return false }
			i := f.insts[id]
			if i.op == .zext || (i.op == .insert && i.imm == 0) {
				pending << TypeDepth{ value: if i.op == .zext { i.a } else { i.b }, depth: item.depth + 1 }
			} else if i.op in [.constant, .load] {
				continue
			} else if i.op in [.fadd, .fsub, .fmul, .fdiv, .fsqrt, .ffma, .fround, .fconvert, .sitofp] {
				found = true
			} else if i.op == .phi {
				for input in f.phis[int(i.imm)].inputs {
					if pending.len >= 64 { return false }
					pending << TypeDepth{ value: input.value, depth: item.depth + 1 }
				}
			} else {
				return false
			}
		}
	}
	return found
}

pub fn leftover_at_every_exit(f &ir.Function, reg int) bool {
	mut values := []int{}
	for block in f.blocks {
		if block.term.kind != .ret { continue }
		value := resolved(f, snapshot_value(&block.register_out, reg))
		if value < 0 || f.insts[value].op == .constant || values.len >= 16 { return false }
		values << value
	}
	if values.len == 0 { return false }
	for id, inst in f.insts {
		// set_reg is the retained machine-state mirror of the return snapshot.
		if inst.op in [.nop, .set_reg] { continue }
		for operand in f.value_operands(id) { if resolved(f, operand) in values { return false } }
	}
	for block in f.blocks {
		if block.term.kind == .ret { continue }
		if resolved(f, block.term.cond) in values || resolved(f, block.term.value) in values {
			return false
		}
	}
	return true
}
