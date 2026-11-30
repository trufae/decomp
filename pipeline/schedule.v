// Copyright (c) 2026 Dimitri Fourny and contributors. SPDX-License-Identifier: MIT
// fd-pipeline/src/schedule.rs. Non-recursive Tarjan components separate normal
// recursion from tail-call cycles, with deterministic dependencies-first units.
module pipeline

import discover

pub struct ScheduleEdge {
pub:
	target int
	tail   bool
}

pub struct Schedule implements IClone {
pub mut:
	edges        [][]ScheduleEdge
	component_of []int
	components   [][]int
	cyclic       []bool
	unit_of      []int
	units        [][]int
	tail_cycle   []bool
	dependencies []int
	dependents   [][]int
}

pub fn schedule_all(program &discover.Program) Schedule {
	return schedule_build(program, &[]int{}, true)
}

pub fn schedule_closure(program &discover.Program, roots &[]int) Schedule {
	return schedule_build(program, roots, false)
}

fn schedule_build(program &discover.Program, roots &[]int, all bool) Schedule {
	mut result := Schedule{}
	fill_schedule(program, roots, all, mut result)
	return result
}

fn fill_schedule(program &discover.Program, roots &[]int, all bool, mut schedule Schedule) {
	n := program.functions.len
	mut by_address := map[u64]int{}
	for i, f in program.functions { by_address[f.address] = i }
	schedule.edges = [][]ScheduleEdge{len: n}
	for i, f in program.functions {
		for call in f.calls {
			if target := by_address[call.target] {
				edge := ScheduleEdge{target, call.tail}
				if edge !in schedule.edges[i] { schedule.edges[i] << edge }
			}
		}
		for block in f.blocks {
			for edge in block.edges {
				if target := by_address[edge.target] {
					if target == i { continue }
					call := ScheduleEdge{target, true}
					if call !in schedule.edges[i] { schedule.edges[i] << call }
				}
			}
		}
		schedule.edges[i].sort_with_compare(fn (a &ScheduleEdge, b &ScheduleEdge) int {
			if a.target != b.target { return a.target - b.target }
			return int(a.tail) - int(b.tail)
		})
	}
	mut included := []bool{len: n, init: all}
	mut pending := []int{}
	for root in *roots {
		if root >= 0 && root < n && !included[root] {
			included[root] = true
			pending << root
		}
	}
	for pending.len > 0 {
		function := pending.pop()
		for edge in schedule.edges[function] {
			if !included[edge.target] {
				included[edge.target] = true
				pending << edge.target
			}
		}
	}
	schedule.component_of = schedule_tarjan(&schedule.edges, &included, &[]int{}, false)
	schedule.unit_of = schedule_tarjan(&schedule.edges, &included, &schedule.component_of, true)
	schedule.components = schedule_groups(&schedule.component_of)
	schedule.units = schedule_groups(&schedule.unit_of)
	schedule.cyclic = []bool{len: schedule.components.len}
	schedule.tail_cycle = []bool{len: schedule.units.len}
	schedule.dependencies = []int{len: schedule.units.len}
	schedule.dependents = [][]int{len: schedule.units.len}
	for c in 0 .. schedule.components.len { schedule.cyclic[c] = schedule.components[c].len > 1 }
	for u in 0 .. schedule.units.len { schedule.tail_cycle[u] = schedule.units[u].len > 1 }
	for f in 0 .. n {
		unit := schedule.unit_of[f]
		if unit < 0 { continue }
		for edge in schedule.edges[f] {
			callee := edge.target
			if schedule.component_of[f] == schedule.component_of[callee] {
				schedule.cyclic[schedule.component_of[f]] = true
			}
			if !edge.tail && schedule.component_of[f] == schedule.component_of[callee] { continue }
			other := schedule.unit_of[callee]
			if unit == other {
				schedule.tail_cycle[unit] = true
			} else if unit !in schedule.dependents[other] {
				schedule.dependents[other] << unit
				schedule.dependencies[unit]++
			}
		}
	}
	for u in 0 .. schedule.dependents.len { schedule.dependents[u].sort() }
}

fn schedule_groups(group_of &[]int) [][]int {
	mut count := 0
	for group in *group_of { if group >= count { count = group + 1 } }
	mut groups := [][]int{len: count}
	for function, group in *group_of { if group >= 0 { groups[group] << function } }
	return groups
}

fn schedule_tarjan(edges &[][]ScheduleEdge, included &[]bool, components &[]int, units bool) []int {
	n := included.len
	mut dfs_index := []int{len: n, init: -1}
	mut low := []int{len: n}
	mut on_stack := []bool{len: n}
	mut group := []int{len: n, init: -1}
	mut stack := []int{}
	mut frames := []int{}
	mut positions := []int{len: n}
	mut next_index := 0
	mut next_group := 0
	for root in 0 .. n {
		if !included[root] || dfs_index[root] >= 0 { continue }
		frames << root
		dfs_index[root] = next_index
		low[root] = next_index
		next_index++
		stack << root
		on_stack[root] = true
		for frames.len > 0 {
			v := frames.last()
			if positions[v] < edges[v].len {
				edge := edges[v][positions[v]]
				positions[v]++
				w := edge.target
				if !included[w] || (units && !edge.tail && components[v] == components[w]) {
					continue
				}
				if dfs_index[w] < 0 {
					dfs_index[w] = next_index
					low[w] = next_index
					next_index++
					stack << w
					on_stack[w] = true
					frames << w
				} else if on_stack[w] && dfs_index[w] < low[v] {
					low[v] = dfs_index[w]
				}
				continue
			}
			frames.pop()
			if frames.len > 0 {
				parent := frames.last()
				if low[v] < low[parent] { low[parent] = low[v] }
			}
			if low[v] == dfs_index[v] {
				for stack.len > 0 {
					w := stack.pop()
					on_stack[w] = false
					group[w] = next_group
					if w == v { break }
				}
				next_group++
			}
		}
	}
	return group
}

pub fn (schedule &Schedule) batches() [][]int {
	mut waiting := schedule.dependencies.clone()
	mut ready := []int{}
	for unit, count in waiting { if count == 0 { ready << unit } }
	mut result := [][]int{}
	mut done := 0
	for ready.len > 0 {
		ready.sort()
		mut next := []int{}
		for unit in ready {
			done++
			for dependent in schedule.dependents[unit] {
				waiting[dependent]--
				if waiting[dependent] == 0 { next << dependent }
			}
		}
		result << ready.clone()
		ready = next.clone()
	}
	assert done == schedule.units.len, 'unit dependency graph is cyclic'
	return result
}

pub fn (schedule &Schedule) critical_path(costs &[]u64) u64 {
	mut start := []u64{len: schedule.units.len}
	mut longest := u64(0)
	for unit in 0 .. schedule.units.len {
		cost := if unit < costs.len { costs[unit] } else { u64(0) }
		end := if cost > ~u64(0) - start[unit] { ~u64(0) } else { start[unit] + cost }
		if end > longest { longest = end }
		for dependent in schedule.dependents[unit] {
			if end > start[dependent] { start[dependent] = end }
		}
	}
	return longest
}
