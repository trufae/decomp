// Copyright (c) 2026 Dimitri Fourny and contributors. SPDX-License-Identifier: MIT
module metadata

struct ItTextSpan {
	start int
	end   int
}

struct ItPrinter {
mut:
	out               []u8
	short             bool
	limit             int = 4096
	depth             int
	visits            int
	truncated         bool
	pack_index        int = -1
	scopes            []int
	in_lambda         bool
	dropped_separator bool
	capture           int = -1
	param_start       int = -1
	param_end         int = -1
	name_start        int = -1
	name_end          int = -1
	spans             map[int]ItTextSpan
}

fn (mut p ItPrinter) push(text string) ! {
	if p.out.len + text.len > p.limit {
		mut end := if p.limit > p.out.len { p.limit - p.out.len } else { 0 }
		if end > text.len { end = text.len }
		for end > 0 && end < text.len && text[end] & 0xc0 == 0x80 { end-- }
		p.out << text[..end].bytes()
		p.truncated = true
		return error('Itanium output limit')
	}
	p.out << text.bytes()
}

fn (p &ItPrinter) ends(text string) bool {
	if text.len > p.out.len { return false }
	for index, byte in text.bytes() {
		if p.out[p.out.len - text.len + index] != byte { return false }
	}
	return true
}

fn (mut p ItPrinter) enter() ! {
	p.depth++
	p.visits++
	if p.depth > 160 || p.visits > 131072 {
		return error('Itanium printing recursion or visit limit')
	}
}

fn (p &ItPrinter) param_target(it &ItParser, id int) ?int {
	if id < 0 || id >= it.nodes.len { return none }
	node := &it.nodes[id]
	if node.kind == .tparam {
		if p.scopes.len > 0 {
			scope := &it.nodes[p.scopes.last()]
			if node.number < scope.items.len { return scope.items[node.number] }
		} else if node.a >= 0 {
			return node.a
		}
	} else if node.kind == .forward && node.a >= 0 {
		return node.a
	}
	return none
}

fn (p &ItPrinter) param_value(it &ItParser, id int) ?int {
	mut target := p.param_target(it, id)?
	for _ in 0 .. 160 {
		if it.kind(target) in [.forward, .tparam] && target != id {
			target = p.param_target(it, target)?
		} else {
			break
		}
	}
	if it.kind(target) == .pack && p.pack_index >= 0 {
		if p.pack_index < it.nodes[target].items.len { return it.nodes[target].items[p.pack_index] }
		return none
	}
	return target
}

fn (p &ItPrinter) resolve(it &ItParser, id int) int {
	mut target := id
	for _ in 0 .. 160 {
		if it.kind(target) !in [.tparam, .forward] { return target }
		target = p.param_value(it, target) or { return target }
	}
	return target
}

fn (p &ItPrinter) unqualified(it &ItParser, id int) int {
	mut target := id
	for _ in 0 .. 160 {
		target = p.resolve(it, target)
		if it.kind(target) != .qualified { return target }
		target = it.nodes[target].a
	}
	return -1
}

fn (p &ItPrinter) has_array(it &ItParser, id int) bool {
	return it.kind(p.unqualified(it, id)) == .array
}

fn (p &ItPrinter) has_function(it &ItParser, id int) bool {
	return it.kind(p.unqualified(it, id)) in [.function_type, .function]
}

fn (p &ItPrinter) has_right(it &ItParser, id int) bool {
	mut target := id
	for _ in 0 .. 160 {
		target = p.resolve(it, target)
		match it.kind(target) {
			.array, .function_type { return true }
			.pointer, .lref, .rref, .qualified { target = it.nodes[target].a }
			.ptr_mem { target = it.nodes[target].b }
			else { return false }
		}
	}
	return false
}

fn (mut p ItPrinter) scope(it &ItParser, id int) int {
	saved := p.scopes.len
	mut name := id
	for _ in 0 .. 160 {
		if it.kind(name) != .local { break }
		name = it.nodes[name].b
	}
	if it.kind(name) == .template && p.scopes.len < 16 { p.scopes << name }
	return saved
}

fn (mut p ItPrinter) print(it &ItParser, id int) ! {
	p.left(it, id)!
	p.right(it, id)!
}

