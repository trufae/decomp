// Copyright (c) 2026 Dimitri Fourny and contributors. SPDX-License-Identifier: MIT
module metadata

fn (mut p ItParser) parse() !int {
	if p.input.len > 16384 || !p.eat_text('_Z') { return error('not an Itanium name') }
	mut root := p.encoding()!
	for p.peek() == `.` {
		start := p.pos
		p.pos++
		if (p.peek() >= `a` && p.peek() <= `z`) || p.peek() == `_` {
			for (p.peek() >= `a` && p.peek() <= `z`) || p.peek() == `_` { p.pos++ }
		} else if !p.peek().is_digit() {
			return error('invalid clone suffix')
		}
		for p.peek() == `.` && p.at(1).is_digit() {
			p.pos++
			for p.peek().is_digit() { p.pos++ }
		}
		if p.input[start + 1].is_digit() {
			for p.peek().is_digit() { p.pos++ }
		}
		root = p.make(ItNode{ kind: .clone_suffix, a: root, text: p.input[start..p.pos].clone() })!
	}
	if p.pos != p.input.len { return error('unconsumed name at byte ${p.pos}') }
	return root
}

fn (mut p ItParser) encoding() !int {
	p.enter()!
	defer { p.depth-- }
	if p.peek() in [`G`, `T`] { return p.special_name() }
	saved := p.params.clone()
	p.params.clear()
	result := p.encoding_body()!
	p.params = saved
	return result
}

fn (mut p ItParser) encoding_body() !int {
	mut state := ItNameState{}
	name := p.name(mut state, true)!
	if p.peek() in [u8(0), `E`, `.`] { return name }
	ret := if state.template && !state.special { p.typ()! } else { -1 }
	mut params := []int{}
	if !p.eat(`v`) {
		for {
			params << p.typ()!
			if p.peek() in [u8(0), `E`, `.`] { break }
		}
	}
	return p.make(ItNode{ kind: .function, a: name, b: ret, items: params, cv: state.cv, ref_q: state.ref_q })
}

fn (mut p ItParser) special_name() !int {
	if p.pos + 2 > p.input.len { return error('truncated special name') }
	code := p.input[p.pos..p.pos + 2].clone()
	mut what := code.clone()
	if code == 'GT' {
		if p.at(2) !in [`t`, `n`] { return error('invalid transaction clone') }
		what += p.at(2).ascii_str()
		p.pos += 3
	} else if code in ['Th', 'Tv', 'Tc'] {
		p.pos++
	} else {
		p.pos += 2
	}
	mut a := -1
	mut b := -1
	mut number := 0
	mut state := ItNameState{}
	match what {
		'TV', 'TT', 'TI', 'TS' { a = p.typ()! }
		'Th', 'Tv' {
			p.call_offset(p.peek())!
			a = p.encoding()!
		}
		'Tc' {
			p.pos++
			p.call_offset(p.peek())!
			p.call_offset(p.peek())!
			a = p.encoding()!
		}
		'TC' {
			b = p.typ()!
			_ = p.number()!
			p.expect(`_`)!
			a = p.typ()!
		}
		'TH', 'TW', 'GV' { a = p.name(mut state, false)! }
		'GR' {
			a = p.name(mut state, false)!
			number = if p.eat(`_`) { 0 } else { p.seq_id()! }
		}
		'GTt', 'GTn', 'GA' { a = p.encoding()! }
		'TA' { a = p.template_arg()! }
		else { return error('unsupported special name') }
	}
	return p.make(ItNode{ kind: .special, text: what, a: a, b: b, number: number })
}

fn (mut p ItParser) call_offset(first u8) ! {
	if first !in [`h`, `v`] { return error('invalid thunk offset') }
	p.pos++
	_, _ = p.number_text()!
	p.expect(`_`)!
	if first == `v` {
		_, _ = p.number_text()!
		p.expect(`_`)!
	}
}

