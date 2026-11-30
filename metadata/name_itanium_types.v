// Copyright (c) 2026 Dimitri Fourny and contributors. SPDX-License-Identifier: MIT
module metadata

fn it_builtin(code u8) string {
	return match code {
		`v` { 'void' }
		`w` { 'wchar_t' }
		`b` { 'bool' }
		`c` { 'char' }
		`a` { 'signed char' }
		`h` { 'unsigned char' }
		`s` { 'short' }
		`t` { 'unsigned short' }
		`i` { 'int' }
		`j` { 'unsigned int' }
		`l` { 'long' }
		`m` { 'unsigned long' }
		`x` { 'long long' }
		`y` { 'unsigned long long' }
		`n` { '__int128' }
		`o` { 'unsigned __int128' }
		`f` { 'float' }
		`d` { 'double' }
		`e` { 'long double' }
		`g` { '__float128' }
		`z` { '...' }
		else { '' }
	}
}

fn (mut p ItParser) typ() !int {
	p.enter()!
	defer { p.depth-- }
	c := p.peek()
	text := it_builtin(c)
	if text.len > 0 {
		p.pos++
		return p.make(ItNode{ kind: .text, text: text })
	}
	mut result := -1
	match c {
		`r`, `V`, `K` {
			cv := p.qualifiers()
			if p.peek() == `F` || (p.peek() == `D` && p.at(1) in [`x`, `o`, `O`, `w`]) {
				result = p.function_type(cv)!
			} else {
				inner := p.typ()!
				if p.kind(inner) == .function_type {
					node := p.nodes[inner].clone()
					result = p.make(ItNode{ ...node, cv: cv })!
				} else {
					result = p.make(ItNode{ kind: .qualified, a: inner, cv: cv })!
				}
			}
		}
		`U` {
			p.pos++
			name := p.source_text()!
			if p.peek() == `I` { return error('vendor type parameters unsupported by source') }
			inner := p.typ()!
			result = p.make(ItNode{ kind: .vendor, a: inner, text: name })!
		}
		`u` {
			p.pos++
			name := p.source_text()!
			result = p.make(ItNode{ kind: .source, text: name })!
		}
		`D` { return p.d_type() }
		`F` { result = p.function_type(0)! }
		`A` { result = p.array_type()! }
		`M` {
			p.pos++
			class := p.typ()!
			member := p.typ()!
			result = p.make(ItNode{ kind: .ptr_mem, a: class, b: member })!
		}
		`T` {
			if p.at(1) in [`s`, `u`, `e`] {
				word := match p.at(1) {
					`s` { 'struct' }
					`u` { 'union' }
					else { 'enum' }
				}
				p.pos += 2
				mut state := ItNameState{}
				name := p.name(mut state, false)!
				result = p.make(ItNode{ kind: .elaborated, a: name, text: word })!
			} else {
				param := p.template_param()!
				if p.peek() == `I` && !p.permit_forward {
					p.subs << param
					args := p.template_args(false)!
					result = p.make(ItNode{ kind: .template, a: param, items: args })!
				} else {
					result = param
				}
			}
		}
		`P`, `R`, `O`, `C`, `G` {
			p.pos++
			inner := p.typ()!
			kind := match c {
				`P` { ItKind.pointer }
				`R` { ItKind.lref }
				`O` { ItKind.rref }
				else { ItKind.postfixed }
			}
			word := if c == `C` {
				' _Complex'
			} else if c == `G` {
				' _Imaginary'
			} else {
				''
			}
			result = p.make(ItNode{ kind: kind, a: inner, text: word })!
		}
		`S` {
			if p.at(1) != `t` {
				sub := p.substitute()!
				if p.peek() == `I` && !p.permit_forward {
					args := p.template_args(false)!
					result = p.make(ItNode{ kind: .template, a: sub, items: args })!
				} else {
					return sub
				}
			} else {
				mut state := ItNameState{}
				result = p.name(mut state, false)!
			}
		}
		else {
			if !c.is_digit() && c !in [`N`, `Z`] {
				return error('unsupported type at byte ${p.pos}')
			}
			mut state := ItNameState{}
			result = p.name(mut state, false)!
		}
	}
	p.subs << result
	return result
}

