// Native V translation of rustc-demangle (MIT), Copyright (c) 2014 Alex Crichton.
// Source: rust-lang/rustc-demangle 4023665a9bafb7cd9808033fd76fa50f83b9542c,
// version 0.1.28, the dependency used by fd-names/rust.rs.
// See thirdparty/licenses/rustc-demangle-MIT.txt.
module metadata

import encoding.punycode

struct RustPrinter {
	input string
mut:
	pos       int
	depth     int
	visits    int
	out       []u8
	short     bool
	skip      bool
	lifetimes u64
}

fn (p &RustPrinter) peek() u8 { return if p.pos < p.input.len { p.input[p.pos] } else { u8(0) } }

fn (mut p RustPrinter) eat(byte u8) bool {
	if p.peek() != byte { return false }
	p.pos++
	return true
}

fn (mut p RustPrinter) next() !u8 {
	if p.pos >= p.input.len { return error('truncated Rust name') }
	byte := p.input[p.pos]
	p.pos++
	return byte
}

fn (mut p RustPrinter) expect(byte u8) ! {
	if !p.eat(byte) { return error('invalid Rust name at ${p.pos}') }
}

fn (mut p RustPrinter) enter() ! {
	p.depth++
	p.visits++
	if p.depth > 500 || p.visits > 131072 { return error('Rust name recursion or expansion limit') }
}

fn (mut p RustPrinter) push(text string) ! {
	if p.skip { return }
	if p.out.len + text.len > 4096 { return error('Rust name output limit') }
	p.out << text.bytes()
}

fn (mut p RustPrinter) integer62() !u64 {
	if p.eat(`_`) { return 0 }
	mut value := u64(0)
	for !p.eat(`_`) {
		byte := p.next()!
		digit := if byte >= `0` && byte <= `9` {
			u64(byte - `0`)
		} else if byte >= `a` && byte <= `z` {
			u64(byte - `a`) + 10
		} else if byte >= `A` && byte <= `Z` {
			u64(byte - `A`) + 36
		} else {
			return error('invalid Rust base62 digit')
		}
		if value > (u64(0xffffffffffffffff) - digit) / 62 { return error('Rust base62 overflow') }
		value = value * 62 + digit
	}
	if value == u64(0xffffffffffffffff) { return error('Rust base62 overflow') }
	return value + 1
}

fn (mut p RustPrinter) optional_integer(tag u8) !u64 {
	if !p.eat(tag) { return 0 }
	value := p.integer62()!
	if value == u64(0xffffffffffffffff) { return error('Rust disambiguator overflow') }
	return value + 1
}

fn (mut p RustPrinter) ident() !string {
	unicode := p.eat(`u`)
	first := p.next()!
	if !first.is_digit() { return error('invalid Rust identifier length') }
	mut size := int(first - `0`)
	if size != 0 {
		for p.peek().is_digit() {
			if size > 4096 { return error('Rust identifier length limit') }
			size = size * 10 + int(p.next()! - `0`)
		}
	}
	_ = p.eat(`_`)
	if size > p.input.len - p.pos { return error('truncated Rust identifier') }
	name := p.input[p.pos..p.pos + size].clone()
	p.pos += size
	if !unicode { return name }
	last := name.last_index_u8(`_`)
	ascii := if last >= 0 { name[..last].clone() } else { '' }
	codes := if last >= 0 { name[last + 1..].clone() } else { name.clone() }
	if codes.len == 0 { return error('missing Rust punycode') }
	encoded := if ascii.len == 0 { codes.clone() } else { ascii + '-' + codes }
	// Rust's modified punycode accepts only lowercase base-36 digits; the
	// generic Punycode library also accepts uppercase, which is not this grammar.
	if codes.bytes().any(!it.is_digit() && !(it >= `a` && it <= `z`)) {
		return 'punycode{${encoded}}'
	}
	decoded := punycode.decode(encoded.clone()) or { return 'punycode{${encoded}}' }
	// Match rustc-demangle's bounded stack buffer fallback for long Unicode identifiers.
	if decoded.runes().len > 128 { return 'punycode{${encoded}}' }
	return decoded
}

fn (mut p RustPrinter) backref() !int {
	start := p.pos - 1
	index := p.integer62()!
	if index >= u64(start) { return error('forward Rust backreference') }
	return int(index)
}

