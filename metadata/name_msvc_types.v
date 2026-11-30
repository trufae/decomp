// Copyright 2017-2018 Google, Mozilla; 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
// MSVC variable/function types, local template dictionaries and declarators.
module metadata

fn (mut p MsParser) qualifier() int {
	byte := p.peek()
	if byte in [`A`, `B`, `C`, `D`, `Q`, `R`, `S`, `T`] {
		p.pos++
		return if byte >= `Q` { int(byte - `Q`) } else { int(byte - `A`) }
	}
	return 0
}

fn (mut p MsParser) storage() int {
	byte := p.peek()
	if byte >= `A` && byte <= `H` {
		p.pos++
		return int(byte - `A`)
	}
	return p.qualifier()
}

fn (mut p MsParser) return_storage() !int {
	if !p.eat('?') { return 0 }
	byte := p.take()!
	if byte < `A` || byte > `D` { return error('invalid return storage') }
	return int(byte - `A`)
}

fn (mut p MsParser) function_qualifiers() !int {
	mut flags := 0
	if p.eat('E') { flags |= 64 }
	if p.eat('I') { flags |= 32 }
	if p.eat('F') { flags |= 16 }
	if p.eat('G') {
		flags |= 128
	} else if p.eat('H') {
		flags |= 256
	}
	return flags | p.qualifier()
}

fn (mut p MsParser) calling_convention() ! {
	if p.take()! !in [`A`, `B`, `C`, `E`, `G`, `I`, `J`, `M`, `Q`] {
		return error('invalid MSVC calling convention')
	}
}

fn (mut p MsParser) function_class(byte u8) !int {
	if byte < `A` || byte > `Z` { return error('invalid MSVC function class') }
	offset := int(byte - `A`)
	within := offset % 8
	mut flags := if offset >= 24 {
		8
	} else if offset < 8 {
		4
	} else if offset < 16 {
		2
	} else {
		1
	}
	if offset < 24 {
		if within in [2, 3] { flags |= 16 }
		if within >= 4 { flags |= 32 }
		if within >= 6 {
			_ = p.number()!
			flags |= 128
		}
	}
	if offset % 2 != 0 { flags |= 64 }
	return flags
}

fn (mut p MsParser) function_type(qualifiers bool) !int {
	sc := if qualifiers { p.function_qualifiers()! } else { 0 }
	p.calling_convention()!
	ret_sc := if p.eat('?') { p.storage() } else { 0 }
	ret := p.typ(ret_sc)!
	params := p.function_parameters()!
	return p.make(MsNode{ kind: .function, a: ret, items: params, sc: sc })
}

fn (mut p MsParser) member_pointer(qualifiers bool) !int {
	name := p.named(true)!
	ptr64 := if p.eat('E') { 64 } else { 0 }
	sc := if qualifiers { p.qualifier() | ptr64 } else { ptr64 }
	flags := if qualifiers { 0 } else { p.function_class(p.take()!)! }
	p.calling_convention()!
	ret_sc := p.return_storage()!
	ret := if p.eat('@') { -1 } else { p.typ(ret_sc)! }
	params := p.function_parameters()!
	return p.make(MsNode{ kind: .member_pointer, a: ret, b: name, items: params, sc: sc, flags: flags })
}

fn (mut p MsParser) pointee() !int {
	mut flags := 0
	if p.eat('E') { flags |= 64 }
	if p.eat('I') { flags |= 32 }
	if p.eat('F') { flags |= 16 }
	return p.typ(flags | p.storage())
}