fn (mut p ItPrinter) list(it &ItParser, items &[]int, separator string) ! {
	mut first := true
	mut dropped := false
	for item in *items {
		before := p.out.len
		if !first { p.push(separator.clone())! }
		after_separator := p.out.len
		p.print(it, item)!
		dropped = false
		if p.out.len == after_separator && !first {
			p.out.trim(before)
			dropped = true
		} else if p.out.len > after_separator {
			first = false
		}
	}
	p.dropped_separator = dropped
}

fn (mut p ItPrinter) template_args(it &ItParser, items &[]int) !(int, int) {
	if p.ends('<') { p.push(' ')! }
	open := p.out.len
	p.push('<')!
	saved_limit := p.limit
	saved_truncated := p.truncated
	bound := open + 43
	if p.short && bound < p.limit { p.limit = bound }
	mut failed := false
	p.list(it, items, ', ') or { failed = true }
	p.limit = saved_limit
	end := p.out.len
	if failed && p.short && !saved_truncated && bound < saved_limit && p.truncated {
		p.truncated = false
		p.out.trim(open)
		p.push('<…>')!
		return open + 1, open + 1
	}
	if failed { return error('template output stopped') }
	if p.ends('>') && !p.dropped_separator { p.push(' ')! }
	p.push('>')!
	if p.short && p.out.len - open > 42 {
		p.out.trim(open)
		p.push('<…>')!
	}
	return open + 1, end
}

fn (mut p ItPrinter) quals(cv int) ! {
	if cv & 1 != 0 { p.push(' const')! }
	if cv & 2 != 0 { p.push(' volatile')! }
	if cv & 4 != 0 { p.push(' restrict')! }
}

fn (mut p ItPrinter) ref_qual(ref_q int) ! {
	if ref_q == 1 {
		p.push(' &')!
	} else if ref_q == 2 {
		p.push(' &&')!
	}
}

fn (mut p ItPrinter) function_params(it &ItParser, items &[]int) ! {
	p.push('(')!
	p.list(it, items, ', ')!
	p.push(')')!
}

fn (mut p ItPrinter) base_name(it &ItParser, id int) ! {
	target := p.resolve(it, id)
	if target < 0 { return error('missing class name') }
	node := &it.nodes[target]
	if node.kind == .nested {
		p.base_name(it, node.b)!
	} else if node.kind in [.template, .abi_tag] {
		p.base_name(it, node.a)!
	} else if node.kind == .std {
		p.push(it_std_base(node.number))!
	} else {
		p.print(it, target)!
	}
}

fn (mut p ItPrinter) encoding_without_return(it &ItParser, id int) ! {
	if it.kind(id) != .function {
		p.print(it, id)!
		return
	}
	node := &it.nodes[id]
	saved := p.scope(it, node.a)
	defer { p.scopes.trim(saved) }
	p.print(it, node.a)!
	if !p.short {
		p.function_params(it, &node.items)!
		p.quals(node.cv)!
		p.ref_qual(node.ref_q)!
	}
}

fn (p &ItPrinter) collapse(it &ItParser, id int) (bool, int) {
	mut lvalue := false
	mut target := id
	for _ in 0 .. 160 {
		current := if p.in_lambda { target } else { p.resolve(it, target) }
		if it.kind(current) == .lref {
			lvalue = true
			target = it.nodes[current].a
		} else if it.kind(current) == .rref {
			target = it.nodes[current].a
		} else {
			break
		}
	}
	return lvalue, target
}

fn (p &ItPrinter) pack_size(it &ItParser, pattern int) ?int {
	mut pending := [pattern]
	mut budget := 4096
	for pending.len > 0 && budget > 0 {
		budget--
		id := pending.pop()
		if id < 0 { continue }
		node := &it.nodes[id]
		if node.kind in [.tparam, .forward] {
			mut target := p.param_target(it, id) or { continue }
			for _ in 0 .. 160 {
				if it.kind(target) !in [.tparam, .forward] || target == id { break }
				target = p.param_target(it, target) or { break }
			}
			if it.kind(target) == .pack { return it.nodes[target].items.len }
			continue
		}
		if node.kind in [.pointer, .lref, .rref, .qualified, .vendor, .postfixed, .decltype,
			.expand_expr, .unary, .postfix, .of_operand, .global, .noexcept] {
			pending << node.a
		} else if node.kind in [.array, .vector, .ptr_mem, .binary, .member, .named_cast, .nested] {
			pending << node.b
			pending << node.a
		} else if node.kind in [.template, .function_type, .call, .cast, .init_list] {
			for index := node.items.len - 1; index >= 0; index-- { pending << node.items[index] }
			pending << node.a
		}
	}
	return none
}

