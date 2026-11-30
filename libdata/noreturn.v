// Copyright (c) 2026 Dimitri Fourny and contributors. SPDX-License-Identifier: MIT
// fd-libdata/noreturn.rs: plain Rust function-item names, without a demangler dependency.
module libdata

struct RuntimeNamePart {
	start int
	end   int
}

// Decimal lengths are bounded by the remaining input before multiplication.
// v0 alone permits a separator before an identifier beginning with a digit or _.
fn runtime_name_part(raw &string, offset int, separated bool) ?RuntimeNamePart {
	mut cursor := offset
	mut length := 0
	for cursor < raw.len && (*raw)[cursor].is_digit() {
		digit := int((*raw)[cursor] - `0`)
		if length > (raw.len - digit) / 10 { return none }
		length = length * 10 + digit
		cursor++
	}
	if cursor == offset { return none }
	if separated && cursor + 1 < raw.len && (*raw)[cursor] == `_`
		&& ((*raw)[cursor + 1].is_digit() || (*raw)[cursor + 1] == `_`) {
		cursor++
	}
	if length > raw.len - cursor { return none }
	return RuntimeNamePart{ start: cursor, end: cursor + length }
}

fn runtime_component(raw &string, part RuntimeNamePart, expected &string) bool {
	if *expected == '*' { return true }
	if part.end - part.start != expected.len { return false }
	for index in 0 .. expected.len {
		if (*raw)[part.start + index] != (*expected)[index] { return false }
	}
	return true
}

fn rust_legacy_item(raw &string, offset int, path &[]string) bool {
	mut cursor := offset
	for expected in *path {
		part := runtime_name_part(raw, cursor, false) or { return false }
		if !runtime_component(raw, part, &expected) { return false }
		cursor = part.end
	}
	hash := runtime_name_part(raw, cursor, false) or { return false }
	if hash.end - hash.start != 17 || (*raw)[hash.start] != `h` { return false }
	for index in hash.start + 1 .. hash.end {
		if !(*raw)[index].is_hex_digit() { return false }
	}
	return hash.end < raw.len && (*raw)[hash.end] == `E`
		&& (hash.end + 1 == raw.len || (*raw)[hash.end + 1] == `.`)
}

fn rust_v0_item(raw &string, offset int, path &[]string) bool {
	mut cursor := offset
	for level in 0 .. path.len - 1 {
		if cursor + 1 >= raw.len || (*raw)[cursor] != `N`
			|| (*raw)[cursor + 1] != if level == 0 { `v` } else { `t` } {
			return false
		}
		cursor += 2
	}
	if cursor >= raw.len || (*raw)[cursor] != `C` { return false }
	cursor++
	for expected in *path {
		if cursor < raw.len && (*raw)[cursor] == `s` {
			cursor++
			for cursor < raw.len && ((*raw)[cursor].is_digit() || (*raw)[cursor].is_letter()) {
				cursor++
			}
			if cursor >= raw.len || (*raw)[cursor] != `_` { return false }
			cursor++
		}
		part := runtime_name_part(raw, cursor, true) or { return false }
		if !runtime_component(raw, part, &expected) { return false }
		cursor = part.end
	}
	// A closure, generic instance, static or deeper path is not the plain item.
	return cursor == raw.len || (*raw)[cursor] == `.`
}

fn rust_symbol_is(symbol &string, path &string) bool {
	if symbol.len > 16384 || path.len == 0 || path.len > 4096 { return false }
	parts := path.split('::')
	if symbol.starts_with('_ZN') { return rust_legacy_item(symbol, 3, &parts) }
	if symbol.starts_with('__ZN') { return rust_legacy_item(symbol, 4, &parts) }
	if symbol.starts_with('_R') { return rust_v0_item(symbol, 2, &parts) }
	if symbol.starts_with('__R') { return rust_v0_item(symbol, 3, &parts) }
	return false
}
