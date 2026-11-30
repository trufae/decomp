// Copyright (c) 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
// fd-names/itanium.rs: bounded node arena, substitutions and declarator grammar.
module metadata

enum ItKind {
	empty
	text
	source
	std
	nested
	template
	abi_tag
	ctor
	dtor
	operator
	conversion
	literal_operator
	vendor_operator
	lambda
	unnamed
	binding
	local
	default_arg
	string_literal
	function
	special
	clone_suffix
	qualified
	vendor
	pointer
	lref
	rref
	postfixed
	function_type
	array
	ptr_mem
	vector
	elaborated
	pack_expansion
	pack
	tparam
	forward
	decltype
	literal
	bool_
	unary
	postfix
	binary
	cond
	call
	cast
	named_cast
	of_operand
	member
	index
	param
	sizeof_pack
	expand_expr
	init_list
	throw_
	noexcept
	global
	fold
}

struct ItNode implements IClone {
	kind   ItKind
	a      int = -1
	b      int = -1
	c      int = -1
	text   string
	number int
	cv     int
	ref_q  int
	flag   bool
	items  []int
}

struct ItNameState {
mut:
	template bool
	special  bool
	cv       int
	ref_q    int
}

struct ItParser {
	input string
mut:
	pos            int
	depth          int
	nodes          []ItNode
	subs           []int
	params         []int
	forward        []int
	permit_forward bool
}

fn (p &ItParser) peek() u8 { return if p.pos < p.input.len { p.input[p.pos] } else { u8(0) } }

fn (p &ItParser) at(offset int) u8 {
	return if p.pos + offset < p.input.len { p.input[p.pos + offset] } else { u8(0) }
}

fn (mut p ItParser) eat(byte u8) bool {
	if p.peek() != byte { return false }
	p.pos++
	return true
}

fn (mut p ItParser) eat_text(text string) bool {
	if !p.input[p.pos..].starts_with(text) { return false }
	p.pos += text.len
	return true
}

fn (mut p ItParser) expect(byte u8) ! {
	if !p.eat(byte) { return error('expected ${byte.ascii_str()} at byte ${p.pos}') }
}

fn (mut p ItParser) enter() ! {
	p.depth++
	if p.depth > 160 { return error('Itanium recursion limit') }
}

fn (mut p ItParser) make(node ItNode) !int {
	if p.nodes.len >= 32768 { return error('Itanium node limit') }
	index := p.nodes.len
	p.nodes << node
	return index
}

fn (p &ItParser) kind(id int) ItKind {
	return if id >= 0 && id < p.nodes.len { p.nodes[id].kind } else { ItKind.empty }
}

fn (mut p ItParser) number() !int {
	start := p.pos
	mut value := 0
	for p.peek().is_digit() {
		if p.pos - start >= 9 { return error('number limit') }
		value = value * 10 + int(p.peek() - `0`)
		p.pos++
	}
	if p.pos == start { return error('expected number') }
	return value
}

fn (mut p ItParser) number_text() !(string, bool) {
	negative := p.eat(`n`)
	start := p.pos
	for p.peek().is_digit() { p.pos++ }
	if p.pos == start { return error('expected number') }
	return p.input[start..p.pos].clone(), negative
}

fn (mut p ItParser) seq_id() !int {
	if p.eat(`_`) { return 0 }
	mut value := 0
	start := p.pos
	for {
		c := p.peek()
		digit := if c.is_digit() {
			int(c - `0`)
		} else if c >= `A` && c <= `Z` {
			int(c - `A`) + 10
		} else {
			break
		}
		if p.pos - start >= 6 || value > (2147483646 - digit) / 36 {
			return error('sequence number limit')
		}
		value = value * 36 + digit
		p.pos++
	}
	if p.pos == start { return error('expected sequence') }
	p.expect(`_`)!
	return value + 1
}

fn (mut p ItParser) discriminator() {
	if p.peek() != `_` { return }
	if p.at(1).is_digit() {
		p.pos += 2
	} else if p.at(1) == `_` {
		saved := p.pos
		p.pos += 2
		_ = p.number() or {
			p.pos = saved
			return
		}
		if !p.eat(`_`) { p.pos = saved }
	}
}

fn (mut p ItParser) source_text() !string {
	length := p.number()!
	start := p.pos
	if length < 1 || length > p.input.len - start { return error('invalid source name length') }
	p.pos += length
	return p.input[start..p.pos].clone()
}

fn (mut p ItParser) source_name() !int {
	text := p.source_text()!
	if text.len >= 10 && text.starts_with('_GLOBAL_') && text[8] in [`.`, `_`, `$`] && text[9] == `N` {
		return p.make(ItNode{ kind: .text, text: '(anonymous namespace)' })
	}
	return p.make(ItNode{ kind: .source, text: text })
}

fn (mut p ItParser) component(prefix int, name int) !int {
	return if prefix < 0 { name } else { p.make(ItNode{ kind: .nested, a: prefix, b: name })! }
}

fn (mut p ItParser) qualifiers() int {
	mut cv := 0
	if p.eat(`r`) { cv |= 4 }
	if p.eat(`V`) { cv |= 2 }
	if p.eat(`K`) { cv |= 1 }
	return cv
}

