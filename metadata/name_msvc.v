// Copyright 2017-2018 Google, Mozilla; 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
// Native fd-names/msvc.rs and msvc-demangler 0.11.0 grammar. One owning arena
// stores names/types; all recursion and backreferences use stable integer IDs.
// See thirdparty/licenses/msvc-demangler-MIT.txt for the dependency's notice.
module metadata

enum MsKind {
	empty
	raw
	operator
	template_
	discriminator
	nested
	anonymous
	interface_
	symbol
	primitive
	constant
	type_parameter
	string_literal
	function
	member_pointer
	pointer
	reference
	rvalue_reference
	array
	variable
	vftable
	vbtable
	vcall
	guard
	nullptr
	pack
	varargs
}

struct MsNode implements IClone {
	kind   MsKind
	text   string
	a      int = -1
	b      int = -1
	items  []int
	sc     int
	flags  int
	number int
}

struct MsMemo {
mut:
	names     [10]int
	types     [10]int
	names_len int
	types_len int
}

struct MsParser {
	input string
mut:
	pos   int
	depth int
	nodes []MsNode
	memo  MsMemo
}

fn (p &MsParser) peek() u8 { return if p.pos < p.input.len { p.input[p.pos] } else { u8(0) } }

fn (mut p MsParser) take() !u8 {
	if p.pos >= p.input.len { return error('truncated MSVC name at ${p.pos}') }
	byte := p.input[p.pos]
	p.pos++
	return byte
}

fn (mut p MsParser) eat(text string) bool {
	if !p.input[p.pos..].starts_with(text) { return false }
	p.pos += text.len
	return true
}

fn (mut p MsParser) expect(text string) ! {
	if !p.eat(text) { return error('expected ${text} at ${p.pos}') }
}

fn (mut p MsParser) enter() ! {
	p.depth++
	if p.depth > 128 { return error('MSVC nesting limit') }
}

fn (mut p MsParser) make(node MsNode) !int {
	for id in 0 .. p.nodes.len {
		n := &p.nodes[id]
		if n.kind == node.kind && n.text == node.text && n.a == node.a && n.b == node.b && n.items == node.items && n.sc == node.sc && n.flags == node.flags && n.number == node.number {
			return id
		}
	}
	if p.nodes.len >= 4096 { return error('MSVC node limit') }
	id := p.nodes.len
	p.nodes << node
	return id
}

fn (mut p MsParser) remember_name(id int) {
	for index in 0 .. p.memo.names_len { if p.memo.names[index] == id { return } }
	if p.memo.names_len < 10 {
		p.memo.names[p.memo.names_len] = id
		p.memo.names_len++
	}
}

fn (mut p MsParser) remember_type(id int) {
	for index in 0 .. p.memo.types_len { if p.memo.types[index] == id { return } }
	if p.memo.types_len < 10 {
		p.memo.types[p.memo.types_len] = id
		p.memo.types_len++
	}
}

fn (mut p MsParser) name_reference() !int {
	digit := int(p.take()! - `0`)
	if digit >= p.memo.names_len { return error('invalid MSVC name backreference') }
	return p.memo.names[digit]
}

fn (mut p MsParser) type_reference() !int {
	digit := int(p.take()! - `0`)
	if digit >= p.memo.types_len { return error('invalid MSVC type backreference') }
	return p.memo.types[digit]
}

fn (mut p MsParser) number() !int {
	negative := p.eat('?')
	if p.peek().is_digit() {
		value := int(p.take()! - `0`) + 1
		return if negative { -value } else { value }
	}
	mut value := u32(0)
	mut count := 0
	for !p.eat('@') {
		byte := p.take()!
		if byte < `A` || byte > `P` || count >= 8 { return error('invalid MSVC number') }
		value = (value << 4) | u32(byte - `A`)
		count++
	}
	if negative { value = u32(0) - value }
	if value & 0x80000000 != 0 { return int(i64(value) - i64(4294967296)) }
	return int(value)
}

fn (mut p MsParser) word() !string {
	start := p.pos
	for p.peek() != `@` {
		if p.peek() == 0 { return error('unterminated MSVC identifier') }
		p.pos++
	}
	p.pos++
	if p.pos == start + 1 { return error('empty MSVC identifier') }
	return p.input[start..p.pos - 1].clone()
}

