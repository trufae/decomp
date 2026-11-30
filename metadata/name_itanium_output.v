// Copyright (c) 2026 Dimitri Fourny and contributors. SPDX-License-Identifier: MIT
// Native fd-names Itanium output, classification and stable identifier spelling.
module metadata

import encoding.utf8

fn it_std_base(code int) string {
	return match u8(code) {
		`a` { 'allocator' }
		`b`, `s` { 'basic_string' }
		`i` { 'basic_istream' }
		`o` { 'basic_ostream' }
		`d` { 'basic_iostream' }
		else { '' }
	}
}

fn it_std_text(code int, short bool) string {
	if short {
		return match u8(code) {
			`a` { 'std::allocator' }
			`b` { 'std::basic_string' }
			`s` { 'std::string' }
			`i` { 'std::istream' }
			`o` { 'std::ostream' }
			`d` { 'std::iostream' }
			else { '' }
		}
	}
	return match u8(code) {
		`a` { 'std::allocator' }
		`b` { 'std::basic_string' }
		`s` { 'std::basic_string<char, std::char_traits<char>, std::allocator<char> >' }
		`i` { 'std::basic_istream<char, std::char_traits<char> >' }
		`o` { 'std::basic_ostream<char, std::char_traits<char> >' }
		`d` { 'std::basic_iostream<char, std::char_traits<char> >' }
		else { '' }
	}
}

fn it_special_prefix(code &string) string {
	return match *code {
		'TV' { 'vtable for ' }
		'TT' { 'VTT for ' }
		'TI' { 'typeinfo for ' }
		'TS' { 'typeinfo name for ' }
		'Th' { 'non-virtual thunk to ' }
		'Tv' { 'virtual thunk to ' }
		'Tc' { 'covariant return thunk to ' }
		'GV' { 'guard variable for ' }
		'GR' { 'reference temporary #' }
		'TC' { 'construction vtable for ' }
		'TH' { 'TLS init function for ' }
		'TW' { 'TLS wrapper function for ' }
		'GTt' { 'transaction clone for ' }
		'GTn' { 'non-transaction clone for ' }
		'GA' { 'hidden alias for ' }
		'TA' { 'template parameter object for ' }
		else { '' }
	}
}

fn it_special_ident(code &string) string {
	return match *code {
		'TV' { 'vtable' }
		'TT' { 'VTT' }
		'TI' { 'typeinfo' }
		'TS' { 'typeinfo_name' }
		'Th' { 'thunk' }
		'Tv' { 'vthunk' }
		'Tc' { 'covariant_thunk' }
		'GV' { 'guard' }
		'GR' { 'reftemp' }
		'TC' { 'construction_vtable' }
		'TH' { 'tls_init' }
		'TW' { 'tls_wrapper' }
		'GTt' { 'tm_clone' }
		'GTn' { 'non_tm_clone' }
		'GA' { 'alias' }
		'TA' { 'tparam_object' }
		else { 'x' }
	}
}

fn it_special_kind(code &string) u32 {
	return match *code {
		'TV' { u32(32) }
		'TT', 'TC' { u32(64) }
		'TI' { u32(128) }
		'TS' { u32(256) }
		'Th', 'Tv', 'Tc' { u32(512) }
		'GV' { u32(1024) }
		'TH', 'TW' { u32(2048) }
		else { u32(0) }
	}
}

fn it_special_encoding(code &string) bool { return *code in ['Th', 'Tv', 'Tc', 'GTt', 'GTn', 'GA'] }

fn (it &ItParser) name_kind(root int) u32 {
	mut kind := u32(0)
	mut id := root
	for _ in 0 .. 160 {
		if id < 0 || id >= it.nodes.len { return kind }
		node := &it.nodes[id]
		match node.kind {
			.nested { id = node.b }
			.abi_tag, .default_arg { id = node.a }
			.template {
				kind |= 32768
				id = node.a
			}
			.local {
				kind |= 8192
				id = node.b
			}
			.ctor { return kind | 2 }
			.dtor { return kind | 4 }
			.operator, .literal_operator, .vendor_operator { return kind | 8 }
			.conversion { return kind | 24 }
			.lambda { return kind | 4096 }
			else { return kind }
		}
	}
	return kind
}

fn (it &ItParser) output_kind(root int) u32 {
	mut kind := u32(0)
	mut id := root
	for _ in 0 .. 160 {
		if id < 0 || id >= it.nodes.len { return kind }
		node := &it.nodes[id]
		match node.kind {
			.clone_suffix {
				kind |= 16384
				id = node.a
			}
			.special {
				kind |= it_special_kind(&node.text)
				if !it_special_encoding(&node.text) { return kind }
				id = node.a
			}
			.function { return kind | 1 | it.name_kind(node.a) }
			else { return kind | it.name_kind(id) }
		}
	}
	return kind
}

fn (it &ItParser) function_of(root int) int {
	mut id := root
	for _ in 0 .. 160 {
		if id < 0 || id >= it.nodes.len { return -1 }
		node := &it.nodes[id]
		if node.kind == .clone_suffix || (node.kind == .special && it_special_encoding(&node.text)) {
			id = node.a
		} else {
			return if node.kind == .function { id } else { -1 }
		}
	}
	return -1
}

