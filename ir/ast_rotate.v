// Copyright (c) 2026 Dimitri Fourny and V decomp contributors. MIT license.
// fd-emit/lower/rotate.rs, applied to the statement AST's private unthreaded IR.
// The interpreter and printer consume the same proved pretest control flow.
module ir

pub struct RotationStats {
pub mut:
	candidates int
	rotated    int
	bounded    bool
}

struct RotationPath implements IClone {
mut:
	blocks []int
	copies []int
	end    int = -1
}

enum RotationExprKind {
	value
	local
	operation
}

struct RotationExpr {
	kind        RotationExprKind
	value       int = -1
	guard_value int = -1
	local       int = -1
	inst        Inst
	a           int = -1
	b           int = -1
	c           int = -1
}

struct RotationExit {
	local int
	expr  int
}

struct GuardRotation implements IClone {
mut:
	guard     int = -1
	latch     int = -1
	header    int = -1
	follow    int = -1
	entry     RotationPath
	back      RotationPath
	skip      RotationPath
	leave     RotationPath
	exprs     []RotationExpr
	condition int = -1
	exits     []RotationExit
	remove    []int
}

struct RotationProof {
	guard  int
	latch  int
	owners []int
	entry  map[int]int
	back   map[int]int
	stable []bool
mut:
	budget int = 32768
}

// Original value, block and call IDs remain stable. New tests are appended;
// rejected candidates do not modify the function.
pub fn rotate_guarded_loops(mut f Function) RotationStats {
	mut stats := RotationStats{}
	if f.blocks.len > 100000 || f.insts.len > 1000000 || f.phis.len > 0 || f.local_bits.len > 4096 || u64(f.local_bits.len) * u64(f.blocks.len) > 16777216 {
		stats.bounded = true
		return stats
	}
	for _ in 0 .. 128 {
		cfg := control_flow(&f)
		forest := loop_forest(&f, &cfg)
		mut applied := false
		for loop_id := forest.loops.len - 1; loop_id >= 0; loop_id-- {
			if forest.loops[loop_id].num_latches != 1 { continue }
			stats.candidates++
			plan := rotation_plan(&f, &cfg, &forest, loop_id) or { continue }
			apply_rotation(mut f, &plan)
			stats.rotated++
			applied = true
			break
		}
		if !applied { return stats }
	}
	stats.bounded = true
	return stats
}

fn rotation_path(f &Function, start int, stop int) ?RotationPath {
	mut path := RotationPath{}
	fill_rotation_path(f, start, stop, mut path)?
	return path
}

fn fill_rotation_path(f &Function, start int, stop int, mut path RotationPath) ? {
	mut at := start
	for _ in 0 .. 256 {
		if at < 0 || at >= f.blocks.len || at in path.blocks { return none }
		if at == stop {
			path.end = at
			return
		}
		block := &f.blocks[at]
		if block.term.kind != .jump {
			path.end = at
			return
		}
		for id in block.instructions {
			if f.insts[id].op !in [.nop, .copy_out] {
				path.end = at
				return
			}
		}
		path.blocks << at
		for id in block.instructions { if f.insts[id].op == .copy_out { path.copies << id } }
		at = block.term.target
	}
	return none
}

fn rotation_exclusive(cfg &Cfg, path &RotationPath, predecessor int) bool {
	mut previous := predecessor
	for block in path.blocks {
		if cfg.predecessors[block].len != 1 || cfg.predecessors[block][0] != previous {
			return false
		}
		previous = block
	}
	return true
}

fn rotation_copy_map(f &Function, path &RotationPath) ?map[int]int {
	mut values := map[int]int{}
	for id in path.copies {
		inst := f.insts[id]
		local := int(inst.imm)
		if local in values { return none }
		values[local] = inst.a
	}
	return values
}

fn rotation_plan(f &Function, cfg &Cfg, forest &LoopForest, loop_id int) ?GuardRotation {
	header := forest.loops[loop_id].header
	if header == f.entry || cfg.predecessors[header].len != 2 { return none }
	guard_candidate := rotation_guard(f, cfg, forest, loop_id)?
	mut latch := forest.latch_blocks[forest.loops[loop_id].first_latch]
	for _ in 0 .. 256 {
		if f.blocks[latch].term.kind == .branch { break }
		if latch == header || cfg.predecessors[latch].len != 1 { return none }
		for id in f.blocks[latch].instructions {
			if f.insts[id].op !in [.nop, .copy_out] { return none }
		}
		latch = cfg.predecessors[latch][0]
	}
	if f.blocks[latch].term.kind != .branch || !forest.contains(loop_id, latch) { return none }
	for back_true in [true, false] {
		back_start := if back_true {
			f.blocks[latch].term.target
		} else {
			f.blocks[latch].term.other
		}
		back := rotation_path(f, back_start, header) or { continue }
		if back.end != header || !rotation_exclusive(cfg, &back, latch) { continue }
		leave_start := if back_true {
			f.blocks[latch].term.other
		} else {
			f.blocks[latch].term.target
		}
		leave := rotation_path(f, leave_start, header) or { continue }
		if leave.end == header || forest.contains(loop_id, leave.end) { continue }
		for guard in [guard_candidate] {
			if forest.contains(loop_id, guard) || f.blocks[guard].term.kind != .branch || !cfg.dominates(guard, header) {
				continue
			}
			for entry_true in [true, false] {
				enter_start := if entry_true {
					f.blocks[guard].term.target
				} else {
					f.blocks[guard].term.other
				}
				entry := rotation_path(f, enter_start, header) or { continue }
				if entry.end != header || !rotation_exclusive(cfg, &entry, guard) { continue }
				skip_start := if entry_true {
					f.blocks[guard].term.other
				} else {
					f.blocks[guard].term.target
				}
				skip := rotation_path(f, skip_start, header) or { continue }
				if skip.end != leave.end { continue }
				mut plan := GuardRotation{ guard: guard, latch: latch, header: header, follow: leave.end, entry: entry.clone(), back: back.clone(), skip: skip.clone(), leave: leave.clone() }
				rotation_common_follow(f, mut plan)
				if !rotation_exclusive(cfg, &plan.skip, guard) || !rotation_exclusive(cfg, &plan.leave, latch) {
					continue
				}
				if prove_rotation(f, cfg, entry_true, back_true, mut plan) { return plan }
			}
		}
	}
	return none
}