fn (mut p RustPrinter) lifetime(index u64) ! {
	if p.skip { return }
	p.push("'")!
	if index == 0 {
		p.push('_')!
		return
	}
	if index > p.lifetimes { return error('unbound Rust lifetime') }
	depth := p.lifetimes - index
	if depth < 26 { p.push(u8(u64(`a`) + depth).ascii_str())! } else { p.push('_${depth}')! }
}

fn (mut p RustPrinter) binder() !u64 {
	count := p.optional_integer(`G`)!
	if p.skip { return 0 }
	if count > 4096 || count > u64(0xffffffffffffffff) - p.lifetimes {
		return error('Rust lifetime binder limit')
	}
	if count > 0 {
		p.push('for<')!
		for index in u64(0) .. count {
			if index > 0 { p.push(', ')! }
			p.lifetimes++
			p.lifetime(1)!
		}
		p.push('> ')!
	}
	return count
}

fn (mut p RustPrinter) path(in_value bool) ! {
	p.enter()!
	defer { p.depth-- }
	tag := p.next()!
	match tag {
		`C` {
			dis := p.optional_integer(`s`)!
			name := p.ident()!
			p.push(name)!
			if !p.short && dis != 0 { p.push('[${dis:x}]')! }
		}
		`N` {
			ns := p.next()!
			if !ns.is_letter() { return error('invalid Rust namespace') }
			p.path(in_value)!
			dis := p.optional_integer(`s`)!
			name := p.ident()!
			if ns >= `A` && ns <= `Z` {
				p.push('::{')!
				p.push(match ns {
					`C` { 'closure' }
					`S` { 'shim' }
					else { ns.ascii_str() }
				})!
				if name.len > 0 {
					p.push(':')!
					p.push(name)!
				}
				p.push('#${dis}}')!
			} else if name.len > 0 {
				p.push('::')!
				p.push(name)!
			}
		}
		`M`, `X`, `Y` {
			if tag != `Y` {
				_ = p.optional_integer(`s`)!
				saved := p.skip
				p.skip = true
				p.path(false) or {
					p.skip = saved
					return err
				}
				p.skip = saved
			}
			p.push('<')!
			p.typ()!
			if tag != `M` {
				p.push(' as ')!
				p.path(false)!
			}
			p.push('>')!
		}
		`I` {
			p.path(in_value)!
			if in_value { p.push('::')! }
			p.push('<')!
			mut count := 0
			for !p.eat(`E`) {
				if count > 0 { p.push(', ')! }
				p.generic_arg()!
				count++
			}
			p.push('>')!
		}
		`B` {
			target := p.backref()!
			if !p.skip {
				saved := p.pos
				p.pos = target
				p.path(in_value) or {
					p.pos = saved
					return err
				}
				p.pos = saved
			}
		}
		else { return error('invalid Rust path production') }
	}
}

fn (mut p RustPrinter) generic_arg() ! {
	if p.eat(`L`) {
		index := p.integer62()!
		p.lifetime(index)!
	} else if p.eat(`K`) {
		p.constant(false)!
	} else {
		p.typ()!
	}
}

fn rust_basic_type(tag u8) ?string {
	return match tag {
		`b` { 'bool' }
		`c` { 'char' }
		`e` { 'str' }
		`u` { '()' }
		`a` { 'i8' }
		`s` { 'i16' }
		`l` { 'i32' }
		`x` { 'i64' }
		`n` { 'i128' }
		`i` { 'isize' }
		`h` { 'u8' }
		`t` { 'u16' }
		`m` { 'u32' }
		`y` { 'u64' }
		`o` { 'u128' }
		`j` { 'usize' }
		`f` { 'f32' }
		`d` { 'f64' }
		`z` { '!' }
		`p` { '_' }
		`v` { '...' }
		else { none }
	}
}

fn rust_strip_llvm(raw &string) string {
	index := raw.index('.llvm.') or { return raw.clone() }
	mut valid := true
	for pos in index + 6 .. raw.len {
		byte := (*raw)[pos]
		if !((byte >= `A` && byte <= `F`) || byte.is_digit() || byte == `@`) { valid = false }
	}
	return if valid { (*raw)[..index].clone() } else { raw.clone() }
}

fn rust_suffix(text &string) bool {
	return text.len == 0 || (text.starts_with('.') && text.bytes().all(it >= 33 && it <= 126))
}