fn (it &ItParser) same_in_short(id int, depth int) bool {
	if depth > 16 || id < 0 || id >= it.nodes.len { return false }
	node := &it.nodes[id]
	return match node.kind {
		.source, .text, .operator, .unnamed { true }
		.nested { it.same_in_short(node.a, depth + 1) && it.same_in_short(node.b, depth + 1) }
		.ctor, .dtor { it.same_in_short(node.a, depth + 1) }
		else { false }
	}
}

fn (it &ItParser) ident_type(id int, mut spelling NameSpelling, full &string, spans &map[int]ItTextSpan, depth int) {
	if id < 0 || id >= it.nodes.len || depth > 160 {
		spelling.out << `x`
		return
	}
	node := &it.nodes[id]
	if node.kind in [.source, .nested, .template, .std, .abi_tag, .local] {
		it.ident(id, mut spelling, full, spans, depth + 1)
	} else if node.kind == .text && node.text == '(anonymous namespace)' {
		spelling.out << 'anon'.bytes()
	} else {
		mut printer := ItPrinter{}
		mut complete := true
		printer.print(it, id) or { complete = false }
		text := printer.out.bytestr()
		spelling.type_text(&text, complete)
	}
}

fn (it &ItParser) base_ident(id int, mut spelling NameSpelling, full &string, spans &map[int]ItTextSpan, depth int) {
	if id < 0 || id >= it.nodes.len || depth > 160 {
		spelling.out << `x`
		return
	}
	node := &it.nodes[id]
	if node.kind == .nested {
		it.base_ident(node.b, mut spelling, full, spans, depth + 1)
	} else if node.kind in [.template, .abi_tag] || (node.kind in [.tparam, .forward] && node.a >= 0) {
		it.base_ident(node.a, mut spelling, full, spans, depth + 1)
	} else if node.kind == .std {
		text := it_std_base(node.number)
		spelling.word(&text)
	} else {
		it.ident(id, mut spelling, full, spans, depth + 1)
	}
}

fn (it &ItParser) ident(id int, mut spelling NameSpelling, full &string, spans &map[int]ItTextSpan, depth int) {
	if id < 0 || id >= it.nodes.len || depth > 160 {
		spelling.out << `x`
		return
	}
	node := &it.nodes[id]
	match node.kind {
		.source { spelling.word(&node.text) }
		.text {
			if node.text == '(anonymous namespace)' {
				spelling.out << 'anon'.bytes()
			} else {
				text := sanitize_name(&node.text)
				spelling.raw(&text)
			}
		}
		.std {
			text := it_std_text(node.number, true)
			for part in text.split('::') {
				spelling.component()
				spelling.word(&part)
			}
		}
		.nested {
			it.ident(node.a, mut spelling, full, spans, depth + 1)
			spelling.component()
			it.ident(node.b, mut spelling, full, spans, depth + 1)
		}
		.template {
			it.ident(node.a, mut spelling, full, spans, depth + 1)
			if id in spans {
				span := (*spans)[id]
				if span.start >= 0 && span.end >= span.start && span.end <= full.len {
					text := (*full)[span.start..span.end]
					spelling.arguments(&text, true)
					return
				}
			}
			mut printer := ItPrinter{}
			mut complete := true
			printer.list(it, &node.items, ', ') or { complete = false }
			text := printer.out.bytestr()
			spelling.arguments(&text, complete)
		}
		.abi_tag, .function { it.ident(node.a, mut spelling, full, spans, depth + 1) }
		.ctor {
			it.base_ident(node.a, mut spelling, full, spans, depth + 1)
			text := match node.number {
				2 { '_base' }
				3 { '_alloc' }
				4 { '_unified' }
				5 { '_comdat' }
				else { '' }
			}
			spelling.raw(&text)
		}
		.dtor {
			text := match node.number {
				0 { 'dtor_deleting' }
				2 { 'dtor_base' }
				4 { 'dtor_unified' }
				5 { 'dtor_comdat' }
				else { 'dtor' }
			}
			spelling.raw(&text)
		}
		.operator {
			spelling.out << 'operator_'.bytes()
			spelling.raw(&it_operators[node.number].ident)
		}
		.conversion {
			spelling.out << 'operator_'.bytes()
			mut printer := ItPrinter{}
			mut complete := true
			printer.print(it, node.a) or { complete = false }
			text := printer.out.bytestr()
			spelling.type_text(&text, complete)
		}
		.literal_operator {
			spelling.out << 'operator_lit_'.bytes()
			spelling.word(&node.text)
		}
		.vendor_operator {
			spelling.out << 'operator_'.bytes()
			spelling.word(&node.text)
		}
		.lambda { spelling.out << 'lambda_${node.number}'.bytes() }
		.unnamed { spelling.out << 'unnamed_${node.number}'.bytes() }
		.binding {
			spelling.out << 'binding'.bytes()
			for item in node.items {
				spelling.out << `_`
				it.ident(item, mut spelling, full, spans, depth + 1)
			}
		}
		.local {
			it.ident(node.a, mut spelling, full, spans, depth + 1)
			spelling.component()
			it.ident(node.b, mut spelling, full, spans, depth + 1)
		}
		.default_arg {
			spelling.out << 'default_arg_${node.number}'.bytes()
			spelling.component()
			it.ident(node.a, mut spelling, full, spans, depth + 1)
		}
		.string_literal { spelling.out << 'string_literal'.bytes() }
		.special {
			if node.text == 'TC' {
				it.ident_type(node.a, mut spelling, full, spans, depth + 1)
				spelling.out << '_in_'.bytes()
				it.ident_type(node.b, mut spelling, full, spans, depth + 1)
			} else if it_special_encoding(&node.text) {
				it.ident(node.a, mut spelling, full, spans, depth + 1)
			} else {
				it.ident_type(node.a, mut spelling, full, spans, depth + 1)
			}
			spelling.component()
			text := it_special_ident(&node.text)
			spelling.raw(&text)
			if node.text == 'GR' { spelling.out << '_${node.number}'.bytes() }
		}
		.clone_suffix {
			it.ident(node.a, mut spelling, full, spans, depth + 1)
			spelling.out << `_`
			text := sanitize_name(&node.text)
			spelling.raw(&text)
		}
		.tparam, .forward {
			if node.a >= 0 {
				it.ident(node.a, mut spelling, full, spans, depth + 1)
			} else {
				it.ident_type(id, mut spelling, full, spans, depth + 1)
			}
		}
		else { it.ident_type(id, mut spelling, full, spans, depth + 1) }
	}
}

