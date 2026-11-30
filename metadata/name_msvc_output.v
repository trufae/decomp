// Copyright 2017-2018 Google, Mozilla; 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
module metadata

struct MsWriter {
	name_only bool
mut:
	out    []u8
	visits int
	failed bool
}

fn (mut w MsWriter) put(text string) {
	if w.failed { return }
	if w.out.len + text.len > 65536 {
		w.failed = true
		return
	}
	w.out << text.bytes()
}

fn (mut w MsWriter) visit() bool {
	w.visits++
	if w.visits > 32768 { w.failed = true }
	return !w.failed
}

fn (w &MsWriter) last() u8 { return if w.out.len > 0 { w.out.last() } else { u8(0) } }

fn (mut w MsWriter) space() {
	last := w.last()
	if last.is_letter() || last in [`*`, `&`, `>`, `)`] { w.put(' ') }
}

fn (mut w MsWriter) space_pre() {
	last := w.last()
	if last.is_letter() || last in [`&`, `>`, `)`] { w.put(' ') }
}

fn (mut w MsWriter) convention() { if w.last() !in [` `, `(`] { w.put(' ') } }

fn (mut w MsWriter) qualifiers(sc int, member bool) {
	if sc & 1 != 0 {
		w.space()
		w.put('const')
	}
	if sc & 2 != 0 {
		w.space()
		w.put('volatile')
	}
	if member {
		if sc & 32 != 0 {
			w.space()
			w.put('__restrict')
		}
		if sc & 128 != 0 {
			w.space()
			w.put('&')
		}
		if sc & 256 != 0 {
			w.space()
			w.put('&&')
		}
	}
}

fn (mut w MsWriter) pre(p &MsParser, id int) {
	if id < 0 || id >= p.nodes.len || !w.visit() { return }
	n := &p.nodes[id]
	match n.kind {
		.empty, .string_literal, .pack { return }
		.primitive {
			if n.text.len > 0 { w.put(n.text.clone()) }
			if n.a >= 0 {
				if n.text.len > 0 { w.put(' ') }
				w.symbol_name(p, n.a)
			}
		}
		.function {
			if n.flags & 128 != 0 { w.put('[thunk]: ') }
			if n.flags & 16 != 0 { w.put('static ') }
			if n.flags & 32 != 0 { w.put('virtual ') }
			w.pre(p, n.a)
			w.convention()
			return
		}
		.member_pointer {
			w.pre(p, n.a)
			w.space()
			w.put('(')
			w.convention()
			w.space()
			w.symbol_name(p, n.b)
			w.put('::*')
			return
		}
		.vcall {
			w.put('[thunk]: ')
			w.convention()
			return
		}
		.guard {
			w.put('TSS${n.number}')
			return
		}
		.type_parameter {
			w.put("`template-parameter${n.number}'")
			return
		}
		.constant {
			w.put(n.number.str())
			return
		}
		.varargs {
			w.put('...')
			return
		}
		.nullptr {
			w.put('std::nullptr_t')
			return
		}
		.pointer, .reference, .rvalue_reference {
			if n.a < 0 || n.a >= p.nodes.len {
				w.failed = true
				return
			}
			inner := &p.nodes[n.a]
			if inner.kind == .function {
				w.pre(p, inner.a)
				w.space()
				w.put('(')
				w.convention()
			} else if inner.kind == .array {
				w.pre(p, n.a)
				w.space()
				w.put('(')
			} else {
				w.pre(p, n.a)
			}
			if w.name_only { w.space() }
			w.put(match n.kind {
				.pointer { '*' }
				.reference { '&' }
				else { '&&' }
			})
		}
		.array { w.pre(p, n.a) }
		.variable {
			if n.flags in [0, 1, 2] {
				w.put(match n.flags {
					0 { 'private: static ' }
					1 { 'protected: static ' }
					else { 'public: static ' }
				})
			}
			w.pre(p, n.a)
		}
		.vftable, .vbtable {}
		else {
			w.failed = true
			return
		}
	}
	w.qualifiers(n.sc, false)
}

fn (mut w MsWriter) post(p &MsParser, id int) {
	if id < 0 || id >= p.nodes.len || !w.visit() { return }
	n := &p.nodes[id]
	match n.kind {
		.function {
			w.put('(')
			w.types(p, &n.items)
			w.put(')')
			w.qualifiers(n.sc, true)
			w.post(p, n.a)
		}
		.member_pointer {
			w.put(')(')
			w.types(p, &n.items)
			w.put(')')
			w.post(p, n.a)
			w.qualifiers(n.sc & 1, false)
		}
		.pointer, .reference, .rvalue_reference {
			if n.a >= 0 && p.nodes[n.a].kind in [.function, .array] { w.put(')') }
			w.post(p, n.a)
		}
		.array {
			w.put('[${n.number}]')
			w.post(p, n.a)
		}
		.variable { w.post(p, n.a) }
		.vftable {
			if n.items.len > 0 {
				w.put('{for `')
				w.scope(p, &n.items)
				w.put("'}")
			}
		}
		.vbtable {
			w.scope(p, &n.items)
			w.put("'}}")
		}
		.vcall { w.put('{${n.number}, {flat}}') }
		else {}
	}
}

