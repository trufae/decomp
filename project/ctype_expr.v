module project

fn (mut p CTypeParser) extent(depth int) !u64 {
	value := p.expression(0, depth)!
	if value < 0 || value > 0xffffffff {
		return p.failure('size, offset, or array count must be in 0..0xffffffff')
	}
	return u64(value)
}

fn cexpr_precedence(op &string) int {
	return match *op {
		'|' { 1 }
		'^' { 2 }
		'&' { 3 }
		'<<', '>>' { 4 }
		'+', '-' { 5 }
		'*', '/', '%' { 6 }
		else { -1 }
	}
}

fn (mut p CTypeParser) expression(minimum int, depth int) !i64 {
	if depth > 32 { return p.failure('constant-expression nesting exceeds 32 levels') }
	mut left := p.expression_atom(depth + 1)!
	for {
		op := p.word()
		precedence := cexpr_precedence(&op)
		if precedence < minimum { break }
		p.pos++
		right := p.expression(precedence + 1, depth + 1)!
		left = cexpr_binary(left, &op, right) or { return p.failure(err.msg()) }
	}
	return left
}

fn (mut p CTypeParser) expression_atom(depth int) !i64 {
	if depth > 32 { return p.failure('constant-expression nesting exceeds 32 levels') }
	if p.take('(') {
		value := p.expression(0, depth + 1)!
		p.expect(')')!
		return value
	}
	if p.take('+') { return p.expression_atom(depth + 1) }
	if p.take('-') {
		// The positive spelling of INT64_MIN is one larger than INT64_MAX.
		if p.word() in ['9223372036854775808', '0x8000000000000000', '0X8000000000000000'] {
			p.pos++
			return i64(-9223372036854775807 - 1)
		}
		value := p.expression_atom(depth + 1)!
		if value == i64(-9223372036854775807 - 1) {
			return p.failure('constant negation overflows')
		}
		return -value
	}
	if p.take('~') { return ~p.expression_atom(depth + 1)! }
	if p.take('!') { return if p.expression_atom(depth + 1)! == 0 { i64(1) } else { i64(0) } }
	if p.take('sizeof') {
		p.expect('(')!
		spec := p.specifiers(depth + 1)!
		decl := p.declarator(true, depth + 1)!
		id := p.apply(spec, &decl)!
		p.expect(')')!
		return i64(ctype_size_now(mut p.lib, id)!)
	}
	if p.pos >= p.tokens.len { return p.failure('expected integer constant') }
	if p.tokens[p.pos].kind == .integer {
		word := p.word()
		p.pos++
		return ctype_integer(&word) or { return p.failure(err.msg()) }
	}
	if p.tokens[p.pos].kind == .ident {
		name := p.qualified_name(true)!
		if name !in p.lib.constants { return p.failure('unknown constant ${name}') }
		return p.lib.constants[name]
	}
	return p.failure('expected integer constant expression')
}

fn cexpr_binary(a i64, op &string, b i64) !i64 {
	maximum := i64(9223372036854775807)
	minimum := i64(-9223372036854775807 - 1)
	match *op {
		'+' {
			if (b > 0 && a > maximum - b) || (b < 0 && a < minimum - b) {
				return error('constant addition overflows')
			}
			return a + b
		}
		'-' {
			if (b > 0 && a < minimum + b) || (b < 0 && a > maximum + b) {
				return error('constant subtraction overflows')
			}
			return a - b
		}
		'*' {
			if a == 0 || b == 0 { return 0 }
			if (a > 0 && b > 0 && a > maximum / b) || (a > 0 && b < 0 && b < minimum / a) || (a < 0 && b > 0 && a < minimum / b) || (a < 0 && b < 0 && a < maximum / b) {
				return error('constant multiplication overflows')
			}
			return a * b
		}
		'/', '%' {
			if b == 0 { return error('division by zero in constant expression') }
			if a == minimum && b == -1 { return error('constant division overflows') }
			return if *op == '/' { a / b } else { a % b }
		}
		'<<', '>>' {
			if b < 0 || b >= 64 { return error('shift count must be in 0..63') }
			if *op == '>>' { return a >> int(b) }
			value := a << int(b)
			if value >> int(b) != a { return error('constant shift overflows') }
			return value
		}
		'&' { return a & b }
		'^' { return a ^ b }
		'|' { return a | b }
		else { return error('unsupported constant operator') }
	}
}