fn itanium_tree(text &string) !ParsedName {
	if text.len > 16384 || !utf8.validate_str(*text) { return error('invalid Itanium input') }
	mut parser := ItParser{ input: text.clone() }
	root := parser.parse()!
	function := parser.function_of(root)
	mut full_printer := ItPrinter{ capture: function }
	full_printer.print(&parser, root) or { if !full_printer.truncated { return err } }
	mut full := full_printer.out.bytestr()
	mut kind := parser.output_kind(root)
	if full_printer.truncated {
		full += '…'
		kind |= 65536
	}
	name := if function < 0 { root } else { parser.nodes[function].a }
	short := if function < 0 && !full_printer.truncated && parser.same_in_short(name, 0) {
		full.clone()
	} else if function == root && full_printer.name_start >= 0 && full_printer.name_end >= full_printer.name_start && parser.same_in_short(name, 0) {
		full[full_printer.name_start..full_printer.name_end].clone()
	} else {
		mut short_printer := ItPrinter{ short: true, limit: 1024 }
		short_printer.print(&parser, root) or {}
		short_printer.out.bytestr()
	}
	mut spelling := NameSpelling{}
	parser.ident(root, mut spelling, &full, &full_printer.spans, 0)
	mut params := ''
	if full_printer.param_start >= 0 && full_printer.param_end >= full_printer.param_start {
		params = full[full_printer.param_start..full_printer.param_end].clone()
		mut suffix := ItPrinter{}
		suffix.quals(parser.nodes[function].cv)!
		suffix.ref_qual(parser.nodes[function].ref_q)!
		params += suffix.out.bytestr()
	}
	return ParsedName{ full: full, short: short, ident: spelling.out.bytestr(), params: params, kind: kind, scheme: 'itanium' }
}

fn itanium_type_tree(text &string) !ParsedName {
	if text.len == 0 || text.len > 16384 || !utf8.validate_str(*text) {
		return error('invalid Itanium type input')
	}
	mut parser := ItParser{ input: text.clone() }
	root := parser.typ()!
	if parser.pos != text.len { return error('trailing Itanium type input') }
	mut printer := ItPrinter{}
	printer.print(&parser, root)!
	full := printer.out.bytestr()
	mut short_printer := ItPrinter{ short: true, limit: 1024 }
	short_printer.print(&parser, root) or {}
	short := short_printer.out.bytestr()
	mut spelling := NameSpelling{}
	parser.ident_type(root, mut spelling, &full, &printer.spans, 0)
	return ParsedName{ full: full, short: short, ident: spelling.out.bytestr(), scheme: 'itanium' }
}

// Reports the bounded parser/printer stopping point without altering fallback
// behavior. This is the diagnostic counterpart of fd-names Itanium::failure.
pub fn itanium_failure(raw &string) ?string {
	mut parser := ItParser{ input: raw.clone() }
	root := parser.parse() or {
		pos := if parser.pos <= raw.len { parser.pos } else { raw.len }
		rest := (*raw)[pos..].runes()
		end := if rest.len < 24 { rest.len } else { 24 }
		return 'parse stopped at byte ${pos} (`${rest[..end].string()}`)'
	}
	mut printer := ItPrinter{}
	printer.print(&parser, root) or {
		if printer.truncated { return none }
		return 'printing stopped after `${printer.out.bytestr()}`'
	}
	return none
}
