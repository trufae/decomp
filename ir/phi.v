// SPDX-License-Identifier: MIT
// fd-opt/params.rs: redundant parameter SCCs, including irreducible cycles.
module ir

struct PhiSearchFrame {
mut:
	node int
	next int
}

pub fn simplify_phis(mut f Function) bool {
	mut nodes := []int{}
	for id, inst in f.insts { if inst.op == .phi { nodes << id } }
	if nodes.len == 0 { return false }
	return collapse_phi_group(mut f, &nodes, 0)
}

fn collapse_phi_group(mut f Function, nodes &[]int, depth int) bool {
	components := phi_components(&f, nodes)
	mut changed := false
	for component in components {
		mut member := map[int]bool{}
		for id in component { member[id] = true }
		mut outside := -1
		mut several := false
		mut inner := []int{}
		for id in component {
			mut inside_only := true
			for input in f.phis[int(f.insts[id].imm)].inputs {
				value := f.resolve_value(input.value)
				if value in member { continue }
				inside_only = false
				if outside < 0 {
					outside = value
				} else if outside != value {
					several = true
				}
			}
			if inside_only { inner << id }
		}
		if outside < 0 { continue }
		if !several {
			for id in component { f.insts[id] = as_copy(f.insts[id], outside) }
			changed = true
		} else if component.len > 1 && inner.len > 0 && depth < 8 {
			changed = collapse_phi_group(mut f, &inner, depth + 1) || changed
		}
	}
	return changed
}

// Iterative Tarjan, with operand components emitted before their users.
fn phi_components(f &Function, nodes &[]int) [][]int {
	mut allowed := map[int]bool{}
	for node in *nodes { if f.insts[node].op == .phi { allowed[node] = true } }
	mut index := []int{len: f.insts.len, init: -1}
	mut low := []int{len: f.insts.len}
	mut on_stack := []bool{len: f.insts.len}
	mut stack := []int{}
	mut frames := []PhiSearchFrame{}
	mut result := [][]int{}
	mut counter := 0
	for root in *nodes {
		if root !in allowed || index[root] >= 0 { continue }
		index[root] = counter
		low[root] = counter
		counter++
		stack << root
		on_stack[root] = true
		frames << PhiSearchFrame{ node: root }
		for frames.len > 0 {
			last := frames.len - 1
			node := frames[last].node
			inputs := &f.phis[int(f.insts[node].imm)].inputs
			if frames[last].next < inputs.len {
				value := f.resolve_value((*inputs)[frames[last].next].value)
				frames[last].next++
				if value !in allowed { continue }
				if index[value] < 0 {
					index[value] = counter
					low[value] = counter
					counter++
					stack << value
					on_stack[value] = true
					frames << PhiSearchFrame{ node: value }
				} else if on_stack[value] && index[value] < low[node] {
					low[node] = index[value]
				}
				continue
			}
			frames.pop()
			if frames.len > 0 {
				parent := frames.last().node
				if low[node] < low[parent] { low[parent] = low[node] }
			}
			if low[node] == index[node] {
				mut component := []int{}
				for stack.len > 0 {
					member := stack.pop()
					on_stack[member] = false
					component << member
					if member == node { break }
				}
				result << component
			}
		}
	}
	return result
}
