// Copyright (c) 2026 Dimitri Fourny and contributors. SPDX-License-Identifier: MIT
// Structured statement printing from fd-emit and fd-structure's transfer model.
module ir

import strings

fn emit_region_transfer(mut out strings.Builder, f &Function, tree &RegionTree, transfer RegionTransfer, scopes &[]int, indent string) {
	if transfer.kind in [.next, .unset, .operand] { return }
	mut nearest_loop := -1
	for i := scopes.len - 1; i >= 0; i-- {
		if tree.nodes[scopes[i]].kind == .loop_node {
			nearest_loop = scopes[i]
			break
		}
	}
	if transfer.kind == .break_node && scopes.len > 0 && transfer.scope == scopes.last() {
		out.writeln('${indent}break;')
	} else if transfer.kind == .continue_node && transfer.scope == nearest_loop {
		out.writeln('${indent}continue;')
	} else {
		out.writeln('${indent}goto loc_${f.blocks[transfer.target].address:x};')
	}
}

fn emit_region_body(mut out strings.Builder, f &Function, tree &RegionTree, first int, inline_value &[]bool, indent string, presentation &Presentation, call_observed &[]bool, mut scopes []int, mut source SourceMap) {
	mut at := first
	for at >= 0 {
		node := tree.nodes[at]
		if node.block >= 0 && tree.labels[node.block] && !node.copy {
			address := f.blocks[node.block].address
			source.write_line(mut out, 'loc_${address:x}:', address)
		}
		match node.kind {
			.block {
				emit_body(mut out, f, node.block, inline_value, indent, presentation, call_observed, mut source)
				if f.blocks[node.block].term.kind == .jump {
					address := f.blocks[node.block].term.address
					emit_source_address(mut out, address, presentation.addresses, indent)
					start := out.len
					emit_region_transfer(mut out, f, tree, tree.transfers[node.block * 2], &scopes, indent)
					source.add(start, out.len, address)
				} else {
					emit_term(mut out, f, node.block, inline_value, indent, presentation, mut source)
				}
			}
			.if_node {
				emit_body(mut out, f, node.block, inline_value, indent, presentation, call_observed, mut source)
				address := f.blocks[node.block].term.address
				emit_source_address(mut out, address, presentation.addresses, indent)
				condition := emit_region_condition(f, tree, node.condition, node.block, inline_value, presentation)
				left, right := region_condition_transfers(tree, node.condition)
				has_left := node.then_body >= 0 || left.kind !in [.next, .unset]
				has_right := node.else_body >= 0 || right.kind !in [.next, .unset]
				if has_left {
					source.write_line(mut out, '${indent}if (${condition}) {', address)
					emit_region_transfer(mut out, f, tree, left, &scopes, indent + '    ')
					emit_region_body(mut out, f, tree, node.then_body, inline_value, indent + '    ', presentation, call_observed, mut scopes, mut source)
					if has_right {
						out.writeln('${indent}} else {')
						emit_region_transfer(mut out, f, tree, right, &scopes, indent + '    ')
						emit_region_body(mut out, f, tree, node.else_body, inline_value, indent + '    ', presentation, call_observed, mut scopes, mut source)
					}
					out.writeln('${indent}}')
				} else if has_right {
					source.write_line(mut out, '${indent}if (!(${condition})) {', address)
					emit_region_transfer(mut out, f, tree, right, &scopes, indent + '    ')
					emit_region_body(mut out, f, tree, node.else_body, inline_value, indent + '    ', presentation, call_observed, mut scopes, mut source)
					out.writeln('${indent}}')
				} else {
					// Retain evaluation of loads in a condition whose two arms coincide.
					source.write_line(mut out, '${indent}(void)(${condition});', address)
				}
			}
			.loop_node {
				info := tree.loops[node.loop_index]
				last := region_last(tree, node.body)
				is_do := info.form == .do_while && last >= 0 && tree.nodes[last].then_body < 0 && tree.nodes[last].else_body < 0
				head_node := tree.nodes[node.body]
				is_while := info.form == .while_loop && head_node.kind == .if_node && head_node.block == info.header && !tree.labels[info.header]
				if is_while {
					condition := emit_region_condition(f, tree, head_node.condition, -1, inline_value, presentation)
					left, _ := region_condition_transfers(tree, head_node.condition)
					test := if left.kind == .break_node && left.scope == at {
						'!(${condition})'
					} else {
						condition.clone()
					}
					source.write_line(mut out, '${indent}while (${test}) {', f.blocks[head_node.block].term.address)
				} else {
					out.writeln(if is_do { '${indent}do {' } else { '${indent}for (;;) {' })
				}
				scopes << at
				if is_while {
					left, _ := region_condition_transfers(tree, head_node.condition)
					body := if left.kind == .break_node && left.scope == at {
						head_node.else_body
					} else {
						head_node.then_body
					}
					emit_region_body(mut out, f, tree, body, inline_value, indent + '    ', presentation, call_observed, mut scopes, mut source)
					emit_region_body(mut out, f, tree, head_node.next, inline_value, indent + '    ', presentation, call_observed, mut scopes, mut source)
					out.writeln('${indent}}')
				} else if is_do {
					// Emit the body before its final test without changing the tree.
					mut prefix := tree.clone()
					if last == node.body {
						prefix.nodes[at].body = -1
					} else {
						mut previous := node.body
						for prefix.nodes[previous].next != last {
							previous = prefix.nodes[previous].next
						}
						prefix.nodes[previous].next = -1
					}
					emit_region_body(mut out, f, &prefix, prefix.nodes[at].body, inline_value, indent + '    ', presentation, call_observed, mut scopes, mut source)
					tail := tree.nodes[last]
					if tree.labels[tail.block] && !tail.copy {
						address := f.blocks[tail.block].address
						source.write_line(mut out, 'loc_${address:x}:', address)
					}
					emit_body(mut out, f, tail.block, inline_value, indent + '    ', presentation, call_observed, mut source)
					condition := emit_region_condition(f, tree, tail.condition, tail.block, inline_value, presentation)
					left, _ := region_condition_transfers(tree, tail.condition)
					test := if left.target == info.header {
						condition.clone()
					} else {
						'!(${condition})'
					}
					source.write_line(mut out, '${indent}} while (${test});', f.blocks[tail.block].term.address)
				} else {
					emit_region_body(mut out, f, tree, node.body, inline_value, indent + '    ', presentation, call_observed, mut scopes, mut source)
					out.writeln('${indent}}')
				}
				scopes.pop()
			}
			.switch_node {
				emit_body(mut out, f, node.block, inline_value, indent, presentation, call_observed, mut source)
				source.write_line(mut out, '${indent}switch (${expression(f, node.switch_value, inline_value, 0, presentation)}) {', f.blocks[node.block].term.address)
				scopes << at
				for i in node.first_case .. node.first_case + node.num_cases {
					for value in tree.cases[i].values {
						label := enum_constant(f, node.switch_value, value, presentation) or { '0x${value:x}ULL' }
						out.writeln('${indent}case ${label}:')
					}
					if tree.cases[i].is_default { out.writeln('${indent}default:') }
					if tree.cases[i].body >= 0 {
						emit_region_body(mut out, f, tree, tree.cases[i].body, inline_value, indent + '    ', presentation, call_observed, mut scopes, mut source)
					} else if tree.cases[i].edges.len > 0 {
						emit_region_transfer(mut out, f, tree, tree.transfers[tree.cases[i].edges[0]], &scopes, indent + '    ')
					}
					if tree.cases[i].falls_through {
						out.writeln('${indent}    /* fall through */')
					} else {
						out.writeln('${indent}    break;')
					}
				}
				scopes.pop()
				out.writeln('${indent}}')
			}
		}
		at = node.next
	}
}

