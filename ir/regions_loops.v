// Copyright (c) 2026 Dimitri Fourny and contributors. SPDX-License-Identifier: MIT
// Port of fd-structure/src/loops.rs. Loop numbers are a preorder; containment
// queries are constant time, and discovery uses union-find instead of copying
// the complete member set every time an outer loop is found.
module ir

pub struct NaturalLoop {
pub mut:
	header         int
	parent         int = -1
	end            int
	depth          int
	first_block    int
	num_own_blocks int
	first_latch    int
	num_latches    int
}

pub struct LoopForest implements IClone {
pub mut:
	loops        []NaturalLoop
	block_loop   []int
	blocks       []int
	latches      []int
	latch_blocks []int
	irreducible  []int
}

struct LoopBackEdge {
	rank   int
	edge   int
	source int
}

struct LoopVisit {
	old    int
	parent int
}

pub fn loop_forest(f &Function, cfg &Cfg) LoopForest {
	mut forest := LoopForest{ block_loop: []int{len: f.blocks.len, init: -1} }
	fill_loop_forest(f, cfg, mut forest)
	return forest
}

fn fill_loop_forest(f &Function, cfg &Cfg, mut out LoopForest) {
	mut back := []LoopBackEdge{}
	for rank, block in cfg.order {
		for edge in region_edges(f, block) {
			target := region_edge_target(f, edge)
			if cfg.rank[target] < 0 || cfg.rank[target] > rank { continue }
			if cfg.dominates(target, block) {
				back << LoopBackEdge{cfg.rank[target], edge, block}
			} else {
				out.irreducible << edge
			}
		}
	}
	if back.len == 0 { return }
	back.sort_with_compare(fn (a &LoopBackEdge, b &LoopBackEdge) int {
		if a.rank != b.rank { return b.rank - a.rank }
		return a.edge - b.edge
	})
	mut headers := []int{}
	mut parents := []int{}
	mut top := []int{}
	mut stack := []int{}
	mut start := 0
	for start < back.len {
		rank := back[start].rank
		mut end := start
		for end < back.len && back[end].rank == rank { end++ }
		header := cfg.order[rank]
		this := headers.len
		headers << header
		parents << -1
		top << this
		stack.clear()
		for i in start .. end { stack << back[i].source }
		for stack.len > 0 {
			block := stack.pop()
			if block == header { continue }
			inner := out.block_loop[block]
			mut from := block
			if inner < 0 {
				out.block_loop[block] = this
			} else {
				root := loop_find_top(mut top, inner)
				if root == this { continue }
				top[root] = this
				parents[root] = this
				from = headers[root]
			}
			for predecessor in cfg.predecessors[from] {
				if cfg.rank[predecessor] >= 0 { stack << predecessor }
			}
		}
		out.block_loop[header] = this
		start = end
	}
	// CSR child lists, with the roots in the extra final list. Temporary loops
	// are numbered from inner to outer, hence reverse order sorts siblings by RPO.
	count := headers.len
	mut cursor := []int{len: count + 2}
	for parent in parents { cursor[if parent < 0 { count + 1 } else { parent + 1 }]++ }
	for i in 0 .. count + 1 { cursor[i + 1] += cursor[i] }
	mut insertion := cursor.clone()
	mut order := []int{len: count}
	for old := count - 1; old >= 0; old-- {
		slot := if parents[old] < 0 { count } else { parents[old] }
		order[insertion[slot]] = old
		insertion[slot]++
	}
	mut new_ids := []int{len: count, init: -1}
	mut work := []LoopVisit{}
	for i := cursor[count + 1] - 1; i >= cursor[count]; i-- { work << LoopVisit{order[i], -1} }
	for work.len > 0 {
		item := work.pop()
		id := out.loops.len
		depth := if item.parent < 0 { 1 } else { out.loops[item.parent].depth + 1 }
		out.loops << NaturalLoop{ header: headers[item.old], parent: item.parent, depth: depth }
		new_ids[item.old] = id
		for i := cursor[item.old + 1] - 1; i >= cursor[item.old]; i-- {
			work << LoopVisit{order[i], id}
		}
	}
	for id := count - 1; id >= 0; id-- {
		mut end := id + 1
		for end < count && out.loops[end].depth > out.loops[id].depth { end = out.loops[end].end }
		out.loops[id].end = end
	}
	for block in cfg.order {
		old := out.block_loop[block]
		if old >= 0 {
			id := new_ids[old]
			out.block_loop[block] = id
			out.loops[id].num_own_blocks++
		}
	}
	mut next := 0
	for id in 0 .. count {
		out.loops[id].first_block = next
		next += out.loops[id].num_own_blocks
	}
	out.blocks = []int{len: next}
	insertion = []int{len: count}
	for id in 0 .. count { insertion[id] = out.loops[id].first_block }
	for block in cfg.order {
		id := out.block_loop[block]
		if id >= 0 {
			out.blocks[insertion[id]] = block
			insertion[id]++
		}
	}
	for edge in back {
		id := out.block_loop[region_edge_target(f, edge.edge)]
		out.loops[id].num_latches++
	}
	next = 0
	for id in 0 .. count {
		out.loops[id].first_latch = next
		insertion[id] = next
		next += out.loops[id].num_latches
	}
	out.latches = []int{len: next}
	out.latch_blocks = []int{len: next}
	for edge in back {
		id := out.block_loop[region_edge_target(f, edge.edge)]
		at := insertion[id]
		out.latches[at] = edge.edge
		out.latch_blocks[at] = edge.source
		insertion[id]++
	}
}

fn loop_find_top(mut top []int, value int) int {
	mut root := value
	for top[root] != root { root = top[root] }
	mut at := value
	for top[at] != root {
		next := top[at]
		top[at] = root
		at = next
	}
	return root
}

pub fn (forest &LoopForest) contains(loop_id int, block int) bool {
	if loop_id < 0 || loop_id >= forest.loops.len || block < 0 || block >= forest.block_loop.len {
		return false
	}
	inner := forest.block_loop[block]
	return inner >= loop_id && inner < forest.loops[loop_id].end
}

pub fn (forest &LoopForest) headed_by(block int) int {
	if block < 0 || block >= forest.block_loop.len { return -1 }
	id := forest.block_loop[block]
	return if id >= 0 && forest.loops[id].header == block { id } else { -1 }
}

pub fn (forest &LoopForest) members(loop_id int) []int {
	if loop_id < 0 || loop_id >= forest.loops.len { return []int{} }
	item := forest.loops[loop_id]
	end := if item.end == forest.loops.len {
		forest.blocks.len
	} else {
		forest.loops[item.end].first_block
	}
	return forest.blocks[item.first_block..end].clone()
}

pub fn (forest &LoopForest) exit_edges(f &Function, loop_id int) []int {
	mut result := []int{}
	for block in forest.members(loop_id) {
		for edge in region_edges(f, block) {
			if !forest.contains(loop_id, region_edge_target(f, edge)) { result << edge }
		}
	}
	return result
}

// The register-form IR has at most two outgoing edges per block. These IDs
// preserve both branch edges even when their destinations are equal.
fn region_edges(f &Function, block int) []int {
	return match f.blocks[block].term.kind {
		.jump { [block * 2] }
		.branch { [block * 2, block * 2 + 1] }
		else { []int{} }
	}
}

fn region_edge_target(f &Function, edge int) int {
	return if edge % 2 == 0 {
		f.blocks[edge / 2].term.target
	} else {
		f.blocks[edge / 2].term.other
	}
}