fn (mut p MsParser) template_name() !int {
	p.enter()!
	defer { p.depth-- }
	saved := p.memo
	p.memo = MsMemo{}
	name := p.unqualified(false)!
	params := p.parameters()!
	p.memo = saved
	return p.make(MsNode{ kind: .template_, a: name, items: params })
}

fn (mut p MsParser) unqualified(function bool) !int {
	if p.peek().is_digit() { return p.name_reference() }
	if p.eat('?$') {
		name := p.template_name()!
		if !function { p.remember_name(name) }
		return name
	}
	if p.eat('?') { return p.special() }
	name := p.make(MsNode{ kind: .raw, text: p.word()! })!
	p.remember_name(name)
	return name
}

fn (mut p MsParser) nested_name() !int {
	p.enter()!
	defer { p.depth-- }
	if p.peek().is_digit() { return p.name_reference() }
	if !p.eat('?') {
		name := p.make(MsNode{ kind: .raw, text: p.word()! })!
		p.remember_name(name)
		return name
	}
	if p.peek() == `?` { return p.make(MsNode{ kind: .nested, a: p.symbol()! }) }
	if p.eat('$') {
		name := p.template_name()!
		p.remember_name(name)
		return name
	}
	if p.eat('A') {
		mut id := ''
		if p.eat('0x') {
			start := p.pos
			for p.peek().is_hex_digit() { p.pos++ }
			id = '0x' + p.input[start..p.pos]
		}
		p.expect('@')!
		name := p.make(MsNode{ kind: .anonymous, text: id.clone() })!
		if id.len != 0 { p.remember_name(name) }
		return name
	}
	if p.eat('Q') {
		name := p.make(MsNode{ kind: .interface_, text: p.word()! })!
		p.expect('@')!
		p.remember_name(name)
		return name
	}
	return p.make(MsNode{ kind: .discriminator, number: p.number()! })
}

fn (mut p MsParser) scope() ![]int {
	mut names := []int{}
	for !p.eat('@') { names << p.nested_name()! }
	return names
}

fn (mut p MsParser) named(function bool) !int {
	name := p.unqualified(function)!
	scope := p.scope()!
	return p.make(MsNode{ kind: .symbol, a: name, items: scope })
}

fn (mut p MsParser) special() !int {
	mut code := p.take()!.ascii_str()
	if code == '_' {
		code += p.take()!.ascii_str()
		if code == '__' || code == '_R' { code += p.take()!.ascii_str() }
	}
	if code == '_R0' {
		p.expect('?')!
		sc := p.storage()
		typ := p.typ(sc)!
		return p.make(MsNode{ kind: .operator, text: code.clone(), a: typ })
	}
	if code == '_R1' {
		mut numbers := []int{}
		for _ in 0 .. 4 { numbers << p.number()! }
		return p.make(MsNode{ kind: .operator, text: code.clone(), items: numbers })
	}
	if ms_operator_text(&code).len == 0 { return error('unknown MSVC operator ${code}') }
	return p.make(MsNode{ kind: .operator, text: code.clone() })
}

