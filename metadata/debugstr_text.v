// Strict source-location and function-text grammars from fd-names/strnames/text.rs.
module metadata

pub const max_source_text = 1024

pub struct SourcePath implements IClone {
pub:
	path           string
	line           u32
	implementation bool
}

pub struct FunctionText implements IClone {
pub:
	qualified   string
	params      string
	return_type string
}

pub fn source_path(text &string) ?SourcePath {
	if text.len == 0 || text.len > max_source_text || text.starts_with(' ') || text.ends_with(' ') {
		return none
	}
	mut path_end := text.len
	mut line := u32(0)
	if text.ends_with(')') {
		if open := text.last_index('(') {
			digits := text[open + 1..text.len - 1]
			if value := source_line(&digits) {
				path_end = open
				line = value
			}
		}
	}
	if line == 0 {
		if colon := text.last_index(':') {
			digits := text[colon + 1..]
			if value := source_line(&digits) {
				path_end = colon
				line = value
			}
		}
	}
	start := if text.starts_with('./') { 2 } else { 0 }
	if path_end <= start { return none }
	path := text[start..path_end]
	for c in path.bytes() { if !c.is_alnum() && c !in '_-./\\:+~@ '.bytes() { return none } }
	dot := path.last_index('.') or { return none }
	ext := path[dot + 1..]
	mut stem_start := 0
	for i in 0 .. dot { if path[i] in [u8(`/`), `\\`] { stem_start = i + 1 } }
	mut has_alnum := false
	for i in stem_start .. dot {
		if path[i].is_alnum() {
			has_alnum = true
			break
		}
	}
	if !has_alnum { return none }
	implementation := ext in ['c', 'cc', 'cp', 'cpp', 'cxx', 'c++', 'm', 'mm', 'cu', 'rs', 'zig']
	if !implementation && ext !in ['h', 'hh', 'hpp', 'hxx', 'h++', 'inl', 'inc', 'ipp', 'tcc',
		'tpp'] {
		return none
	}
	return SourcePath{ path: path.clone(), line: line, implementation: implementation }
}

fn source_line(digits &string) ?u32 {
	if digits.len == 0 || digits.len > 7 { return none }
	mut value := u32(0)
	for i in 0 .. digits.len {
		c := (*digits)[i]
		if c < `0` || c > `9` { return none }
		value = value * 10 + u32(c - `0`)
	}
	if value == 0 { return none }
	return value
}

pub fn (f &FunctionText) method() string {
	parts := source_components(&f.qualified)
	return if parts.len > 0 { parts[parts.len - 1].clone() } else { f.qualified.clone() }
}

pub fn (f &FunctionText) scope() ?string {
	parts := source_components(&f.qualified)
	if parts.len < 2 { return none }
	last_len := parts[parts.len - 1].len
	return f.qualified[..f.qualified.len - last_len - 2].clone()
}

pub fn function_text(raw &string) ?FunctionText {
	if raw.len == 0 || raw.len > max_source_text { return none }
	for i in 0 .. raw.len {
		c := (*raw)[i]
		if c < 0x20 || c >= 0x7f || c in [u8(`"`), `\\`] { return none }
	}
	trimmed := raw.trim_space()
	mut text := trimmed.clone()
	if text.ends_with(']') {
		if at := text.last_index(' [') {
			if text[at..].starts_with(' [with ') || text[at..].contains(' = ') {
				text = text[..at].trim_right(' ').clone()
			}
		}
	}
	open := source_parameter_list(&text) or { -1 }
	head := if open >= 0 { text[..open].trim_right(' ') } else { text.clone() }
	params := if open >= 0 { text[open..].trim_space() } else { '' }
	if params.len > 0 && !source_valid_chars(&params, ' _:*&<>,()[]{}.=#~-+') { return none }
	start := source_return_split(&head)
	if start < 0 || start >= head.len { return none }
	qualified := head[start..].trim_space()
	ret := head[..start].trim_space()
	if ret.len > 0 && (params.len == 0 || ret.fields().len > 8 || !source_valid_chars(&ret, ' _:*&<>,()[]')) {
		return none
	}
	if !source_valid_qualified(&qualified) { return none }
	if params.len > 0 && ret.len == 0 && source_components(&qualified).len < 2 { return none }
	return FunctionText{ qualified: qualified, params: params, return_type: ret }
}

fn source_valid_chars(text &string, allowed string) bool {
	for i in 0 .. text.len {
		c := (*text)[i]
		if !c.is_alnum() && !allowed.bytes().contains(c) { return false }
	}
	return true
}

fn source_operator_at(text &string, at int) bool {
	if at < 0 || at + 8 > text.len || text[at..at + 8] != 'operator' { return false }
	if at > 0 && (*text)[at - 1] !in [u8(`:`), ` `] { return false }
	return at + 8 == text.len || (!(*text)[at + 8].is_alnum() && (*text)[at + 8] != `_`)
}

fn source_operator_symbol(text &string, start int) int {
	mut at := start
	for at < text.len && (*text)[at] == ` ` { at++ }
	for symbol in ['()', '[]', '<<=', '>>=', '<=>', '->*', '->', '&&', '||', '++', '--', '<<',
		'>>', '==', '!=', '<=', '>=', '+=', '-=', '*=', '/=', '%=', '&=', '|=', '^=', '+', '-',
		'*', '/', '%', '&', '|', '^', '~', '!', '=', '<', '>', ','] {
		if at + symbol.len <= text.len && text[at..at + symbol.len] == symbol {
			return at + symbol.len - start
		}
	}
	return 0
}

