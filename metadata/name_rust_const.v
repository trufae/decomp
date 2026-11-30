// Native V translation of rustc-demangle 0.1.28 (MIT), Alex Crichton and contributors.
// See thirdparty/licenses/rustc-demangle-MIT.txt.
module metadata

import encoding.utf8

fn rust_hex_digit(digit u8) u8 {
	return if digit.is_digit() { digit - `0` } else { digit - `a` + 10 }
}

fn (mut p RustPrinter) hex_nibbles() !string {
	start := p.pos
	for !p.eat(`_`) {
		byte := p.next()!
		if !byte.is_digit() && !(byte >= `a` && byte <= `f`) {
			return error('invalid Rust hexadecimal constant')
		}
	}
	return p.input[start..p.pos - 1].clone()
}

fn rust_hex_uint(hex &string) ?u64 {
	digits := hex.trim_left('0')
	if digits.len > 16 { return none }
	mut value := u64(0)
	for digit in digits.bytes() { value = (value << 4) | u64(rust_hex_digit(digit)) }
	return value
}

fn (mut p RustPrinter) quoted(text &string, quote u8) ! {
	p.push(quote.ascii_str())!
	for character in text.runes() {
		if character == rune(quote) || character == `\\` {
			p.push('\\')!
			p.push(character.str())!
		} else if character == `\n` {
			p.push('\\n')!
		} else if character == `\r` {
			p.push('\\r')!
		} else if character == `\t` {
			p.push('\\t')!
		} else if character == 0 {
			p.push('\\0')!
		} else if character < 32 || (character >= 127 && character < 160) {
			p.push('\\u{${u32(character):x}}')!
		} else {
			p.push(character.str())!
		}
	}
	p.push(quote.ascii_str())!
}

fn (mut p RustPrinter) constant_uint(tag u8) ! {
	hex := p.hex_nibbles()!
	if value := rust_hex_uint(&hex) { p.push('${value}')! } else { p.push('0x' + hex)! }
	if !p.short {
		basic := rust_basic_type(tag) or { return error('invalid integer constant type') }
		p.push(basic)!
	}
}

fn (mut p RustPrinter) constant_string() ! {
	hex := p.hex_nibbles()!
	if hex.len % 2 != 0 { return error('odd length Rust string literal') }
	mut bytes := []u8{cap: hex.len / 2}
	for index := 0; index < hex.len; index += 2 {
		bytes << (rust_hex_digit(hex[index]) << 4) | rust_hex_digit(hex[index + 1])
	}
	text := bytes.bytestr()
	if !utf8.validate_str(text) { return error('invalid UTF8 Rust string literal') }
	p.quoted(&text, `"`)!
}

fn (mut p RustPrinter) constant(in_value bool) ! {
	p.enter()!
	defer { p.depth-- }
	tag := p.next()!
	// In a generic argument position compound const expressions require braces.
	mut compound := tag in [`e`, `Q`, `A`, `T`, `V`] || (tag == `R` && p.peek() != `e`)
	compound = compound && !in_value
	if compound { p.push('{')! }
	match tag {
		`p` { p.push('_')! }
		`h`, `t`, `m`, `y`, `o`, `j` { p.constant_uint(tag)! }
		`a`, `s`, `l`, `x`, `n`, `i` {
			if p.eat(`n`) { p.push('-')! }
			p.constant_uint(tag)!
		}
		`b` {
			hex := p.hex_nibbles()!
			value := rust_hex_uint(&hex) or { return error('invalid Rust boolean') }
			if value > 1 { return error('invalid Rust boolean') }
			p.push(if value == 0 { 'false' } else { 'true' })!
		}
		`c` {
			hex := p.hex_nibbles()!
			value := rust_hex_uint(&hex) or { return error('invalid Rust char') }
			if value > 0x10ffff || (value >= 0xd800 && value <= 0xdfff) {
				return error('invalid Rust char')
			}
			text := rune(value).str()
			p.quoted(&text, `'`)!
		}
		`e` {
			p.push('*')!
			p.constant_string()!
		}
		`R`, `Q` {
			if tag == `R` && p.eat(`e`) {
				p.constant_string()!
			} else {
				p.push(if tag == `R` { '&' } else { '&mut ' })!
				p.constant(true)!
			}
		}
		`A`, `T` {
			p.push(if tag == `A` { '[' } else { '(' })!
			mut count := 0
			for !p.eat(`E`) {
				if count > 0 { p.push(', ')! }
				p.constant(true)!
				count++
			}
			if tag == `T` && count == 1 { p.push(',')! }
			p.push(if tag == `A` { ']' } else { ')' })!
		}
		`V` {
			p.path(true)!
			shape := p.next()!
			if shape == `T` {
				p.push('(')!
				mut count := 0
				for !p.eat(`E`) {
					if count > 0 { p.push(', ')! }
					p.constant(true)!
					count++
				}
				p.push(')')!
			} else if shape == `S` {
				p.push(' { ')!
				mut count := 0
				for !p.eat(`E`) {
					if count > 0 { p.push(', ')! }
					_ = p.optional_integer(`s`)!
					name := p.ident()!
					p.push(name)!
					p.push(': ')!
					p.constant(true)!
					count++
				}
				p.push(' }')!
			} else if shape != `U` {
				return error('invalid Rust algebraic const shape')
			}
		}
		`B` {
			target := p.backref()!
			if !p.skip {
				saved := p.pos
				p.pos = target
				p.constant(in_value) or {
					p.pos = saved
					return err
				}
				p.pos = saved
			}
		}
		else { return error('unsupported Rust constant') }
	}
	if compound { p.push('}')! }
}
