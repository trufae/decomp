// SPDX-License-Identifier: MIT
module ir

pub enum RegionKind {
	plain
	diamond
	conditional_return
	while_loop
	do_while
	self_loop
	infinite_loop
}

// A compact region records only transformations whose complete edges are known.
// Children are absorbed only when the head is their sole predecessor. All other
// control flow retains labels/gotos, including irreducible and unresolved flow.
pub struct Region {
pub:
	kind   RegionKind
	head   int
	first  int = -1
	second int = -1
	exit   int = -1
	invert bool
}

pub fn structure(f &Function) []Region {
	cfg := control_flow(f)
	mut emitted := []bool{len: f.blocks.len}
	mut regions := []Region{}
	for head in 0 .. f.blocks.len {
		if emitted[head] || cfg.rank[head] < 0 { continue }
		emitted[head] = true
		term := f.blocks[head].term
		if term.kind == .jump && term.target == head {
			regions << Region{ kind: .infinite_loop, head: head }
			continue
		}
		if term.kind == .branch && (term.target == head || term.other == head) && term.target != term.other {
			regions << Region{
				kind:   .self_loop
				head:   head
				exit:   if term.target == head {
					term.other
				} else {
					term.target
				}
				invert: term.other == head
			}
			continue
		}
		if term.kind == .branch && term.target != term.other {
			mut body := -1
			mut exit_block := -1
			mut invert := false
			for successor in [term.target, term.other] {
				if !emitted[successor] && cfg.predecessors[successor].len == 1 && f.blocks[successor].term.kind == .jump && f.blocks[successor].term.target == head {
					body = successor
					exit_block = if successor == term.target { term.other } else { term.target }
					invert = successor == term.other
					break
				}
			}
			if body >= 0 {
				emitted[body] = true
				regions << Region{ kind: .while_loop, head: head, first: body, exit: exit_block, invert: invert }
				continue
			}
			left := term.target
			right := term.other
			left_term := f.blocks[left].term
			right_term := f.blocks[right].term
			left_available := !emitted[left] && cfg.predecessors[left].len == 1
			right_available := !emitted[right] && cfg.predecessors[right].len == 1
			common_join := left_term.kind == .jump && right_term.kind == .jump && left_term.target == right_term.target
			both_return := left_term.kind == .ret && right_term.kind == .ret
			if left_available && right_available && (common_join || both_return) {
				emitted[left] = true
				emitted[right] = true
				regions << Region{
					kind:   .diamond
					head:   head
					first:  left
					second: right
					exit:   if common_join {
						left_term.target
					} else {
						-1
					}
				}
				continue
			}
			if left_available && left_term.kind == .ret {
				emitted[left] = true
				regions << Region{ kind: .conditional_return, head: head, first: left, exit: right }
				continue
			}
			if right_available && right_term.kind == .ret {
				emitted[right] = true
				regions << Region{ kind: .conditional_return, head: head, first: right, exit: left, invert: true }
				continue
			}
		}
		if term.kind == .jump && !emitted[term.target] && cfg.predecessors[term.target].len == 1 {
			tail := term.target
			tail_term := f.blocks[tail].term
			if tail_term.kind == .branch && tail_term.target != tail_term.other && (tail_term.target == head || tail_term.other == head) {
				emitted[tail] = true
				regions << Region{
					kind:   .do_while
					head:   head
					first:  tail
					exit:   if tail_term.target == head {
						tail_term.other
					} else {
						tail_term.target
					}
					invert: tail_term.other == head
				}
				continue
			}
		}
		regions << Region{ kind: .plain, head: head }
	}
	return regions
}