fn (mut p ItParser) substitute() !int {
	p.expect(`S`)!
	if p.peek() in [`a`, `b`, `s`, `i`, `o`, `d`] {
		code := p.peek()
		p.pos++
		return p.make(ItNode{ kind: .std, number: int(code) })
	}
	index := p.seq_id()!
	if index >= p.subs.len { return error('substitution out of range') }
	return p.subs[index]
}

fn (mut p ItParser) template_param() !int {
	p.expect(`T`)!
	index := if p.eat(`_`) {
		0
	} else {
		n := p.number()! + 1
		p.expect(`_`)!
		n
	}
	parsed := if index < p.params.len {
		p.params[index]
	} else if p.permit_forward {
		id := p.make(ItNode{ kind: .forward, number: index })!
		p.forward << id
		id
	} else {
		-1
	}
	return p.make(ItNode{ kind: .tparam, number: index, a: parsed })
}

enum ItArity {
	binary
	prefix
	increment
	index
	cond
	named_cast
	of_type
	of_expr
	call
	member
	new_
	delete
	name_only
}

struct ItOperator {
	code  string
	text  string
	ident string
	arity ItArity
}

fn it_operator(code &string) ?int {
	for index, op in it_operators { if op.code == *code { return index } }
	return none
}

const it_operators = [
	ItOperator{'aa', '&&', 'land', .binary},
	ItOperator{'ad', '&', 'addr', .prefix},
	ItOperator{'an', '&', 'and', .binary},
	ItOperator{'aN', '&=', 'and_assign', .binary},
	ItOperator{'aS', '=', 'assign', .binary},
	ItOperator{'at', 'alignof ', 'alignof', .of_type},
	ItOperator{'aw', 'co_await', 'co_await', .prefix},
	ItOperator{'az', 'alignof ', 'alignof', .of_expr},
	ItOperator{'cc', 'const_cast', 'const_cast', .named_cast},
	ItOperator{'cl', '()', 'call', .call},
	ItOperator{'cm', ',', 'comma', .binary},
	ItOperator{'co', '~', 'compl', .prefix},
	ItOperator{'da', 'delete[]', 'delete_array', .delete},
	ItOperator{'dc', 'dynamic_cast', 'dynamic_cast', .named_cast},
	ItOperator{'de', '*', 'deref', .prefix},
	ItOperator{'dl', 'delete', 'delete', .delete},
	ItOperator{'ds', '.*', 'dot_star', .binary},
	ItOperator{'dt', '.', 'dot', .member},
	ItOperator{'dv', '/', 'div', .binary},
	ItOperator{'dV', '/=', 'div_assign', .binary},
	ItOperator{'eo', '^', 'xor', .binary},
	ItOperator{'eO', '^=', 'xor_assign', .binary},
	ItOperator{'eq', '==', 'eq', .binary},
	ItOperator{'ge', '>=', 'ge', .binary},
	ItOperator{'gs', '::', 'global', .name_only},
	ItOperator{'gt', '>', 'gt', .binary},
	ItOperator{'ix', '[]', 'index', .index},
	ItOperator{'le', '<=', 'le', .binary},
	ItOperator{'ls', '<<', 'shl', .binary},
	ItOperator{'lS', '<<=', 'shl_assign', .binary},
	ItOperator{'lt', '<', 'lt', .binary},
	ItOperator{'mi', '-', 'sub', .binary},
	ItOperator{'mI', '-=', 'sub_assign', .binary},
	ItOperator{'ml', '*', 'mul', .binary},
	ItOperator{'mL', '*=', 'mul_assign', .binary},
	ItOperator{'mm', '--', 'dec', .increment},
	ItOperator{'na', 'new[]', 'new_array', .new_},
	ItOperator{'ne', '!=', 'ne', .binary},
	ItOperator{'ng', '-', 'neg', .prefix},
	ItOperator{'nt', '!', 'not', .prefix},
	ItOperator{'nw', 'new', 'new', .new_},
	ItOperator{'oo', '||', 'lor', .binary},
	ItOperator{'or', '|', 'or', .binary},
	ItOperator{'oR', '|=', 'or_assign', .binary},
	ItOperator{'pl', '+', 'add', .binary},
	ItOperator{'pL', '+=', 'add_assign', .binary},
	ItOperator{'pm', '->*', 'arrow_star', .binary},
	ItOperator{'pp', '++', 'inc', .increment},
	ItOperator{'ps', '+', 'pos', .prefix},
	ItOperator{'pt', '->', 'arrow', .member},
	ItOperator{'qu', '?', 'cond', .cond},
	ItOperator{'rc', 'reinterpret_cast', 'reinterpret_cast', .named_cast},
	ItOperator{'rm', '%', 'mod', .binary},
	ItOperator{'rM', '%=', 'mod_assign', .binary},
	ItOperator{'rs', '>>', 'shr', .binary},
	ItOperator{'rS', '>>=', 'shr_assign', .binary},
	ItOperator{'sc', 'static_cast', 'static_cast', .named_cast},
	ItOperator{'ss', '<=>', 'cmp', .binary},
	ItOperator{'st', 'sizeof ', 'sizeof', .of_type},
	ItOperator{'sz', 'sizeof ', 'sizeof', .of_expr},
	ItOperator{'te', 'typeid ', 'typeid', .of_expr},
	ItOperator{'ti', 'typeid ', 'typeid', .of_type},
]