fn (mut p ItParser) d_type() !int {
	c := p.at(1)
	word := match c {
		`d` { 'decimal64' }
		`e` { 'decimal128' }
		`f` { 'decimal32' }
		`h` { 'half' }
		`i` { 'char32_t' }
		`s` { 'char16_t' }
		`u` { 'char8_t' }
		`a` { 'auto' }
		`c` { 'decltype(auto)' }
		`n` { 'decltype(nullptr)' }
		else { '' }
	}
	if word.len > 0 {
		p.pos += 2
		return p.make(ItNode{ kind: .text, text: word })
	}
	mut result := -1
	match c {
		`F` {
			p.pos += 2
			bits := p.number()!
			mut text := match bits {
				16 { '_Float16' }
				32 { '_Float32' }
				64 { '_Float64' }
				128 { '_Float128' }
				else { return error('unsupported extended float width') }
			}
			if bits == 16 && p.eat(`b`) { text = 'std::bfloat16_t' }
			p.expect(`_`)!
			return p.make(ItNode{ kind: .text, text: text })
		}
		`p` {
			p.pos += 2
			inner := p.typ()!
			result = p.make(ItNode{ kind: .pack_expansion, a: inner })!
		}
		`t`, `T` { result = p.decltype_type()! }
		`v` {
			p.pos += 2
			dim := if p.peek().is_digit() {
				digits, _ := p.number_text()!
				p.make(ItNode{ kind: .source, text: digits })!
			} else {
				p.expect(`_`)!
				p.expr()!
			}
			p.expect(`_`)!
			elem := p.typ()!
			result = p.make(ItNode{ kind: .vector, a: elem, b: dim })!
		}
		`x`, `o`, `O`, `w` { result = p.function_type(0)! }
		else { return error('unsupported D type') }
	}
	p.subs << result
	return result
}

fn (mut p ItParser) decltype_type() !int {
	p.expect(`D`)!
	if !p.eat(`t`) && !p.eat(`T`) { return error('invalid decltype') }
	expression := p.expr()!
	p.expect(`E`)!
	return p.make(ItNode{ kind: .decltype, a: expression })
}

fn (mut p ItParser) function_type(cv int) !int {
	mut noexcept := p.eat_text('Do')
	if !noexcept && p.eat_text('DO') {
		_ = p.expr()!
		p.expect(`E`)!
		noexcept = true
	} else if !noexcept && p.eat_text('Dw') {
		for !p.eat(`E`) { _ = p.typ()! }
	}
	_ = p.eat_text('Dx')
	p.expect(`F`)!
	_ = p.eat(`Y`)
	ret := p.typ()!
	mut params := []int{}
	mut ref_q := 0
	for !p.eat(`E`) {
		if p.eat(`v`) { continue }
		if p.eat_text('RE') {
			ref_q = 1
			break
		}
		if p.eat_text('OE') {
			ref_q = 2
			break
		}
		params << p.typ()!
	}
	return p.make(ItNode{ kind: .function_type, a: ret, items: params, cv: cv, ref_q: ref_q, flag: noexcept })
}

fn (mut p ItParser) array_type() !int {
	p.expect(`A`)!
	dim := if p.peek().is_digit() {
		digits, _ := p.number_text()!
		p.make(ItNode{ kind: .source, text: digits })!
	} else if p.peek() == `_` {
		-1
	} else {
		p.expr()!
	}
	p.expect(`_`)!
	elem := p.typ()!
	return p.make(ItNode{ kind: .array, a: elem, b: dim })
}

