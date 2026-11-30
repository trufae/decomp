// Copyright (c) 2026 Dimitri Fourny and V decomp contributors. MIT license.
// Bounded native demangling and stable identifier spelling from fd-names.
module metadata

pub struct Name {
pub:
	raw    string
	full   string
	short  string
	ident  string
	scheme string
}

pub fn identifier(text &string) string {
	mut out := []u8{cap: text.len + 8}
	mut i := 0
	for i < text.len {
		byte := (*text)[i]
		if byte == `:` && i + 1 < text.len && (*text)[i + 1] == `:` {
			out << `_`
			out << `_`
			i += 2
			for i < text.len && (*text)[i] == `_` { i++ }
			continue
		}
		if byte.is_alnum() || byte == `_` {
			out << byte
		} else if byte == `*` {
			out << '_ptr'.bytes()
		} else if byte == `&` {
			out << '_ref'.bytes()
		} else if byte == `~` {
			out << 'dtor_'.bytes()
		} else if out.len == 0 || out[out.len - 1] != `_` {
			out << `_`
		}
		i++
	}
	mut result := out.bytestr().trim_right('_')
	if result.len == 0 { return 'unnamed' }
	if result[0].is_digit() { result = '_' + result }
	if result in ['auto', 'break', 'case', 'char', 'const', 'continue', 'default', 'do', 'double',
		'else', 'enum', 'extern', 'float', 'for', 'goto', 'if', 'inline', 'int', 'long', 'register',
		'restrict', 'return', 'short', 'signed', 'sizeof', 'static', 'struct', 'switch', 'typedef',
		'union', 'unsigned', 'void', 'volatile', 'while', 'bool', 'true', 'false'] {
		result += '_'
	}
	if result.len > 240 {
		return result[..208] + '_h${fnv1a(text):08x}'
	}
	return result
}

fn fnv1a(text &string) u32 {
	mut hash := u32(0x811c9dc5)
	for byte in text.bytes() { hash = (hash ^ u32(byte)) * 0x01000193 }
	return hash
}

// Unsupported or malformed productions keep the original spelling. Bounds are
// deliberate: adversarial mangled names must not consume unbounded stack/memory.
pub fn demangle(raw &string) Name {
	mut text := raw.clone()
	mut decoration := ''
	if text.starts_with('__imp_') {
		decoration = '__imp_'
		text = text[6..].clone()
	}
	if text.starts_with('__Z') || text.starts_with('__R') { text = text[1..].clone() }
	if !text.starts_with('?') {
		if at := text.index('@') { text = text[..at].clone() }
	}
	if text.starts_with('_Z') && text.len <= 16384 {
		if parsed := itanium(&text) {
			full := decoration + parsed.full
			short := decoration + parsed.short
			return Name{ raw: raw.clone(), full: full, short: short.clone(), ident: identifier(&short), scheme: parsed.scheme.clone() }
		}
	}
	if text.starts_with('?') && text.len <= 1024 {
		if short := msvc_name(&text) {
			name := decoration + short
			return Name{ raw: raw.clone(), full: name.clone(), short: name.clone(), ident: identifier(&name), scheme: 'msvc' }
		}
	}
	if text.starts_with('_R') && text.len <= 4096 {
		mut parser := NameParser{ text: text.clone(), pos: 2 }
		if short := parser.rust_path(0) {
			return Name{ raw: raw.clone(), full: short.clone(), short: short.clone(), ident: identifier(&short), scheme: 'rust_v0' }
		}
	}
	name := decoration + text
	return Name{ raw: raw.clone(), full: raw.clone(), short: name.clone(), ident: identifier(&name), scheme: 'plain' }
}

pub fn rtti_name(raw &string) ?string {
	if raw.len == 0 || raw.len > 16384 { return none }
	if raw.starts_with('.?AV') || raw.starts_with('.?AU') {
		text := raw[4..].clone()
		parts := text.split('@').filter(it.len > 0)
		if parts.len == 0 { return none }
		return parts.reverse().join('::')
	}
	text := if (*raw)[0] == `*` { raw[1..].clone() } else { raw.clone() }
	mut parser := NameParser{ text: text }
	name := parser.typ(0) or { return none }
	if parser.pos != parser.text.len { return none }
	return name
}

struct ParsedName {
	full   string
	short  string
	scheme string
}

struct NameParser {
	text string
mut:
	pos        int
	subs       []string
	templates  []string
	qualifiers string
}

fn (p &NameParser) peek() u8 { return if p.pos < p.text.len { p.text[p.pos] } else { u8(0) } }

fn (mut p NameParser) take(byte u8) bool {
	if p.peek() != byte { return false }
	p.pos++
	return true
}