fn rust_v0_text(text &string, alternate bool) !string {
	if !text.starts_with('_R') || text.len < 3 || text.len > 4096 || text.bytes().any(it >= 128) {
		return error('not a bounded Rust v0 name')
	}
	clean := rust_strip_llvm(text)
	input := clean[2..].clone()
	if input.len == 0 || input[0] < `A` || input[0] > `Z` { return error('invalid Rust v0 path') }
	mut printer := RustPrinter{ input: input.clone(), short: alternate }
	printer.path(true)!
	if printer.peek() >= `A` && printer.peek() <= `Z` {
		printer.skip = true
		printer.path(false)!
		printer.skip = false
	}
	suffix := input[printer.pos..].clone()
	if !rust_suffix(&suffix) { return error('invalid Rust suffix') }
	printer.push(suffix)!
	return printer.out.bytestr()
}

fn rust_v0(text &string) !ParsedName {
	full_text := rust_v0_text(text, false)!
	short_text := rust_v0_text(text, true)!
	return ParsedName{ full: full_text, short: abbreviated_name(&short_text), ident: qualified_identifier(&short_text), scheme: 'rust_v0' }
}

fn rust_is_legacy(text &string) bool {
	end := text.index('.') or { text.len }
	if end < 20 || (*text)[end - 1] != `E` { return false }
	body := (*text)[..end - 1]
	return body.len > 19 && body[body.len - 19..].starts_with('17h') && body[body.len - 16..].bytes().all(it.is_hex_digit())
}

fn rust_legacy_component(text &string) string {
	mut pos := if text.starts_with('_$') { 1 } else { 0 }
	mut out := []u8{}
	for pos < text.len {
		if (*text)[pos..].starts_with('..') {
			out << '::'.bytes()
			pos += 2
			continue
		}
		if (*text)[pos] != `$` {
			out << (*text)[pos]
			pos++
			continue
		}
		end := text.index_after('$', pos + 1) or {
			out << (*text)[pos..].bytes()
			break
		}
		escape := (*text)[pos + 1..end]
		mut value := match escape {
			'SP' { '@' }
			'BP' { '*' }
			'RF' { '&' }
			'LT' { '<' }
			'GT' { '>' }
			'LP' { '(' }
			'RP' { ')' }
			'C' { ',' }
			else { '' }
		}
		if value.len == 0 && escape.starts_with('u') && escape.len > 1 {
			digits := escape[1..]
			if digits.bytes().all(it.is_digit() || (it >= `a` && it <= `f`)) {
				mut code := u32(0)
				for digit in digits.bytes() {
					if code > 0x10ffff { break }
					code = code * 16 + u32(if digit.is_digit() {
						digit - `0`
					} else {
						digit - `a` + 10
					})
				}
				if code >= 32 && (code < 127 || code >= 160) && code <= 0x10ffff && !(code >= 0xd800 && code <= 0xdfff) {
					value = rune(code).str()
				}
			}
		}
		if value.len == 0 {
			out << (*text)[pos..].bytes()
			break
		}
		out << value.bytes()
		pos = end + 1
	}
	return out.bytestr()
}

fn rust_legacy(text &string) !ParsedName {
	if !text.starts_with('_ZN') || text.len > 4096 || text.bytes().any(it >= 128) {
		return error('not a bounded Rust legacy name')
	}
	clean := rust_strip_llvm(text)
	mut pos := 3
	mut parts := []string{}
	for pos < clean.len && clean[pos] != `E` {
		start := pos
		mut size := 0
		for pos < clean.len && clean[pos].is_digit() {
			if size > 4096 { return error('legacy identifier length') }
			size = size * 10 + int(clean[pos] - `0`)
			pos++
		}
		if start == pos || size == 0 || size > clean.len - pos {
			return error('invalid legacy identifier')
		}
		component := clean[pos..pos + size]
		parts << rust_legacy_component(&component)
		pos += size
	}
	if pos >= clean.len || clean[pos] != `E` || parts.len == 0 {
		return error('unterminated Rust legacy name')
	}
	pos++
	suffix := clean[pos..]
	if !rust_suffix(&suffix) { return error('invalid Rust legacy suffix') }
	full := parts.clone().join('::') + suffix
	mut params := ''
	last := parts[parts.len - 1].clone()
	if last.len > 1 && last.starts_with('h') && last[1..].bytes().all(it.is_hex_digit()) {
		if last.len == 17 && suffix.len == 0 { params = last.clone() }
		parts.delete_last()
	}
	short := parts.join('::') + suffix
	if full.len > 4096 || short.len > 4096 { return error('Rust legacy output limit') }
	return ParsedName{ full: full, short: abbreviated_name(&short), ident: qualified_identifier(&short), params: params, scheme: 'rust_legacy' }
}
