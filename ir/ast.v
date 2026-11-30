// Copyright (c) 2026 Dimitri Fourny and contributors. SPDX-License-Identifier: MIT
// Statement lowering and checking from fd-emit/{ast,lower,check}. The region
// tree is retained for printing; its executable statement tape is independently
// lowered, so the interpreter follows structured statements, not IR block edges.
module ir

pub enum StatementKind {
	evaluate
	branch
	jump
	return_value
	terminal
}

pub struct Statement {
pub mut:
	kind   StatementKind
	value  int = -1
	target int = -1
	other  int = -1
	block  int = -1
}

pub struct AstProgram implements IClone {
pub mut:
	function   Function
	regions    RegionTree
	statements []Statement
	labels     []int
	rotations  RotationStats
}

struct AstScope {
	node           int
	break_label    int
	continue_label int = -1
}

pub fn lower_ast(f &Function) !AstProgram {
	return lower_ast_with(f, &RegionOptions{})
}

pub fn lower_ast_with(f &Function, options &RegionOptions) !AstProgram {
	normalized := unthread(f)!
	return lower_plain_ast_with(&normalized, options)
}

// The caller provides an IR without phis. lower_ast additionally performs SSA
// destruction before this stage; keeping this entry point makes lowering tests
// independent of SSA construction and optimization.
pub fn lower_plain_ast(f &Function) !AstProgram {
	return lower_plain_ast_with(f, &RegionOptions{})
}

pub fn lower_plain_ast_with(f &Function, options &RegionOptions) !AstProgram {
	verify(f)!
	for inst in f.insts {
		if inst.op == .phi { return error('statement lowering requires phi destruction') }
	}
	mut lowered := f.clone()
	rotations := if options.rotate_loops {
		rotate_guarded_loops(mut lowered)
	} else {
		RotationStats{}
	}
	structured := regions_with(&lowered, options)!
	count := lowered.blocks.len
	mut ast := AstProgram{ function: lowered, regions: structured, labels: []int{len: count, init: -1}, rotations: rotations }
	fill_statement_ast(mut ast)!
	return ast
}

fn fill_statement_ast(mut ast AstProgram) ! {
	mut scopes := []AstScope{}
	lower_statement_body(ast.regions.root, mut scopes, mut ast)!
	lower_statement_body(ast.regions.unreachable, mut scopes, mut ast)!
	// A label after a returning arm can be referenced by an unreachable jump.
	// Keep it a valid checked destination without treating fallthrough as return.
	ast.statements << Statement{ kind: .terminal }
	for i in 0 .. ast.statements.len {
		if ast.statements[i].kind !in [.jump, .branch] { continue }
		label := ast.statements[i].target
		if label < 0 || label >= ast.labels.len || ast.labels[label] < 0 {
			return error('unbound statement target ${label}')
		}
		ast.statements[i].target = ast.labels[label]
		if ast.statements[i].kind == .branch {
			other := ast.statements[i].other
			if other < 0 || other >= ast.labels.len || ast.labels[other] < 0 {
				return error('unbound statement branch')
			}
			ast.statements[i].other = ast.labels[other]
		}
	}
	check_ast(ast)!
}

fn (mut ast AstProgram) new_label() int {
	label := ast.labels.len
	ast.labels << -1
	return label
}

fn (mut ast AstProgram) bind_label(label int) {
	if ast.labels[label] < 0 { ast.labels[label] = ast.statements.len }
}

fn lower_statement_instructions(block int, copied bool, mut ast AstProgram) {
	if !copied { ast.bind_label(block) }
	for id in ast.function.blocks[block].instructions {
		if ast.function.insts[id].op != .nop {
			ast.statements << Statement{ kind: .evaluate, value: id, block: block }
		}
	}
}

fn lower_statement_transfer(transfer RegionTransfer, scopes &[]AstScope, mut ast AstProgram) ! {
	if transfer.kind in [.next, .unset, .operand] { return }
	mut label := transfer.target
	if transfer.kind in [.break_node, .continue_node] {
		mut found := false
		for scope in *scopes {
			if scope.node != transfer.scope { continue }
			label = if transfer.kind == .break_node {
				scope.break_label
			} else {
				scope.continue_label
			}
			found = label >= 0
		}
		if !found { return error('AST transfer refers to absent scope') }
	}
	ast.statements << Statement{ kind: .jump, target: label }
}

fn lower_statement_condition(id int, head int, yes int, no int, copied bool, mut ast AstProgram) {
	condition := ast.regions.conditions[id]
	match condition.kind {
		.leaf {
			if condition.block != head {
				lower_statement_instructions(condition.block, copied, mut ast)
			}
			ast.statements << Statement{
				kind:   .branch
				value:  ast.function.blocks[condition.block].term.cond
				target: if condition.negated {
					no
				} else {
					yes
				}
				other:  if condition.negated { yes } else { no }
				block:  condition.block
			}
		}
		.not_node { lower_statement_condition(condition.left, head, no, yes, copied, mut ast) }
		.and_node {
			next := ast.new_label()
			lower_statement_condition(condition.left, head, next, no, copied, mut ast)
			ast.bind_label(next)
			lower_statement_condition(condition.right, head, yes, no, copied, mut ast)
		}
		.or_node {
			next := ast.new_label()
			lower_statement_condition(condition.left, head, yes, next, copied, mut ast)
			ast.bind_label(next)
			lower_statement_condition(condition.right, head, yes, no, copied, mut ast)
		}
	}
}