fn (mut p MsParser) symbol() !int {
	p.enter()!
	defer { p.depth-- }
	p.expect('?')!
	if p.eat('?@') {
		start := p.pos
		for p.peek().is_hex_digit() { p.pos++ }
		if p.pos - start != 32 { return error('invalid MSVC MD5 name') }
		name := p.make(MsNode{ kind: .raw, text: '??@' + p.input[start..p.pos] + '@' })!
		p.expect('@')!
		return p.make(MsNode{ kind: .symbol, a: name })
	}
	if p.eat('$') {
		if p.eat('TSS') {
			mut number := 0
			start := p.pos
			for p.peek().is_digit() {
				if p.pos - start > 8 { return error('guard number overflow') }
				number = number * 10 + int(p.take()! - `0`)
			}
			if p.pos == start { return error('missing guard number') }
			p.expect('@')!
			name := p.nested_name()!
			scope := p.scope()!
			p.expect('4HA')!
			typ := p.make(MsNode{ kind: .guard, number: number })!
			return p.make(MsNode{ kind: .symbol, a: name, b: typ, items: scope })
		}
		name := p.template_name()!
		return p.make(MsNode{ kind: .symbol, a: name })
	}
	mut name := p.unqualified(true)!
	scope := p.scope()!
	if p.nodes[name].kind == .operator && p.nodes[name].text in ['_B', '__J'] {
		if !p.eat('4IA') && !p.eat('5') { return error('invalid local guard marker') }
		if p.peek() != 0 {
			value := p.number()!
			if value < 0 { return error('negative guard index') }
			code := p.nodes[name].text.clone()
			name = p.make(MsNode{ kind: .operator, text: code, number: value, flags: 1 })!
		}
	}
	if p.peek() == 0 { return p.make(MsNode{ kind: .symbol, a: name, items: scope }) }
	marker := p.take()!
	mut typ := -1
	match marker {
		`0`, `1`, `2`, `3`, `4` {
			inner := p.typ(0)!
			sc := p.storage()
			typ = p.make(MsNode{ kind: .variable, a: inner, sc: sc, flags: int(marker - `0`) })!
		}
		`6`, `7` {
			sc := p.qualifier()
			names := p.scope()!
			typ = p.make(MsNode{ kind: if marker == `6` { MsKind.vftable } else { MsKind.vbtable }, sc: sc, items: names })!
		}
		`8`, `9` {}
		`Y` {
			p.calling_convention()!
			sc := p.return_storage()!
			ret := p.typ(sc)!
			params := p.function_parameters()!
			typ = p.make(MsNode{ kind: .function, a: ret, items: params })!
		}
		`_` {
			char_type := p.take()!
			if char_type !in [`0`, `1`] { return error('invalid encoded string type') }
			p.encoded_string(if char_type == `0` { 1 } else { 2 })!
			typ = p.make(MsNode{ kind: .string_literal })!
		}
		`$` {
			p.expect('B')!
			offset := p.number()!
			p.expect('A')!
			p.calling_convention()!
			typ = p.make(MsNode{ kind: .vcall, number: offset })!
		}
		else {
			flags := p.function_class(marker)!
			sc := if flags & 16 != 0 { 0 } else { p.function_qualifiers()! }
			p.calling_convention()!
			ret_sc := p.return_storage()!
			ret := if p.eat('@') { -1 } else { p.typ(ret_sc)! }
			params := p.function_parameters()!
			typ = p.make(MsNode{ kind: .function, a: ret, items: params, sc: sc, flags: flags | 256 })!
		}
	}
	return p.make(MsNode{ kind: .symbol, a: name, b: typ, items: scope })
}

fn (mut p MsParser) encoded_string(char_bytes int) ! {
	length := p.number()!
	_ = p.number()!
	if length < 0 { return error('negative string length') }
	count := if length < char_bytes * 32 { length } else { char_bytes * 32 }
	for _ in 0 .. count {
		byte := p.take()!
		if byte.is_alnum() || byte in [`_`, `$`] { continue }
		if byte != `?` { return error('invalid string escape') }
		escaped := p.take()!
		if escaped == `$` {
			for _ in 0 .. 2 {
				nibble := p.take()!
				if nibble < `A` || nibble > `P` { return error('invalid string hex escape') }
			}
		} else if !escaped.is_alnum() {
			return error('invalid string escape')
		}
	}
}

fn msvc_demangle(text &string) !ParsedName {
	if text.len == 0 || text.len > 1024 { return error('MSVC input limit') }
	for byte in text.bytes() {
		if byte < 0x20 || byte > 0x7e { return error('invalid MSVC symbol byte') }
	}
	mut parser := MsParser{ input: text.clone() }
	root := parser.symbol()!
	full := ms_render(&parser, root, false)!
	short_name := ms_render(&parser, root, true)!
	if full.len == 0 || short_name.len == 0 { return error('empty MSVC name') }
	kind := ms_symbol_kind(&parser, root)
	params := ms_parameters(&full, &short_name, kind)
	return ParsedName{ full: full, short: abbreviated_name(&short_name), ident: qualified_identifier(&short_name), params: params, kind: kind, scheme: 'msvc' }
}

fn msvc_rtti_name(text &string) ?string {
	if !text.starts_with('.?A') || text.len > 1027 { return none }
	for byte in text.bytes() { if byte < 0x21 || byte > 0x7e { return none } }
	mut parser := MsParser{ input: (*text)[3..].clone() }
	typ := parser.typ(0) or { return none }
	if parser.pos != parser.input.len { return none }
	mut output := ms_render_type(&parser, typ) or { return none }
	for prefix in ['class ', 'struct ', 'union ', 'enum '] {
		if output.starts_with(prefix) {
			output = output[prefix.len..].clone()
			break
		}
	}
	return if output.len > 0 { output.clone() } else { none }
}