fn (mut p NameParser) number() !int {
	start := p.pos
	mut value := 0
	for p.peek().is_digit() {
		if value > 1000000 { return error('mangled name length exceeds bounds') }
		value = value * 10 + int(p.peek() - `0`)
		p.pos++
	}
	if p.pos == start { return error('expected length in mangled name') }
	return value
}

fn (mut p NameParser) source_name() !string {
	length := p.number()!
	if length <= 0 || length > p.text.len - p.pos {
		return error('source name exceeds mangled name')
	}
	text := p.text[p.pos..p.pos + length].clone()
	p.pos += length
	return text
}

fn (mut p NameParser) substitution() !string {
	if !p.take(`S`) { return error('expected substitution') }
	if p.take(`_`) {
		if p.subs.len == 0 { return error('invalid substitution') }
		return p.subs[0].clone()
	}
	code := p.peek()
	if code in [`t`, `a`, `b`, `s`, `i`, `o`, `d`] {
		p.pos++
		return match code {
			`t` { 'std' }
			`a` { 'std::allocator' }
			`b` { 'std::basic_string' }
			`s` { 'std::string' }
			`i` { 'std::istream' }
			`o` { 'std::ostream' }
			else { 'std::iostream' }
		}
	}
	mut number := 0
	mut digits := 0
	for p.peek() != `_` && p.peek() != 0 {
		byte := p.peek()
		value := if byte.is_digit() {
			int(byte - `0`)
		} else if byte >= `A` && byte <= `Z` {
			int(byte - `A`) + 10
		} else {
			return error('invalid substitution index')
		}
		if number > 32768 { return error('substitution limit exceeded') }
		number = number * 36 + value
		digits++
		p.pos++
	}
	if !p.take(`_`) || digits == 0 || number + 1 >= p.subs.len {
		return error('substitution index is out of range')
	}
	return p.subs[number + 1].clone()
}

fn (mut p NameParser) component(previous &string, depth int) !string {
	if depth > 96 { return error('mangled name recursion limit') }
	mut name := ''
	if p.peek().is_digit() {
		name = p.source_name()!
	} else if p.peek() == `S` {
		name = p.substitution()!
	} else if p.peek() in [`C`, `D`] && p.pos + 1 < p.text.len && p.text[p.pos + 1].is_digit() {
		if previous.len == 0 { return error('constructor without class') }
		dtor := p.peek() == `D`
		p.pos += 2
		mut class := previous.all_after_last('::')
		if at := class.index('<') { class = class[..at].clone() }
		name = if dtor { '~' + class } else { class.clone() }
	} else {
		if p.pos + 2 > p.text.len { return error('truncated operator name') }
		code := p.text[p.pos..p.pos + 2].clone()
		p.pos += 2
		if code == 'cv' {
			name = 'operator ' + p.typ(depth + 1)!
		} else {
			name = operator_name(&code) or { return error('unsupported operator name') }
		}
	}
	if p.peek() == `I` {
		p.subs << name.clone()
		args := p.arguments(depth + 1)!
		name += '<' + args.join(', ') + '>'
	}
	for p.take(`B`) { _ = p.source_name()! }
	if name.len > 4096 { return error('demangled output limit') }
	return name
}

fn (mut p NameParser) name(depth int) !string {
	if depth > 96 { return error('mangled name recursion limit') }
	if p.take(`N`) {
		for p.peek() in [`K`, `V`, `r`, `R`, `O`] {
			p.qualifiers += match p.peek() {
				`K` { ' const' }
				`V` { ' volatile' }
				`R` { ' &' }
				`O` { ' &&' }
				else { '' }
			}
			p.pos++
		}
		mut result := ''
		mut count := 0
		for p.peek() != `E` {
			if p.peek() == 0 || count > 128 { return error('unterminated nested name') }
			part := p.component(&result, depth + 1)!
			if result.len != 0 { result += '::' }
			result += part
			if p.peek() != `E` { p.subs << result.clone() }
			count++
		}
		p.pos++
		return result
	}
	if p.take(`Z`) {
		function := p.name(depth + 1)!
		for p.peek() != `E` && p.peek() != 0 { _ = p.typ(depth + 1)! }
		if !p.take(`E`) { return error('unterminated local name') }
		entity := p.name(depth + 1)!
		if p.take(`_`) {
			for p.peek().is_digit() { p.pos++ }
		}
		return function + '()::' + entity
	}
	if p.text[p.pos..].starts_with('St') {
		p.pos += 2
		empty := ''
		return 'std::' + p.component(&empty, depth + 1)!
	}
	empty := ''
	return p.component(&empty, depth + 1)
}