fn (mut p ItParser) name(mut state ItNameState, tag bool) !int {
	p.enter()!
	defer { p.depth-- }
	if p.peek() == `N` { return p.nested_name(mut state, tag) }
	if p.peek() == `Z` { return p.local_name(mut state, tag) }
	if p.peek() == `S` && p.at(1) != `t` {
		sub := p.substitute()!
		args := p.template_args(tag)!
		if tag { state.template = true }
		return p.make(ItNode{ kind: .template, a: sub, items: args })
	}
	std := p.eat_text('St')
	_ = p.eat(`L`)
	mut name := p.unqualified_name(mut state, tag, -1)!
	if std {
		prefix := p.make(ItNode{ kind: .text, text: 'std' })!
		name = p.component(prefix, name)!
	}
	if p.peek() == `I` {
		p.subs << name
		args := p.template_args(tag)!
		if tag { state.template = true }
		return p.make(ItNode{ kind: .template, a: name, items: args })
	}
	return name
}

fn (mut p ItParser) unqualified_name(mut state ItNameState, tag bool, scope int) !int {
	c := p.peek()
	mut name := if c.is_digit() {
		p.source_name()!
	} else if c == `U` {
		p.unnamed_type()!
	} else if c == `D` && p.at(1) == `C` {
		p.pos += 2
		mut items := []int{}
		for !p.eat(`E`) { items << p.source_name()! }
		p.make(ItNode{ kind: .binding, items: items })!
	} else if c == `C` || (c == `D` && p.at(1) >= `0` && p.at(1) <= `5`) {
		if scope < 0 { return error('constructor without class') }
		if tag { state.special = true }
		ctor := p.eat(`C`)
		inheriting := if ctor {
			p.eat(`I`)
		} else {
			p.expect(`D`)!
			false
		}
		variant := p.peek()
		if variant < (if ctor { u8(`1`) } else { u8(`0`) }) || variant > `5` {
			return error('invalid constructor variant')
		}
		p.pos++
		if inheriting {
			mut empty := ItNameState{}
			_ = p.name(mut empty, false)!
		}
		p.make(ItNode{ kind: if ctor { ItKind.ctor } else { ItKind.dtor }, a: scope, number: int(variant - `0`) })!
	} else {
		p.operator_name(mut state, tag)!
	}
	for p.eat(`B`) {
		abi := p.source_text()!
		name = p.make(ItNode{ kind: .abi_tag, a: name, text: abi })!
	}
	return name
}

fn (mut p ItParser) unnamed_type() !int {
	if p.eat_text('Ut') {
		mut number := 1
		if !p.eat(`_`) {
			number = p.number()! + 2
			p.expect(`_`)!
		}
		return p.make(ItNode{ kind: .unnamed, number: number })
	}
	if !p.eat_text('Ul') { return error('unsupported unnamed type') }
	if p.peek() == `T` && p.at(1) in [`y`, `n`, `t`, `p`] {
		return error('explicit generic lambda parameters are unsupported by source')
	}
	mut params := []int{}
	if !p.eat(`v`) {
		for p.peek() != `E` { params << p.typ()! }
	}
	p.expect(`E`)!
	mut number := 1
	if !p.eat(`_`) {
		number = p.number()! + 2
		p.expect(`_`)!
	}
	return p.make(ItNode{ kind: .lambda, number: number, items: params })
}

fn (mut p ItParser) operator_name(mut state ItNameState, tag bool) !int {
	if p.pos + 2 > p.input.len { return error('truncated operator') }
	code := p.input[p.pos..p.pos + 2].clone()
	p.pos += 2
	if code == 'cv' {
		saved := p.permit_forward
		p.permit_forward = true
		ty := p.typ()!
		p.permit_forward = saved
		if tag { state.special = true }
		return p.make(ItNode{ kind: .conversion, a: ty })
	}
	if code == 'li' || (code[0] == `v` && code[1].is_digit()) {
		text := p.source_text()!
		return p.make(ItNode{
			kind: if code == 'li' {
				ItKind.literal_operator
			} else {
				ItKind.vendor_operator
			}
			text: text
		})
	}
	index := it_operator(&code) or { return error('unsupported operator') }
	return p.make(ItNode{ kind: .operator, number: index })
}