fn rotation_guard(f &Function, cfg &Cfg, forest &LoopForest, loop_id int) ?int {
	header := forest.loops[loop_id].header
	mut at := -1
	for pred in cfg.predecessors[header] {
		if !forest.contains(loop_id, pred) {
			if at >= 0 { return none }
			at = pred
		}
	}
	for _ in 0 .. 256 {
		if at < 0 || forest.contains(loop_id, at) { return none }
		if f.blocks[at].term.kind == .branch { return at }
		if f.blocks[at].term.kind != .jump || cfg.predecessors[at].len != 1 { return none }
		for id in f.blocks[at].instructions {
			if f.insts[id].op !in [.nop, .copy_out] { return none }
		}
		at = cfg.predecessors[at][0]
	}
	return none
}

fn rotation_common_follow(f &Function, mut plan GuardRotation) {
	mut shared := 0
	for shared < plan.skip.blocks.len && shared < plan.leave.blocks.len && plan.skip.blocks[plan.skip.blocks.len - shared - 1] == plan.leave.blocks[plan.leave.blocks.len - shared - 1] {
		shared++
	}
	if shared == 0 { return }
	plan.follow = plan.skip.blocks[plan.skip.blocks.len - shared]
	plan.skip.blocks.trim(plan.skip.blocks.len - shared)
	plan.leave.blocks.trim(plan.leave.blocks.len - shared)
	plan.skip.end = plan.follow
	plan.leave.end = plan.follow
	plan.skip.copies.clear()
	plan.leave.copies.clear()
	for block in plan.skip.blocks {
		for id in f.blocks[block].instructions {
			if f.insts[id].op == .copy_out { plan.skip.copies << id }
		}
	}
	for block in plan.leave.blocks {
		for id in f.blocks[block].instructions {
			if f.insts[id].op == .copy_out { plan.leave.copies << id }
		}
	}
}

fn rotation_local_live(f &Function, cfg &Cfg, start int, local int) bool {
	mut seen := []bool{len: f.blocks.len}
	mut pending := [start]
	for pending.len > 0 {
		block := pending.pop()
		if seen[block] { continue }
		seen[block] = true
		mut killed := false
		for id in f.blocks[block].instructions {
			inst := f.insts[id]
			if inst.op == .copy_in && int(inst.imm) == local { return true }
			if inst.op == .copy_out && int(inst.imm) == local {
				killed = true
				break
			}
		}
		if !killed { pending << cfg.successors[block] }
	}
	return false
}

fn prove_rotation(f &Function, cfg &Cfg, entry_true bool, back_true bool, mut plan GuardRotation) bool {
	entry := rotation_copy_map(f, &plan.entry) or { return false }
	back := rotation_copy_map(f, &plan.back) or { return false }
	skip := rotation_copy_map(f, &plan.skip) or { return false }
	leave := rotation_copy_map(f, &plan.leave) or { return false }
	mut owners := []int{len: f.insts.len, init: -1}
	for block, body in f.blocks {
		for id in body.instructions { owners[id] = block }
	}
	mut stable := []bool{len: f.insts.len}
	for id, owner in owners { stable[id] = owner >= 0 && cfg.dominates(owner, plan.guard) }
	mut proof := RotationProof{ guard: plan.guard, latch: plan.latch, owners: owners, entry: entry, back: back, stable: stable }
	plan.condition = rotation_match_condition(f, f.blocks[plan.latch].term.cond, f.blocks[plan.guard].term.cond, !back_true, !entry_true, mut proof, mut plan) or { return false }
	for local in 0 .. f.local_bits.len {
		if !rotation_local_live(f, cfg, plan.follow, local) { continue }
		if local !in skip && local !in leave {
			if local in proof.entry || local in proof.back { return false }
			continue
		}
		if local !in skip || local !in leave { return false }
		expr := rotation_match(f, leave[local], skip[local], false, 0, mut proof, mut plan) or { return false }
		plan.exits << RotationExit{ local: local, expr: expr }
	}
	return rotation_removal_safe(f, &plan)
}