fn (mut p ItPrinter) expansion(it &ItParser, pattern int, expression bool) ! {
	size := if p.in_lambda { -1 } else { p.pack_size(it, pattern) or { -1 } }
	if size >= 0 {
		saved := p.pack_index
		defer { p.pack_index = saved }
		for index in 0 .. size {
			if index > 0 { p.push(', ')! }
			p.pack_index = index
			p.print(it, pattern)!
		}
	} else if expression || p.in_lambda {
		p.push('(')!
		p.print(it, pattern)!
		p.push(')...')!
	} else {
		p.print(it, pattern)!
		p.push('...')!
	}
}

fn (mut p ItPrinter) subexpr(it &ItParser, id int) ! {
	simple := it.kind(p.resolve(it, id)) in [.source, .nested, .param, .init_list, .text]
	if !simple { p.push('(')! }
	p.print(it, id)!
	if !simple { p.push(')')! }
}

fn (mut p ItPrinter) literal(it &ItParser, node &ItNode) ! {
	ty := p.resolve(it, node.a)
	word := if it.kind(ty) == .text { it.nodes[ty].text.clone() } else { '' }
	if word in ['int', 'unsigned int', 'long', 'unsigned long', 'long long', 'unsigned long long'] {
		if node.flag { p.push('-')! }
		p.push(node.text.clone())!
		suffix := match word {
			'unsigned int' { 'u' }
			'long' { 'l' }
			'unsigned long' { 'ul' }
			'long long' { 'll' }
			'unsigned long long' { 'ull' }
			else { '' }
		}
		p.push(suffix)!
	} else {
		p.push('(')!
		p.print(it, node.a)!
		p.push(')')!
		if node.flag { p.push('-')! }
		p.push(node.text.clone())!
	}
}