fn emit_region_condition(f &Function, tree &RegionTree, id int, head int, inline_value &[]bool, presentation &Presentation) string {
	node := tree.conditions[id]
	match node.kind {
		.leaf {
			mut parts := []string{}
			if node.block != head {
				for value in f.blocks[node.block].instructions {
					inst := f.insts[value]
					if inst.op == .nop || inline_value[value] { continue }
					raw := instruction_expr(f, value, inline_value, 0, presentation)
					parts << assign_variable(value, &raw, presentation)
				}
			}
			condition := expression(f, f.blocks[node.block].term.cond, inline_value, 0, presentation)
			parts << if node.negated { '!(${condition})' } else { condition.clone() }
			return if parts.len == 1 { parts[0].clone() } else { '(' + parts.join(', ') + ')' }
		}
		.not_node {
			return '!(${emit_region_condition(f, tree, node.left, head, inline_value, presentation)})'
		}
		.and_node {
			return '(${emit_region_condition(f, tree, node.left, head, inline_value, presentation)} && ${emit_region_condition(f, tree, node.right, head, inline_value, presentation)})'
		}
		.or_node {
			return '(${emit_region_condition(f, tree, node.left, head, inline_value, presentation)} || ${emit_region_condition(f, tree, node.right, head, inline_value, presentation)})'
		}
	}
}
