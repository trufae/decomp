// Copyright (c) 2026 Dimitri Fourny and contributors. SPDX-License-Identifier: MIT
// Native fd-names dispatch, format decorations and stable identifier spelling.
module metadata

import encoding.utf8
import image

pub struct Name {
pub:
	raw    string
	full   string
	short  string
	ident  string
	scheme string
	params string
	kind   u32
}

struct ParsedName {
	full   string
	short  string
	scheme string
	ident  string
	params string
	kind   u32
}

pub fn (name &Name) kind_names() []string {
	labels := ['function', 'ctor', 'dtor', 'operator', 'conversion', 'vtable', 'vtt', 'typeinfo',
		'typeinfo-name', 'thunk', 'guard', 'tls', 'lambda', 'local', 'clone', 'template', 'truncated',
		'import-slot', 'string']
	mut out := []string{}
	for index, label in labels { if name.kind & (u32(1) << index) != 0 { out << label.clone() } }
	return out
}

pub fn identifier(text &string) string {
	mut result := qualified_identifier(text)
	if result.len == 0 { return 'unnamed' }
	if result[0].is_digit() { result = '_' + result }
	if result in ['auto', 'break', 'case', 'char', 'const', 'continue', 'default', 'do', 'double',
		'else', 'enum', 'extern', 'float', 'for', 'goto', 'if', 'inline', 'int', 'long', 'register',
		'restrict', 'return', 'short', 'signed', 'sizeof', 'static', 'struct', 'switch', 'typedef',
		'union', 'unsigned', 'void', 'volatile', 'while', 'bool', 'true', 'false'] {
		result += '_'
	}
	if result.len > 240 { return result[..208] + '_h${fnv1a(text):08x}' }
	return result
}

fn fnv1a(text &string) u32 {
	mut hash := u32(0x811c9dc5)
	for byte in text.bytes() { hash = (hash ^ u32(byte)) * 0x01000193 }
	return hash
}

pub fn split_name_version(name &string) (string, string) {
	if at := name.index('@') {
		if at > 0 { return (*name)[..at].clone(), (*name)[at..].clone() }
	}
	return name.clone(), ''
}

pub fn canonical_name(raw &string, format image.Format) string {
	if format == .elf && !raw.starts_with('?') {
		base, _ := split_name_version(raw)
		return base
	}
	if format == .macho && raw.starts_with('_') { return (*raw)[1..].clone() }
	return raw.clone()
}

// The format-aware entry point is used by image-backed symbol consumers. The
// convenience entry point also recognizes Mach-O mangled and PE import prefixes.
pub fn demangle(raw &string) Name {
	format := if raw.starts_with('__Z') || raw.starts_with('__R') {
		image.Format.macho
	} else if raw.starts_with('__imp_') || raw.starts_with('?') {
		image.Format.pe
	} else {
		image.Format.elf
	}
	return demangle_for(raw, format)
}

fn demangle_base(text &string) !ParsedName {
	if text.starts_with('_ZN') && rust_is_legacy(text) { return rust_legacy(text) }
	if text.starts_with('_Z') { return itanium_tree(text) }
	if text.starts_with('_R') { return rust_v0(text) }
	if text.starts_with('?') && text.len <= 16384 {
		return msvc_demangle(text)
	}
	return error('not a supported mangled name')
}

pub fn demangle_for(raw &string, format image.Format) Name {
	mut text := if format == .macho && raw.starts_with('_') {
		(*raw)[1..].clone()
	} else {
		raw.clone()
	}
	import_slot := format == .pe && text.starts_with('__imp_')
	if import_slot { text = text[6..].clone() }
	base, version := if format == .elf && !text.starts_with('?') {
		split_name_version(&text)
	} else {
		text.clone(), ''
	}
	parsed := demangle_base(&base) or {
		mut spelling := NameSpelling{}
		spelling.word(&base)
		ParsedName{ full: base.clone(), short: base.clone(), ident: spelling.out.bytestr(), scheme: 'plain' }
	}
	mut full := parsed.full.clone()
	mut kind := parsed.kind
	if full.len > 4099 {
		mut end := 4096
		for end > 0 && full[end] & 0xc0 == 0x80 { end-- }
		full = full[..end] + '…'
		kind |= 65536
	}
	full += version
	mut short := parsed.short.clone()
	mut ident := parsed.ident.clone()
	if import_slot {
		full = '__imp_' + full
		short = '__imp_' + short
		ident = '__imp_' + ident
		kind |= 131072
	}
	if ident.len == 0 { ident = 'x' }
	if ident[0].is_digit() { ident = '_' + ident }
	return Name{ raw: raw.clone(), full: full, short: short, ident: ident, scheme: parsed.scheme.clone(), params: parsed.params.clone(), kind: kind }
}

pub fn rtti_class_name(raw &string) ?Name {
	if raw.len == 0 || raw.len > 16384 || !utf8.validate_str(*raw) { return none }
	if raw.starts_with('.?A') {
		full := msvc_rtti_name(raw)?
		mut ident := qualified_identifier(&full)
		if ident.len > 0 && ident[0].is_digit() { ident = '_' + ident }
		return Name{ raw: raw.clone(), full: full.clone(), short: abbreviated_name(&full), ident: ident, scheme: 'msvc' }
	}
	text := if (*raw)[0] == `*` { (*raw)[1..].clone() } else { raw.clone() }
	parsed := itanium_type_tree(&text) or { return none }
	mut ident := parsed.ident.clone()
	if ident.len > 0 && ident[0].is_digit() { ident = '_' + ident }
	return Name{ raw: raw.clone(), full: parsed.full.clone(), short: parsed.short.clone(), ident: ident, scheme: parsed.scheme.clone() }
}

pub fn rtti_name(raw &string) ?string {
	name := rtti_class_name(raw)?
	return name.full.clone()
}