fn (mut p MsParser) typ(storage int) !int {
	p.enter()!
	defer { p.depth-- }
	mut sc := storage
	if p.eat('W4') {
		name := p.named(false)!
		return p.make(MsNode{ kind: .primitive, text: 'enum', a: name, sc: sc })
	}
	if p.eat('A6') {
		inner := p.function_type(false)!
		return p.make(MsNode{ kind: .reference, a: inner, sc: sc })
	}
	if p.eat('P6') {
		inner := p.function_type(false)!
		return p.make(MsNode{ kind: .pointer, a: inner, sc: sc })
	}
	if p.eat('P8') { return p.member_pointer(true) }
	if p.eat('$') {
		if p.eat('0') { return p.make(MsNode{ kind: .constant, number: p.number()! }) }
		if p.eat('D') { return p.make(MsNode{ kind: .type_parameter, number: p.number()! }) }
		if p.eat('$BY') { return p.array() }
		if p.eat('$Q') {
			inner := p.pointee()!
			return p.make(MsNode{ kind: .rvalue_reference, a: inner, sc: sc })
		}
		if p.eat('S') || p.eat('$V') || p.eat('$Z') || p.eat('$$V') {
			return p.make(MsNode{ kind: .pack })
		}
		if p.eat('$T') { return p.make(MsNode{ kind: .nullptr }) }
		if p.eat('$A6') { return p.function_type(false) }
		if p.eat('$A8@@') { return p.function_type(true) }
		if p.eat('$Y') {
			name := p.named(true)!
			return p.make(MsNode{ kind: .primitive, a: name, sc: sc })
		}
		if p.eat('$C') {
			sc = p.qualifier()
		} else if p.peek() in [`1`, `H`, `I`, `J`] {
			p.pos++
			p.expect('?')!
			return p.member_pointer(false)
		}
	}
	if p.eat('?') { return p.make(MsNode{ kind: .type_parameter, number: -p.number()! }) }
	if p.peek().is_digit() { return p.type_reference() }
	byte := p.take()!
	if byte in [`T`, `U`, `V`] {
		name := p.named(false)!
		label := if byte == `T` {
			'union'
		} else if byte == `U` {
			'struct'
		} else {
			'class'
		}
		return p.make(MsNode{ kind: .primitive, text: label, a: name, sc: sc })
	}
	if byte in [`A`, `B`, `P`, `Q`, `R`, `S`] {
		inner := p.pointee()!
		pointer_sc := match byte {
			`B`, `R` { 2 }
			`Q` { 1 }
			`S` { 3 }
			else { sc }
		}
		return p.make(MsNode{
			kind: if byte in [`A`, `B`] {
				MsKind.reference
			} else {
				MsKind.pointer
			}
			a:    inner
			sc:   pointer_sc
		})
	}
	if byte == `Y` { return p.array() }
	label := if byte == `_` {
		match p.take()! {
			`N` { 'bool' }
			`J` { 'int64_t' }
			`K` { 'uint64_t' }
			`L` { 'int128_t' }
			`M` { 'uint128_t' }
			`W` { 'wchar_t' }
			`Q` { 'char8_t' }
			`S` { 'char16_t' }
			`U` { 'char32_t' }
			else { return error('invalid extended MSVC type') }
		}
	} else {
		match byte {
			`X` { 'void' }
			`D` { 'char' }
			`C` { 'signed char' }
			`E` { 'unsigned char' }
			`F` { 'short' }
			`G` { 'unsigned short' }
			`H` { 'int' }
			`I` { 'unsigned int' }
			`J` { 'long' }
			`K` { 'unsigned long' }
			`M` { 'float' }
			`N` { 'double' }
			`O` { 'long double' }
			else { return error('invalid MSVC primitive type') }
		}
	}
	return p.make(MsNode{ kind: .primitive, text: label, sc: sc })
}

fn (mut p MsParser) array() !int {
	dimensions := p.number()!
	if dimensions <= 0 || dimensions > 128 { return error('invalid MSVC array dimension') }
	mut lengths := []int{}
	for _ in 0 .. dimensions { lengths << p.number()! }
	mut sc := 0
	if p.eat('$$C') {
		byte := p.take()!
		sc = match byte {
			`A` { 0 }
			`B` { 1 }
			`C`, `D` { 3 }
			else { return error('invalid array storage') }
		}
	}
	mut inner := p.typ(0)!
	for index := lengths.len - 1; index >= 0; index-- {
		inner = p.make(MsNode{ kind: .array, a: inner, number: lengths[index], sc: sc })!
	}
	return inner
}

fn (mut p MsParser) parameters() ![]int {
	mut params := []int{}
	for p.peek() !in [u8(0), `@`, `Z`] {
		if p.peek().is_digit() {
			params << p.type_reference()!
			continue
		}
		start := p.pos
		typ := p.typ(0)!
		if p.pos - start > 1 { p.remember_type(typ) }
		params << typ
	}
	if p.eat('Z') {
		params << p.make(MsNode{ kind: .varargs })!
	} else if p.peek() != 0 {
		p.expect('@')!
	}
	return params
}

fn (mut p MsParser) function_parameters() ![]int {
	if p.eat('X') {
		typ := p.make(MsNode{ kind: .primitive, text: 'void' })!
		p.expect('Z')!
		return [typ]
	}
	params := p.parameters()!
	p.expect('Z')!
	return params
}