fn (mut p NameParser) arguments(depth int) ![]string {
	if !p.take(`I`) { return error('expected template argument list') }
	mut args := []string{}
	for p.peek() != `E` {
		if args.len >= 128 || p.peek() == 0 { return error('template argument limit') }
		if p.take(`L`) {
			_ = p.typ(depth + 1)!
			negative := p.take(`n`)
			start := p.pos
			for p.peek() != `E` && p.peek() != 0 { p.pos++ }
			if !p.take(`E`) { return error('unterminated template literal') }
			literal := p.text[start..p.pos - 1].clone()
			args << if negative { '-' + literal } else { literal.clone() }
		} else {
			args << p.typ(depth + 1)!
		}
	}
	p.pos++
	for arg in args { p.templates << arg.clone() }
	return args
}

fn (mut p NameParser) typ(depth int) !string {
	if depth > 96 { return error('mangled type recursion limit') }
	code := p.peek()
	if code == 0 { return error('truncated mangled type') }
	p.pos++
	builtin := match code {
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
	if builtin.len != 0 { return builtin }
	mut value := ''
	match code {
		`P`, `R`, `O`, `K`, `V`, `r` {
			inner := p.typ(depth + 1)!
			value = inner + match code {
				`P` { '*' }
				`R` { '&' }
				`O` { '&&' }
				`K` { ' const' }
				`V` { ' volatile' }
				else { ' restrict' }
			}
		}
		`A` {
			mut size := ''
			for p.peek().is_digit() {
				size += p.peek().ascii_str()
				p.pos++
			}
			if !p.take(`_`) { return error('unsupported array bound') }
			value = p.typ(depth + 1)! + ' [' + size + ']'
		}
		`T` {
			mut index := 0
			if !p.take(`_`) {
				index = p.number()! + 1
				if !p.take(`_`) { return error('invalid template parameter') }
			}
			return if index < p.templates.len { p.templates[index].clone() } else { 'T${index}' }
		}
		`S` {
			p.pos--
			value = p.substitution()!
			if p.peek() == `I` {
				args := p.arguments(depth + 1)!
				value += '<' + args.join(', ') + '>'
			}
		}
		`F` {
			_ = p.take(`Y`)
			result := p.typ(depth + 1)!
			mut args := []string{}
			for p.peek() != `E` {
				if args.len > 128 { return error('too many function parameters') }
				args << p.typ(depth + 1)!
			}
			p.pos++
			if args.len == 1 && args[0] == 'void' { args.clear() }
			value = result + ' (' + args.join(', ') + ')'
		}
		`D` {
			extended := p.peek()
			p.pos++
			return match extended {
				`a` { 'auto' }
				`c` { 'decltype(auto)' }
				`n` { 'decltype(nullptr)' }
				`s` { 'char16_t' }
				`i` { 'char32_t' }
				`u` { 'char8_t' }
				else { return error('unsupported extended C++ type') }
			}
		}
		`M` {
			class := p.typ(depth + 1)!
			value = p.typ(depth + 1)! + ' ' + class + '::*'
		}
		else {
			p.pos--
			value = p.name(depth + 1)!
		}
	}
	if value.len > 4096 || p.subs.len > 32768 { return error('demangled output limit') }
	p.subs << value.clone()
	return value
}

fn itanium(text &string) !ParsedName {
	mut p := NameParser{ text: text.clone(), pos: 2 }
	mut special := ''
	for prefix in ['TV', 'TT', 'TI', 'TS', 'GV'] {
		if p.text[p.pos..].starts_with(prefix) {
			p.pos += 2
			special = match prefix {
				'TV' { 'vtable for ' }
				'TT' { 'VTT for ' }
				'TI' { 'typeinfo for ' }
				'TS' { 'typeinfo name for ' }
				else { 'guard variable for ' }
			}
			break
		}
	}
	short := p.name(0)!
	if special.len != 0 {
		if p.pos != p.text.len { return error('unconsumed special name') }
		return ParsedName{ full: special + short, short: special + short, scheme: 'itanium' }
	}
	// A Rust legacy hash is a distinct final component of an otherwise Itanium name.
	last := short.all_after_last('::')
	if last.len == 17 && last[0] == `h` && last[1..].bytes().all(it.is_hex_digit()) && p.pos == p.text.len {
		rust := short[..short.len - 19].replace('$LT$', '<').replace('$GT$', '>').replace('$SP$', '@').replace('$RF$', '&').replace('$C$', ',').replace('$u20$', ' ').replace('..', '::')
		return ParsedName{ full: short, short: rust, scheme: 'rust_legacy' }
	}
	mut args := []string{}
	for p.pos < p.text.len && p.peek() != `.` {
		if args.len >= 128 { return error('parameter count limit') }
		args << p.typ(0)!
	}
	if args.len == 1 && args[0] == 'void' { args.clear() }
	mut full := short.clone()
	if p.pos > 2 && (args.len > 0 || text.ends_with('v') || p.qualifiers.len != 0) {
		full += '(' + args.join(', ') + ')' + p.qualifiers
	}
	if p.pos < p.text.len { full += ' [clone ' + p.text[p.pos..] + ']' }
	return ParsedName{ full: full, short: short, scheme: 'itanium' }
}

fn operator_name(code &string) ?string {
	value := match *code {
		'nw' { 'new' }
		'na' { 'new[]' }
		'dl' { 'delete' }
		'da' { 'delete[]' }
		'ps' { '+' }
		'ng' { '-' }
		'ad' { '&' }
		'de' { '*' }
		'co' { '~' }
		'pl' { '+' }
		'mi' { '-' }
		'ml' { '*' }
		'dv' { '/' }
		'rm' { '%' }
		'an' { '&' }
		'or' { '|' }
		'eo' { '^' }
		'aS' { '=' }
		'pL' { '+=' }
		'mI' { '-=' }
		'mL' { '*=' }
		'dV' { '/=' }
		'rM' { '%=' }
		'aN' { '&=' }
		'oR' { '|=' }
		'eO' { '^=' }
		'ls' { '<<' }
		'rs' { '>>' }
		'lS' { '<<=' }
		'rS' { '>>=' }
		'eq' { '==' }
		'ne' { '!=' }
		'lt' { '<' }
		'gt' { '>' }
		'le' { '<=' }
		'ge' { '>=' }
		'nt' { '!' }
		'aa' { '&&' }
		'oo' { '||' }
		'pp' { '++' }
		'mm' { '--' }
		'cm' { ',' }
		'pm' { '->*' }
		'pt' { '->' }
		'cl' { '()' }
		'ix' { '[]' }
		'ss' { '<=>' }
		else { return none }
	}
	return 'operator' + value
}

fn msvc_name(text &string) ?string {
	if !text.starts_with('?') || !text.contains('@@') { return none }
	mut pos := 1
	mut special := ''
	if text.starts_with('??_7') {
		pos = 4
		special = 'vftable'
	} else if text.starts_with('??_8') {
		pos = 4
		special = 'vbtable'
	} else if text.starts_with('??0') {
		pos = 3
		special = 'ctor'
	} else if text.starts_with('??1') {
		pos = 3
		special = 'dtor'
	} else if text.starts_with('??') {
		return none
	}
	end := text.index_after('@@', pos) or { return none }
	parts := (*text)[pos..end].split('@')
	if parts.len == 0 || parts.any(it.len == 0 || it.starts_with('?')) { return none }
	if special.len != 0 {
		class := parts.reverse().join('::')
		return match special {
			'ctor' { class + '::' + parts[0] }
			'dtor' { class + '::~' + parts[0] }
			else { class + '::' + special }
		}
	}
	if parts.len == 1 { return parts[0].clone() }
	scopes := parts[1..].reverse()
	return scopes.join('::') + '::' + parts[0]
}

fn (mut p NameParser) rust_ident() !string {
	if p.take(`s`) {
		for p.peek() != `_` && p.peek() != 0 { p.pos++ }
		if !p.take(`_`) { return error('invalid Rust disambiguator') }
	}
	if p.take(`u`) { return error('punycode Rust identifier is unsupported') }
	n := p.number()!
	_ = p.take(`_`)
	if n > p.text.len - p.pos { return error('truncated Rust identifier') }
	name := p.text[p.pos..p.pos + n].clone()
	p.pos += n
	return name
}

fn (mut p NameParser) rust_path(depth int) !string {
	if depth > 96 { return error('Rust path recursion limit') }
	code := p.peek()
	p.pos++
	match code {
		`C` { return p.rust_ident() }
		`N` {
			if p.peek() == 0 { return error('truncated Rust namespace') }
			namespace := p.peek()
			p.pos++
			parent := p.rust_path(depth + 1)!
			name := p.rust_ident()!
			return parent + '::' + if namespace == `C` { '{closure}' } else { name.clone() }
		}
		`I` {
			path := p.rust_path(depth + 1)!
			mut args := []string{}
			for !p.take(`E`) {
				if args.len >= 128 || p.peek() == 0 { return error('Rust template limit') }
				args << p.rust_path(depth + 1)!
			}
			return path + '<' + args.join(', ') + '>'
		}
		else { return error('unsupported Rust path production') }
	}
}