fn (mut p ItParser) primary() !int {
	p.expect(`L`)!
	if p.eat_text('_Z') || p.eat(`Z`) {
		value := p.encoding()!
		p.expect(`E`)!
		return value
	}
	if p.eat_text('Dn') {
		_ = p.eat(`0`)
		p.expect(`E`)!
		return p.make(ItNode{ kind: .text, text: 'nullptr' })
	}
	if p.peek() == `b` && p.at(1) in [`0`, `1`] && p.at(2) == `E` {
		value := p.at(1) == `1`
		p.pos += 3
		return p.make(ItNode{ kind: .bool_, flag: value })
	}
	ty := p.typ()!
	negative := p.eat(`n`)
	start := p.pos
	for p.peek().is_alnum() && p.peek() != `E` { p.pos++ }
	text := p.input[start..p.pos].clone()
	p.expect(`E`)!
	return p.make(ItNode{ kind: .literal, a: ty, text: text, flag: negative })
}

fn (mut p ItParser) expr_list() ![]int {
	mut values := []int{}
	for !p.eat(`E`) { values << p.expr()! }
	return values
}

fn (mut p ItParser) expr() !int {
	p.enter()!
	defer { p.depth-- }
	a := p.peek()
	b := p.at(1)
	if a == `L` { return p.primary() }
	if a == `T` { return p.template_param() }
	if a == `f` && (b == `p` || (b == `L` && p.at(2).is_digit())) {
		p.pos += 2
		if b == `L` {
			_ = p.number()!
			p.expect(`p`)!
		}
		_ = p.qualifiers()
		index := if p.eat(`_`) {
			1
		} else {
			value := p.number()! + 2
			p.expect(`_`)!
			value
		}
		return p.make(ItNode{ kind: .param, number: index })
	}
	if a == `f` && b in [`l`, `r`, `L`, `R`] {
		p.pos += 2
		if p.pos + 2 > p.input.len { return error('truncated fold') }
		code := p.input[p.pos..p.pos + 2].clone()
		index := it_operator(&code) or { return error('invalid fold operator') }
		p.pos += 2
		first := p.expr()!
		second := if b in [`L`, `R`] { p.expr()! } else { -1 }
		return p.make(ItNode{
			kind:   .fold
			a:      first
			b:      second
			number: index
			flag:   b in [
				`l`,
				`L`,
			]
		})
	}
	if p.eat_text('gs') {
		value := p.expr()!
		return p.make(ItNode{ kind: .global, a: value })
	}
	if a == `s` && b == `r` { return p.unresolved_name() }
	if p.eat_text('sZ') {
		value := if p.peek() == `T` { p.template_param()! } else { p.expr()! }
		return p.make(ItNode{ kind: .sizeof_pack, a: value })
	}
	if p.eat_text('sP') {
		items := p.expr_list()!
		pack := p.make(ItNode{ kind: .pack, items: items })!
		return p.make(ItNode{ kind: .sizeof_pack, a: pack })
	}
	if p.eat_text('sp') {
		value := p.expr()!
		return p.make(ItNode{ kind: .expand_expr, a: value })
	}
	if p.eat_text('tw') {
		value := p.expr()!
		return p.make(ItNode{ kind: .throw_, a: value })
	}
	if p.eat_text('tr') { return p.make(ItNode{ kind: .throw_ }) }
	if p.eat_text('nx') {
		value := p.expr()!
		return p.make(ItNode{ kind: .noexcept, a: value })
	}
	if (a == `t` || a == `i`) && b == `l` {
		p.pos += 2
		ty := if a == `t` { p.typ()! } else { -1 }
		args := p.expr_list()!
		return p.make(ItNode{ kind: .init_list, a: ty, items: args })
	}
	if p.eat_text('cv') {
		ty := p.typ()!
		args := if p.eat(`_`) { p.expr_list()! } else { [p.expr()!] }
		return p.make(ItNode{ kind: .cast, a: ty, items: args })
	}
	if a in [`d`, `p`] && b == `t` {
		p.pos += 2
		expression := p.expr()!
		name := p.unresolved_base()!
		return p.make(ItNode{ kind: .member, a: expression, b: name, flag: a == `p` })
	}
	if p.eat_text('cl') {
		function := p.expr()!
		args := p.expr_list()!
		return p.make(ItNode{ kind: .call, a: function, items: args })
	}
	if (a == `n` && b in [`w`, `a`]) || (a == `d` && b in [`l`, `a`]) || (a == `m` && b == `c`) || (a == `s` && b == `o`) || a == `u` {
		return error('expression production unsupported by source')
	}
	if p.pos + 2 > p.input.len { return error('truncated expression') }
	code := p.input[p.pos..p.pos + 2].clone()
	index := it_operator(&code) or {
		if a.is_digit() || a in [`o`, `d`] { return p.unresolved_base() }
		return error('unknown expression')
	}
	p.pos += 2
	match it_operators[index].arity {
		.binary {
			left := p.expr()!
			right := p.expr()!
			return p.make(ItNode{ kind: .binary, a: left, b: right, number: index })
		}
		.prefix {
			value := p.expr()!
			return p.make(ItNode{ kind: .unary, a: value, number: index })
		}
		.increment {
			prefix := p.eat(`_`)
			value := p.expr()!
			return p.make(ItNode{ kind: if prefix { ItKind.unary } else { ItKind.postfix }, a: value, number: index })
		}
		.index {
			left := p.expr()!
			right := p.expr()!
			return p.make(ItNode{ kind: .index, a: left, b: right })
		}
		.cond {
			condition := p.expr()!
			yes := p.expr()!
			no := p.expr()!
			return p.make(ItNode{ kind: .cond, a: condition, b: yes, c: no })
		}
		.named_cast {
			ty := p.typ()!
			value := p.expr()!
			return p.make(ItNode{ kind: .named_cast, a: ty, b: value, number: index })
		}
		.of_type, .of_expr {
			value := if it_operators[index].arity == .of_type { p.typ()! } else { p.expr()! }
			return p.make(ItNode{ kind: .of_operand, a: value, number: index })
		}
		else { return error('unsupported operator expression') }
	}
}