fn (mut p ItPrinter) left(it &ItParser, id int) ! {
	p.enter()!
	defer { p.depth-- }
	if id < 0 || id >= it.nodes.len { return error('unresolved name node') }
	node := &it.nodes[id]
	match node.kind {
		.source, .text { p.push(node.text.clone())! }
		.std { p.push(it_std_text(node.number, p.short))! }
		.nested {
			p.print(it, node.a)!
			p.push('::')!
			p.print(it, node.b)!
		}
		.template {
			p.print(it, node.a)!
			start, end := p.template_args(it, &node.items)!
			if id !in p.spans { p.spans[id] = ItTextSpan{start, end} }
		}
		.abi_tag {
			p.print(it, node.a)!
			if !p.short {
				p.push('[abi:')!
				p.push(node.text.clone())!
				p.push(']')!
			}
		}
		.ctor { p.base_name(it, node.a)! }
		.dtor {
			p.push('~')!
			p.base_name(it, node.a)!
		}
		.operator {
			text := it_operators[node.number].text.clone()
			p.push('operator')!
			if text.len > 0 && text[0].is_letter() { p.push(' ')! }
			p.push(text.trim_right(' '))!
		}
		.conversion {
			p.push('operator ')!
			p.print(it, node.a)!
		}
		.literal_operator {
			p.push('operator"" ')!
			p.push(node.text.clone())!
		}
		.vendor_operator {
			p.push('operator ')!
			p.push(node.text.clone())!
		}
		.lambda {
			p.push('{lambda')!
			if !p.short {
				saved := p.in_lambda
				p.in_lambda = true
				p.function_params(it, &node.items) or {
					p.in_lambda = saved
					return err
				}
				p.in_lambda = saved
			}
			p.push('#${node.number}}')!
		}
		.unnamed { p.push('{unnamed type#${node.number}}')! }
		.binding {
			p.push('[')!
			p.list(it, &node.items, ', ')!
			p.push(']')!
		}
		.local {
			p.encoding_without_return(it, node.a)!
			p.push('::')!
			p.print(it, node.b)!
		}
		.default_arg {
			p.push('{default arg#${node.number}}::')!
			p.print(it, node.a)!
		}
		.string_literal { p.push('string literal')! }
		.function {
			saved := p.scope(it, node.a)
			defer { p.scopes.trim(saved) }
			if p.short {
				p.print(it, node.a)!
				return
			}
			if node.b >= 0 {
				p.left(it, node.b)!
				if !p.has_right(it, node.b) { p.push(' ')! }
			}
			name_start := p.out.len
			p.print(it, node.a)!
			start := p.out.len
			if id == p.capture {
				p.name_start = name_start
				p.name_end = start
			}
			p.function_params(it, &node.items)!
			if id == p.capture {
				p.param_start = start
				p.param_end = p.out.len
			}
			if node.b >= 0 { p.right(it, node.b)! }
			p.quals(node.cv)!
			p.ref_qual(node.ref_q)!
		}
		.special {
			p.push(it_special_prefix(&node.text))!
			if node.text == 'GR' { p.push('${node.number} for ')! }
			p.print(it, node.a)!
			if node.text == 'TC' {
				p.push('-in-')!
				p.print(it, node.b)!
			}
		}
		.clone_suffix {
			p.print(it, node.a)!
			p.push(' [clone ')!
			p.push(node.text.clone())!
			p.push(']')!
		}
		.qualified {
			mut cv := node.cv
			mut base := node.a
			for _ in 0 .. 160 {
				target := p.resolve(it, base)
				if it.kind(target) != .qualified { break }
				cv |= it.nodes[target].cv
				base = it.nodes[target].a
			}
			p.left(it, base)!
			p.quals(cv)!
		}
		.vendor {
			p.left(it, node.a)!
			p.push(' ')!
			p.push(node.text.clone())!
		}
		.pointer {
			p.left(it, node.a)!
			array := p.has_array(it, node.a)
			if array { p.push(' ')! }
			if array || p.has_function(it, node.a) { p.push('(')! }
			p.push('*')!
		}
		.lref, .rref {
			lvalue, target := p.collapse(it, id)
			p.left(it, target)!
			array := p.has_array(it, target)
			if array { p.push(' ')! }
			if array || p.has_function(it, target) { p.push('(')! }
			p.push(if lvalue { '&' } else { '&&' })!
		}
		.postfixed {
			p.print(it, node.a)!
			p.push(node.text.clone())!
		}
		.function_type {
			p.left(it, node.a)!
			if !p.ends('(') && !p.ends('(*') && !p.ends('(&') && !p.ends('(&&') { p.push(' ')! }
		}
		.array { p.left(it, node.a)! }
		.ptr_mem {
			p.left(it, node.b)!
			p.push(if p.has_array(it, node.b) || p.has_function(it, node.b) { '(' } else { ' ' })!
			p.print(it, node.a)!
			p.push('::*')!
		}
		.vector {
			p.print(it, node.a)!
			p.push(' __vector(')!
			p.print(it, node.b)!
			p.push(')')!
		}
		.elaborated {
			p.push(node.text.clone())!
			p.push(' ')!
			p.print(it, node.a)!
		}
		.pack_expansion { p.expansion(it, node.a, false)! }
		.pack {
			saved := p.pack_index
			p.pack_index = -1
			defer { p.pack_index = saved }
			p.list(it, &node.items, ', ')!
		}
		.tparam, .forward {
			if node.kind == .tparam && p.in_lambda {
				p.push('auto:${node.number + 1}')!
			} else {
				target := p.param_value(it, id) or { return error('unresolved template parameter') }
				if it.kind(target) in [.tparam, .forward] {
					return error('recursive template parameter')
				}
				p.left(it, target)!
			}
		}
		.decltype {
			p.push('decltype (')!
			p.print(it, node.a)!
			p.push(')')!
		}
		.literal { p.literal(it, node)! }
		.bool_ { p.push(if node.flag { 'true' } else { 'false' })! }
		.unary {
			op := &it_operators[node.number]
			p.push(op.text.clone())!
			if op.code == 'ad' && it.kind(node.a) == .function && it.nodes[node.a].b < 0 && it.nodes[node.a].cv == 0 && it.nodes[node.a].ref_q == 0 {
				p.print(it, it.nodes[node.a].a)!
			} else {
				p.subexpr(it, node.a)!
			}
		}
		.postfix {
			p.subexpr(it, node.a)!
			p.push(it_operators[node.number].text.clone())!
		}
		.binary {
			text := it_operators[node.number].text.clone()
			greater := text == '>'
			if greater { p.push('(')! }
			p.subexpr(it, node.a)!
			p.push(text)!
			p.subexpr(it, node.b)!
			if greater { p.push(')')! }
		}
		.cond {
			p.subexpr(it, node.a)!
			p.push('?')!
			p.subexpr(it, node.b)!
			p.push(' : ')!
			p.subexpr(it, node.c)!
		}
		.call {
			p.subexpr(it, node.a)!
			p.function_params(it, &node.items)!
		}
		.cast {
			if node.items.len == 1 {
				p.push('(')!
				p.print(it, node.a)!
				p.push(')')!
				p.subexpr(it, node.items[0])!
			} else {
				p.print(it, node.a)!
				p.function_params(it, &node.items)!
			}
		}
		.named_cast {
			p.push(it_operators[node.number].text.clone())!
			p.push('<')!
			p.print(it, node.a)!
			p.push('>(')!
			p.print(it, node.b)!
			p.push(')')!
		}
		.of_operand {
			p.push(it_operators[node.number].text.clone())!
			p.push('(')!
			p.print(it, node.a)!
			p.push(')')!
		}
		.member {
			p.subexpr(it, node.a)!
			p.push(if node.flag { '->' } else { '.' })!
			p.print(it, node.b)!
		}
		.index {
			p.subexpr(it, node.a)!
			p.push('[')!
			p.print(it, node.b)!
			p.push(']')!
		}
		.param { p.push('{parm#${node.number}}')! }
		.sizeof_pack {
			mut target := node.a
			for _ in 0 .. 160 {
				next := p.param_target(it, target) or { break }
				if next == target { break }
				target = next
			}
			if it.kind(target) == .pack {
				p.push('${it.nodes[target].items.len}')!
			} else {
				p.push('sizeof...(')!
				p.print(it, node.a)!
				p.push(')')!
			}
		}
		.expand_expr { p.expansion(it, node.a, true)! }
		.init_list {
			if node.a >= 0 { p.print(it, node.a)! }
			p.push('{')!
			p.list(it, &node.items, ', ')!
			p.push('}')!
		}
		.throw_ {
			p.push('throw')!
			if node.a >= 0 {
				p.push(' ')!
				p.print(it, node.a)!
			}
		}
		.noexcept {
			p.push('noexcept (')!
			p.print(it, node.a)!
			p.push(')')!
		}
		.global {
			p.push('::')!
			p.print(it, node.a)!
		}
		.fold {
			text := it_operators[node.number].text.clone()
			p.push('(')!
			if node.b >= 0 {
				p.print(it, node.a)!
				p.push(' ${text} ... ${text} ')!
				p.print(it, node.b)!
			} else if node.flag {
				p.push('... ${text} ')!
				p.print(it, node.a)!
			} else {
				p.print(it, node.a)!
				p.push(' ${text} ...')!
			}
			p.push(')')!
		}
		.empty { return error('empty Itanium node') }
	}
}

