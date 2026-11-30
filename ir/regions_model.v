// Copyright (c) 2026 Dimitri Fourny and contributors. SPDX-License-Identifier: MIT
// Region and transfer model from fd-structure/src/regions.rs. Arena indices
// replace recursive owning nodes; moving the arena never invalidates a child.
module ir

pub enum TreeKind {
	block
	if_node
	loop_node
	switch_node
}

pub enum ConditionKind {
	leaf
	not_node
	and_node
	or_node
}

pub enum TransferKind {
	unset
	next
	break_node
	continue_node
	goto_node
	operand
}

pub enum LoopForm {
	endless
	while_loop
	do_while
}

pub struct RegionOptions {
pub:
	max_depth     int  = 96
	max_blocks    int  = 100000
	short_circuit bool = true
	tail_copies   bool = true
	rotate_loops  bool = true
}

pub struct TreeNode {
pub mut:
	kind         TreeKind
	block        int = -1
	condition    int = -1
	then_body    int = -1
	else_body    int = -1
	body         int = -1
	loop_index   int = -1
	first_case   int
	num_cases    int
	switch_value int = -1
	first_test   int
	num_tests    int
	next         int = -1
	parent       int = -1
	copy         bool
}

pub struct ConditionNode {
pub mut:
	kind    ConditionKind
	block   int = -1
	negated bool
	left    int = -1
	right   int = -1
}

pub struct RegionTransfer {
pub mut:
	kind   TransferKind
	scope  int = -1
	target int = -1
}

pub struct RegionLoop {
pub mut:
	node            int = -1
	header          int = -1
	continue_target int = -1
	step            int = -1
	forest_loop     int = -1
	form            LoopForm
}

pub struct RegionCase implements IClone {
pub mut:
	values        []u64
	edges         []int
	body          int = -1
	target        int = -1
	is_default    bool
	falls_through bool
}

pub struct SwitchTest {
pub:
	block     int
	selector  int
	value     u64
	case_edge int
	next_edge int
}

pub struct RegionTree implements IClone {
pub mut:
	nodes           []TreeNode
	conditions      []ConditionNode
	cases           []RegionCase
	switch_tests    []SwitchTest
	loops           []RegionLoop
	transfers       []RegionTransfer
	labels          []bool
	block_node      []int
	condition_owner []int
	root            int = -1
	unreachable     int = -1
	flat            bool
	max_depth       int
}

pub struct RegionMetrics {
pub mut:
	blocks             int
	ifs                int
	loops              int
	switches           int
	gotos              int
	breaks             int
	continues          int
	condition_operands int
	tail_copies        int
	depth              int
}

pub fn (tree &RegionTree) entry(node int) int {
	mut at := node
	for _ in 0 .. tree.nodes.len + 1 {
		if at < 0 || at >= tree.nodes.len { return -1 }
		if tree.nodes[at].kind != .loop_node { return tree.nodes[at].block }
		at = tree.nodes[at].body
	}
	return -1
}

pub fn (tree &RegionTree) metrics() RegionMetrics {
	mut result := RegionMetrics{}
	for node in tree.nodes {
		match node.kind {
			.block { result.blocks++ }
			.if_node {
				result.blocks++
				result.ifs++
			}
			.loop_node { result.loops++ }
			.switch_node {
				result.blocks++
				result.switches++
			}
		}
		if node.copy { result.tail_copies++ }
		mut depth := 0
		mut parent := node.parent
		for parent >= 0 && depth <= tree.nodes.len {
			depth++
			parent = tree.nodes[parent].parent
		}
		if depth > result.depth { result.depth = depth }
	}
	for transfer in tree.transfers {
		match transfer.kind {
			.goto_node { result.gotos++ }
			.break_node { result.breaks++ }
			.continue_node { result.continues++ }
			.operand { result.condition_operands++ }
			else {}
		}
	}
	return result
}

struct ConditionState {
mut:
	condition   int = -1
	left        int = -1
	right       int = -1
	left_count  int = 1
	right_count int = 1
	depth       int = 1
}

struct RegionBuild {
mut:
	claimed         []bool
	conditions      []ConditionState
	pure_conditions []bool
	postdom         []int
	loop_follows    []int
	copyable        []bool
	copy_cost       []int
	copy_budget     int
	edge_counts     []int
}

fn (mut tree RegionTree) append_node(node TreeNode) int {
	id := tree.nodes.len
	tree.nodes << node
	if node.block >= 0 && tree.block_node[node.block] < 0 { tree.block_node[node.block] = id }
	return id
}

fn (mut tree RegionTree) append_condition(node ConditionNode) int {
	id := tree.conditions.len
	tree.conditions << node
	return id
}

fn (mut tree RegionTree) negate_condition(id int) int {
	item := tree.conditions[id]
	if item.kind == .not_node { return item.left }
	if item.kind == .leaf {
		return tree.append_condition(ConditionNode{ ...item, negated: !item.negated })
	}
	return tree.append_condition(ConditionNode{ kind: .not_node, left: id })
}