fn (mut w MsWriter) types(p &MsParser, ids &[]int) {
	mut count := 0
	for index in 0 .. ids.len {
		id := (*ids)[index]
		if id < 0 || id >= p.nodes.len {
			w.failed = true
			return
		}
		if p.nodes[id].kind == .pack { continue }
		if count > 0 { w.put(', ') }
		count++
		w.pre(p, id)
		w.post(p, id)
	}
}

fn (mut w MsWriter) scope(p &MsParser, ids &[]int) {
	for index := ids.len - 1; index >= 0; index-- {
		if index < ids.len - 1 { w.put('::') }
		w.name(p, (*ids)[index])
	}
}

fn (mut w MsWriter) name(p &MsParser, id int) {
	if id < 0 || id >= p.nodes.len || !w.visit() { return }
	n := &p.nodes[id]
	match n.kind {
		.raw { w.put(n.text.clone()) }
		.anonymous { w.put("`anonymous namespace'") }
		.interface_ {
			w.put('[')
			w.put(n.text.clone())
			w.put(']')
		}
		.discriminator { w.put("`${n.number}'") }
		.nested {
			w.put('`')
			w.symbol(p, n.a)
			w.put("'")
		}
		.operator {
			w.space()
			w.operator(p, id)
		}
		.template_ {
			w.name(p, n.a)
			w.put('<')
			w.types(p, &n.items)
			if w.last() == `>` { w.put(' ') }
			w.put('>')
		}
		else { w.failed = true }
	}
}

fn (mut w MsWriter) operator(p &MsParser, id int) {
	n := &p.nodes[id]
	if n.text == '_R0' {
		w.pre(p, n.a)
		w.put("::`RTTI Type Descriptor'")
		return
	}
	if n.text == '_R1' {
		if n.items.len != 4 {
			w.failed = true
			return
		}
		w.put("`RTTI Base Class Descriptor at (${n.items[0]}, ${n.items[1]}, ${n.items[2]}, ${n.items[3]})'")
		return
	}
	w.put(ms_operator_text(&n.text))
	if n.text in ['_B', '__J'] && n.flags != 0 { w.put('{${n.number}}') }
}

fn (mut w MsWriter) symbol_name(p &MsParser, id int) {
	if id < 0 || id >= p.nodes.len || !w.visit() { return }
	n := &p.nodes[id]
	if n.kind != .symbol || n.a < 0 {
		w.failed = true
		return
	}
	w.space_pre()
	name := &p.nodes[n.a]
	literal := name.kind == .operator && name.text == '__K'
	if literal {
		w.space()
		w.operator(p, n.a)
	}
	w.scope(p, &n.items)
	if n.items.len > 0 && !literal { w.put('::') }
	if name.kind == .operator {
		match name.text {
			'0', '1' {
				if n.items.len > 0 {
					if name.text == '1' { w.put('~') }
					w.name(p, n.items[0])
				} else {
					w.put('[invalid]')
				}
			}
			'_8' { w.put("`vbtable'{for `") }
			'B' {
				if n.b >= 0 && p.nodes[n.b].kind == .function && p.nodes[n.b].flags & 256 != 0 {
					w.put('operator ')
					w.pre(p, p.nodes[n.b].a)
					w.post(p, p.nodes[n.b].a)
				} else {
					w.space()
					w.operator(p, n.a)
				}
			}
			'__K' {}
			else {
				w.space()
				w.operator(p, n.a)
			}
		}
	} else {
		w.name(p, n.a)
	}
}

fn (mut w MsWriter) symbol(p &MsParser, id int) {
	if id < 0 || id >= p.nodes.len || !w.visit() { return }
	typ := p.nodes[id].b
	if !w.name_only { w.pre(p, typ) }
	w.symbol_name(p, id)
	if !w.name_only { w.post(p, typ) }
}

fn ms_render(p &MsParser, root int, name_only bool) !string {
	mut w := MsWriter{ name_only: name_only }
	w.symbol(p, root)
	if w.failed { return error('MSVC output limit or invalid tree') }
	return w.out.bytestr().trim_space()
}

fn ms_render_type(p &MsParser, root int) !string {
	mut w := MsWriter{}
	w.pre(p, root)
	w.post(p, root)
	if w.failed { return error('MSVC type output limit') }
	return w.out.bytestr().trim_space()
}