fn (mut p ItPrinter) right(it &ItParser, id int) ! {
	p.enter()!
	defer { p.depth-- }
	if id < 0 || id >= it.nodes.len { return error('unresolved declarator') }
	node := &it.nodes[id]
	match node.kind {
		.qualified {
			mut base := node.a
			for _ in 0 .. 160 {
				target := p.resolve(it, base)
				if it.kind(target) != .qualified { break }
				base = it.nodes[target].a
			}
			p.right(it, base)!
		}
		.vendor { p.right(it, node.a)! }
		.pointer {
			if p.has_array(it, node.a) || p.has_function(it, node.a) { p.push(')')! }
			p.right(it, node.a)!
		}
		.lref, .rref {
			_, target := p.collapse(it, id)
			if p.has_array(it, target) || p.has_function(it, target) { p.push(')')! }
			p.right(it, target)!
		}
		.function_type {
			p.function_params(it, &node.items)!
			p.right(it, node.a)!
			p.quals(node.cv)!
			p.ref_qual(node.ref_q)!
			if node.flag { p.push(' noexcept')! }
		}
		.array {
			if !p.ends(']') { p.push(' ')! }
			p.push('[')!
			if node.b >= 0 { p.print(it, node.b)! }
			p.push(']')!
			p.right(it, node.a)!
		}
		.ptr_mem {
			if p.has_array(it, node.b) || p.has_function(it, node.b) { p.push(')')! }
			p.right(it, node.b)!
		}
		.tparam, .forward {
			if node.kind == .tparam && p.in_lambda { return }
			if target := p.param_value(it, id) {
				if it.kind(target) !in [.tparam, .forward] { p.right(it, target)! }
			}
		}
		else {}
	}
}