fn lower_statement_body(first int, mut scopes []AstScope, mut ast AstProgram) ! {
	mut at := first
	for at >= 0 {
		node := ast.regions.nodes[at]
		match node.kind {
			.block {
				lower_statement_instructions(node.block, node.copy, mut ast)
				term := ast.function.blocks[node.block].term
				if term.kind == .jump {
					transfer := ast.regions.transfers[node.block * 2]
					lower_statement_transfer(transfer, &scopes, mut ast)!
				} else if term.kind == .ret {
					ast.statements << Statement{ kind: .return_value, value: term.value, block: node.block }
				} else {
					ast.statements << Statement{ kind: .terminal, block: node.block }
				}
			}
			.if_node {
				lower_statement_instructions(node.block, node.copy, mut ast)
				yes := ast.new_label()
				no := ast.new_label()
				after := ast.new_label()
				lower_statement_condition(node.condition, node.block, yes, no, node.copy, mut ast)
				left, right := region_condition_transfers(&ast.regions, node.condition)
				ast.bind_label(yes)
				lower_statement_transfer(left, &scopes, mut ast)!
				lower_statement_body(node.then_body, mut scopes, mut ast)!
				ast.statements << Statement{ kind: .jump, target: after }
				ast.bind_label(no)
				lower_statement_transfer(right, &scopes, mut ast)!
				lower_statement_body(node.else_body, mut scopes, mut ast)!
				ast.bind_label(after)
			}
			.loop_node {
				start := ast.new_label()
				after := ast.new_label()
				ast.bind_label(start)
				scopes << AstScope{ node: at, break_label: after, continue_label: start }
				lower_statement_body(node.body, mut scopes, mut ast)!
				ast.statements << Statement{ kind: .jump, target: start }
				scopes.pop()
				ast.bind_label(after)
			}
			.switch_node {
				after := ast.new_label()
				mut case_labels := []int{len: node.num_cases}
				for i in 0 .. node.num_cases { case_labels[i] = ast.new_label() }
				for i in node.first_test .. node.first_test + node.num_tests {
					test := ast.regions.switch_tests[i]
					lower_statement_instructions(test.block, false, mut ast)
					mut taken := -1
					mut default_label := -1
					for c in 0 .. node.num_cases {
						if test.case_edge in ast.regions.cases[node.first_case + c].edges {
							taken = case_labels[c]
						}
						if ast.regions.cases[node.first_case + c].is_default {
							default_label = case_labels[c]
						}
					}
					next := if i + 1 < node.first_test + node.num_tests {
						ast.new_label()
					} else {
						default_label
					}
					ast.statements << Statement{
						kind:   .branch
						value:  ast.function.blocks[test.block].term.cond
						target: if test.case_edge % 2 == 0 {
							taken
						} else {
							next
						}
						other:  if test.case_edge % 2 == 0 { next } else { taken }
						block:  test.block
					}
					if i + 1 < node.first_test + node.num_tests { ast.bind_label(next) }
				}
				scopes << AstScope{ node: at, break_label: after }
				for c in 0 .. node.num_cases {
					ast.bind_label(case_labels[c])
					index := node.first_case + c
					body := ast.regions.cases[index].body
					if body >= 0 {
						lower_statement_body(body, mut scopes, mut ast)!
					} else {
						transfer := ast.regions.transfers[ast.regions.cases[index].edges[0]]
						lower_statement_transfer(transfer, &scopes, mut ast)!
					}
					if !ast.regions.cases[index].falls_through {
						ast.statements << Statement{ kind: .jump, target: after }
					}
				}
				scopes.pop()
				ast.bind_label(after)
			}
		}
		at = node.next
	}
}

pub fn check_ast(ast &AstProgram) ! {
	verify(&ast.function)!
	verify_regions(&ast.function, &ast.regions)!
	if ast.statements.len == 0 { return error('empty statement program') }
	for i, statement in ast.statements {
		if statement.kind in [.jump, .branch] {
			if statement.target < 0 || statement.target >= ast.statements.len {
				return error('statement ${i}: invalid jump target')
			}
			if statement.kind == .branch && (statement.other < 0 || statement.other >= ast.statements.len) {
				return error('statement ${i}: invalid alternate target')
			}
		}
		if statement.kind in [.evaluate, .branch] || (statement.kind == .return_value && statement.value >= 0) {
			if statement.value < 0 || statement.value >= ast.function.insts.len {
				return error('statement ${i}: invalid value')
			}
		}
		if statement.kind == .branch && ast.function.insts[statement.value].bits != 1 {
			return error('statement ${i}: non-boolean condition')
		}
	}
	check_assigned(ast, true)!
}