fn ms_symbol_kind(p &MsParser, root int) u32 {
	n := &p.nodes[root]
	mut kind := u32(0)
	if n.b >= 0 && p.nodes[n.b].kind == .function { kind |= 1 }
	mut name := n.a
	if p.nodes[name].kind == .template_ {
		kind |= 32768
		name = p.nodes[name].a
	}
	if p.nodes[name].kind != .operator { return kind }
	code := &p.nodes[name].text
	kind |= match *code {
		'0' { u32(2) }
		'1', '_D', '_E', '_G' { u32(4) }
		'_7', '_8', '_S' { u32(32) }
		'_R0', '_R1', '_R2', '_R3', '_R4' { u32(128) }
		'_B', '__J' { u32(1024) }
		'_C' { u32(262144) }
		'B' { u32(8 | 16) }
		'_9' { u32(512) }
		'__E', '__F', '_F', '_O', '_H', '_I', '_J', '_L', '_M', '_N', '_K', '_T', '_X', '_Y', '_A' {
			u32(0)
		}
		else { u32(8) }
	}
	return kind
}

fn ms_parameters(full &string, short &string, kind u32) string {
	if kind & 1 == 0 { return '' }
	at := full.index(*short) or { return '' }
	start := at + short.len
	if start >= full.len || (*full)[start] != `(` { return '' }
	mut depth := 0
	for index in start .. full.len {
		if (*full)[index] == `(` {
			depth++
		} else if (*full)[index] == `)` {
			depth--
			if depth == 0 {
				list := (*full)[start..index + 1].trim_space()
				tail := (*full)[index + 1..].trim_space()
				return if tail.len == 0 { list.clone() } else { list + ' ' + tail }
			}
		}
	}
	return ''
}

fn ms_operator_text(code &string) string {
	return match *code {
		'0' { 'ctor' }
		'1' { 'dtor' }
		'2' { 'operator new' }
		'3' { 'operator delete' }
		'4' { 'operator=' }
		'5' { 'operator>>' }
		'6' { 'operator<<' }
		'7' { 'operator!' }
		'8' { 'operator==' }
		'9' { 'operator!=' }
		'A' { 'operator[]' }
		'B' { 'operatorcast' }
		'C' { 'operator->' }
		'D' { 'operator*' }
		'E' { 'operator++' }
		'F' { 'operator--' }
		'G' { 'operator-' }
		'H' { 'operator+' }
		'I' { 'operator&' }
		'J' { 'operator->*' }
		'K' { 'operator/' }
		'L' { 'operator%' }
		'M' { 'operator<' }
		'N' { 'operator<=' }
		'O' { 'operator>' }
		'P' { 'operator>=' }
		'Q' { 'operator,' }
		'R' { 'operator()' }
		'S' { 'operator~' }
		'T' { 'operator^' }
		'U' { 'operator|' }
		'V' { 'operator&&' }
		'W' { 'operator||' }
		'X' { 'operator*=' }
		'Y' { 'operator+=' }
		'Z' { 'operator-=' }
		'_0' { 'operator/=' }
		'_1' { 'operator%=' }
		'_2' { 'operator>>=' }
		'_3' { 'operator<<=' }
		'_4' { 'operator&=' }
		'_5' { 'operator|=' }
		'_6' { 'operator^=' }
		'_7' { "`vftable'" }
		'_8' { "`vbtable'" }
		'_9' { "`vcall'" }
		'_A' { "`typeof'" }
		'_B' { "`local static guard'" }
		'_C' { "`string'" }
		'_D' { "`vbase destructor'" }
		'_E' { "`vector deleting destructor'" }
		'_F' { "`default constructor closure'" }
		'_G' { "`scalar deleting destructor'" }
		'_H' { "`vector constructor iterator'" }
		'_I' { "`vector destructor iterator'" }
		'_J' { "`vector vbase constructor iterator'" }
		'_K' { "`virtual displacement map'" }
		'_L' { "`eh vector constructor iterator'" }
		'_M' { "`eh vector destructor iterator'" }
		'_N' { "`eh vector vbase constructor iterator'" }
		'_O' { "`copy constructor closure'" }
		'_S' { "`local vftable'" }
		'_T' { "`local vftable constructor closure'" }
		'_U' { 'operator new[]' }
		'_V' { 'operator delete[]' }
		'_X' { "`placement delete closure'" }
		'_Y' { "`placement delete[] closure'" }
		'__L' { ' co_await' }
		'__E' { "`dynamic initializer'" }
		'__F' { "`dynamic atexit destructor'" }
		'__J' { "`local static thread guard'" }
		'__K' { 'operator ""' }
		'_R2' { "`RTTI Base Class Array'" }
		'_R3' { "`RTTI Class Hierarchy Descriptor'" }
		'_R4' { "`RTTI Complete Object Locator'" }
		else { '' }
	}
}