fn (mut p ItParser) nested_name(mut state ItNameState, tag bool) !int {
	p.expect(`N`)!
	cv := p.qualifiers()
	ref_q := if p.eat(`O`) {
		2
	} else if p.eat(`R`) {
		1
	} else {
		0
	}
	if p.peek() == `H` { return error('explicit object parameter is unsupported by source') }
	if tag {
		state.cv = cv
		state.ref_q = ref_q
	}
	mut result := -1
	for !p.eat(`E`) {
		if tag { state.template = false }
		_ = p.eat(`L`)
		c := p.peek()
		if c == `M` {
			if result < 0 { return error('invalid member prefix') }
			p.pos++
			continue
		}
		if c == `T` {
			param := p.template_param()!
			result = p.component(result, param)!
			p.subs << result
		} else if c == `I` {
			if result < 0 { return error('template without prefix') }
			args := p.template_args(tag)!
			result = p.make(ItNode{ kind: .template, a: result, items: args })!
			if tag { state.template = true }
			p.subs << result
		} else if c == `D` && p.at(1) in [`t`, `T`] {
			d := p.decltype_type()!
			result = p.component(result, d)!
			p.subs << result
		} else if c == `S` && p.at(1) == `t` {
			p.pos += 2
			std := p.make(ItNode{ kind: .text, text: 'std' })!
			result = p.component(result, std)!
		} else if c == `S` {
			sub := p.substitute()!
			result = p.component(result, sub)!
		} else {
			name := p.unqualified_name(mut state, tag, result)!
			result = p.component(result, name)!
			p.subs << result
		}
	}
	if result < 0 { return error('empty nested name') }
	if p.subs.len > 0 && p.subs.last() == result { p.subs.pop() }
	return result
}

fn (mut p ItParser) local_name(mut state ItNameState, tag bool) !int {
	p.expect(`Z`)!
	p.params.clear()
	encoding := if p.peek() in [`G`, `T`] { p.special_name()! } else { p.encoding_body()! }
	p.expect(`E`)!
	mut entity := -1
	if p.eat(`s`) {
		p.discriminator()
		entity = p.make(ItNode{ kind: .string_literal })!
	} else if p.eat(`d`) {
		mut number := 1
		if !p.eat(`_`) {
			number = p.number()! + 2
			p.expect(`_`)!
		}
		name := p.name(mut state, tag)!
		entity = p.make(ItNode{ kind: .default_arg, a: name, number: number })!
	} else {
		entity = p.name(mut state, tag)!
		p.discriminator()
	}
	return p.make(ItNode{ kind: .local, a: encoding, b: entity })
}

fn (mut p ItParser) template_args(tag bool) ![]int {
	p.expect(`I`)!
	p.enter()!
	defer { p.depth-- }
	if tag { p.params.clear() }
	mut args := []int{}
	for !p.eat(`E`) {
		arg := p.template_arg()!
		args << arg
		if tag { p.params << arg }
	}
	if tag {
		mut i := 0
		for i < p.forward.len {
			id := p.forward[i]
			index := p.nodes[id].number
			if index < p.params.len {
				p.nodes[id] = ItNode{ kind: .forward, number: index, a: p.params[index] }
				p.forward[i] = p.forward.last()
				p.forward.pop()
			} else {
				i++
			}
		}
	}
	return args
}

fn (mut p ItParser) template_arg() !int {
	if p.eat(`X`) {
		expression := p.expr()!
		p.expect(`E`)!
		return expression
	}
	if p.peek() in [`J`, `I`] {
		p.pos++
		p.enter()!
		defer { p.depth-- }
		mut items := []int{}
		for !p.eat(`E`) { items << p.template_arg()! }
		return p.make(ItNode{ kind: .pack, items: items })
	}
	if p.peek() == `L` { return p.primary() }
	return p.typ()
}