fn source_parameter_list(text &string) ?int {
	mut depth := 0
	mut at := 0
	mut open_at := 0
	mut last_open := -1
	mut last_close := -1
	for at < text.len {
		if depth == 0 && source_operator_at(text, at) {
			at += 8 + source_operator_symbol(text, at + 8)
			continue
		}
		c := (*text)[at]
		if c in [u8(`(`), `<`, `[`, `{`] {
			if depth == 0 { open_at = at }
			depth++
		} else if c in [u8(`)`), `>`, `]`, `}`] {
			depth--
			if depth < 0 { return none }
			if depth == 0 && c == `)` && (*text)[open_at] == `(` {
				last_open = open_at
				last_close = at
			}
		}
		at++
	}
	if depth != 0 || last_open <= 0 { return none }
	rest := text[last_close + 1..].trim_space()
	for qualifier in rest.split(' ') {
		if qualifier !in ['', 'const', 'volatile', '&', '&&', 'noexcept', 'override', 'final',
			'restrict'] {
			return none
		}
	}
	return last_open
}

fn source_return_split(head &string) int {
	mut depth := 0
	mut word := 0
	mut operator_word := -1
	mut at := 0
	for at < head.len {
		if depth == 0 && source_operator_at(head, at) {
			if operator_word < 0 { operator_word = word }
			at += 8 + source_operator_symbol(head, at + 8)
			continue
		}
		c := (*head)[at]
		if c in [u8(`(`), `<`, `[`, `{`, 96] {
			depth++
		} else if c in [u8(`)`), `>`, `]`, `}`, 39] {
			depth--
		} else if c == ` ` && depth == 0 && operator_word < 0 {
			word = at + 1
		}
		at++
	}
	return if operator_word >= 0 { operator_word } else { word }
}

fn source_components(name &string) []string {
	mut out := []string{}
	mut depth := 0
	mut start := 0
	mut at := 0
	for at < name.len {
		if depth == 0 && source_operator_at(name, at) {
			at += 8 + source_operator_symbol(name, at + 8)
			continue
		}
		c := (*name)[at]
		if c in [u8(`(`), `<`, `[`, `{`, 96] {
			depth++
		} else if c in [u8(`)`), `>`, `]`, `}`, 39] {
			depth--
		} else if c == `:` && depth == 0 && at + 1 < name.len && (*name)[at + 1] == `:` {
			out << name[start..at].clone()
			at += 2
			start = at
			continue
		}
		at++
	}
	out << name[start..].clone()
	return out
}

fn source_identifier(text &string) bool {
	if text.len == 0 || (!(*text)[0].is_letter() && (*text)[0] !in [u8(`_`), `$`]) { return false }
	for i in 1 .. text.len {
		if !(*text)[i].is_alnum() && (*text)[i] !in [u8(`_`), `$`] { return false }
	}
	return true
}

fn source_balanced(text &string, open u8, close u8) bool {
	if text.len == 0 || (*text)[0] != open || (*text)[text.len - 1] != close { return false }
	mut depth := 0
	for i in 0 .. text.len {
		if (*text)[i] == open {
			depth++
		} else if (*text)[i] == close {
			depth--
			if depth == 0 && i + 1 != text.len { return false }
		}
	}
	return depth == 0
}

fn source_valid_component(c &string) bool {
	if c.len == 0 { return false }
	if *c in ['(anonymous namespace)', "`anonymous namespace'", '<unnamed>', '{anonymous}',
		'(anonymous class)', '(anonymous struct)', '(anonymous union)', '(lambda)'] {
		return true
	}
	if (c.starts_with('<lambda') && c.ends_with('>')) || (c.starts_with('{lambda') && c.ends_with('}')) {
		return true
	}
	if c.starts_with('operator') {
		return source_valid_operator_component(c)
	}
	if open := c.index('(') {
		name := c[..open]
		params := c[open..]
		if source_identifier(&name) && source_balanced(&params, `(`, `)`) && source_valid_chars(&params, ' _:*&<>,()[]{}.=#~-+') {
			return true
		}
	}
	base := if c.starts_with('~') { c[1..].clone() } else { c.clone() }
	if open := base.index('<') { return source_valid_template_component(&base, open) }
	return source_identifier(&base)
}

// Keep the owning substring in one unconditional cleanup scope. The grammar
// helpers borrow it through both symbolic and conversion-operator branches.
fn source_valid_operator_component(component &string) bool {
	rest := component[8..].trim_left(' ')
	return source_valid_operator_rest(&rest)
}

fn source_valid_operator_rest(rest &string) bool {
	symbol := source_operator_symbol(rest, 0)
	if symbol > 0 { return source_valid_operator_suffix(rest, symbol) }
	return rest.len > 0 && source_valid_chars(rest, ' _:*&<>,[]') && ((*rest)[0].is_letter() || (*rest)[0] == `_`)
}

fn source_valid_operator_suffix(rest &string, symbol int) bool {
	after := rest[symbol..].trim_space()
	return after.len == 0 || source_balanced(&after, `<`, `>`)
}

fn source_valid_qualified(name &string) bool {
	if name.contains('::::') || name.starts_with('::') || name.ends_with('::') { return false }
	parts := source_components(name)
	for part in parts {
		trimmed := part.trim_space()
		if !source_valid_component(&trimmed) { return false }
	}
	return true
}

fn source_valid_template_component(base &string, open int) bool {
	name := base[..open]
	args := base[open..]
	return source_identifier(&name) && source_balanced(&args, `<`, `>`)
}