fn (mut p ItParser) unresolved_name() !int {
	p.pos += 2
	if p.eat(`N`) {
		mut result := p.unresolved_type()!
		if p.peek() == `I` {
			args := p.template_args(false)!
			result = p.make(ItNode{ kind: .template, a: result, items: args })!
		}
		for !p.eat(`E`) {
			part := p.simple_id()!
			result = p.component(result, part)!
		}
		base := p.unresolved_base()!
		return p.component(result, base)
	}
	if p.peek().is_digit() {
		mut result := p.simple_id()!
		for !p.eat(`E`) {
			part := p.simple_id()!
			result = p.component(result, part)!
		}
		base := p.unresolved_base()!
		return p.component(result, base)
	}
	ty := p.typ()!
	base := p.unresolved_base()!
	return p.component(ty, base)
}

fn (mut p ItParser) unresolved_type() !int {
	if p.peek() == `S` { return p.substitute() }
	result := if p.peek() == `T` {
		p.template_param()!
	} else if p.peek() == `D` {
		p.decltype_type()!
	} else {
		return error('unsupported unresolved type')
	}
	p.subs << result
	return result
}

fn (mut p ItParser) simple_id() !int {
	name := p.source_name()!
	if p.peek() == `I` {
		args := p.template_args(false)!
		return p.make(ItNode{ kind: .template, a: name, items: args })
	}
	return name
}

fn (mut p ItParser) unresolved_base() !int {
	if p.peek().is_digit() { return p.simple_id() }
	if p.eat_text('dn') {
		class := if p.peek().is_digit() { p.simple_id()! } else { p.unresolved_type()! }
		return p.make(ItNode{ kind: .dtor, a: class, number: 1 })
	}
	_ = p.eat_text('on')
	mut state := ItNameState{}
	name := p.operator_name(mut state, false)!
	if p.peek() == `I` {
		args := p.template_args(false)!
		return p.make(ItNode{ kind: .template, a: name, items: args })
	}
	return name
}
