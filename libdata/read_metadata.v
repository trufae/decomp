// Copyright (c) 2026 Dimitri Fourny and V decomp contributors. MIT license.
// fd-libdata/format.rs: record, constant, set and argument rows.
module libdata

import strconv

fn metadata_identifier(name &string) bool {
	if name.len == 0 || (!(*name)[0].is_letter() && (*name)[0] != `_`) { return false }
	for b in *name { if !b.is_alnum() && b != `_` { return false } }
	return true
}

fn metadata_number(text &string) !u32 {
	if text.len == 0 { return error('empty decimal number') }
	for b in *text { if !b.is_digit() { return error('${*text} is not a decimal number') } }
	return u32(strconv.parse_uint(*text, 10, 32)!)
}

fn (mut cat Catalogue) read_record(line &string, state &ReadState, mut decoder TypeDecoder) ! {
	if line.starts_with('=') {
		cells := line[1..].split('|')
		if cells.len != 2 || cells[0].len == 0 || cells[1].len == 0 {
			return error('record alias needs name|target')
		}
		cat.record_aliases << RecordAlias{ name: cells[0].clone(), target: cells[1].clone(), source: state.source.clone(), line: state.line }
		return
	}
	cells := line.split('|')
	if cells.len != 6 || cells[0].len == 0 {
		return error('record needs name|size|align|kind|header|fields')
	}
	if cells[3] !in ['s', 'u'] { return error('record kind must be s or u') }
	size := metadata_number(&cells[1])!
	align := metadata_number(&cells[2])!
	header := state.header(&cells[4])!
	mut fields := []RecordField{}
	if cells[5].len > 0 {
		for field in cells[5].split(',') {
			parts := field.split_nth(':', 3)
			if parts.len != 3 || parts[0].len == 0 {
				return error('field must be name:offset:type')
			}
			offset := metadata_number(&parts[1])!
			typ := decoder.decode(&parts[2])!
			if typ.kind == .void_type { return error('record field cannot have void type') }
			fields << RecordField{ name: parts[0].clone(), offset: offset, typ: typ }
			if fields.len > 65536 { return error('record has too many fields') }
		}
	}
	if cells[0] in cat.record_names { return }
	cat.record_names[cells[0].clone()] = cat.records.len
	cat.records << Record{ name: cells[0].clone(), size: size, align: align, is_union: cells[3] == 'u', header: header, provenance: state.provenance.clone(), source: state.source.clone(), line: state.line, fields: fields }
}

pub fn parse_constant_value(text &string) !ConstantValue {
	negative := text.starts_with('-')
	start := if negative { 1 } else { 0 }
	if start == text.len { return error('constant has no hexadecimal digits') }
	mut lo := u64(0)
	mut hi := u64(0)
	for i in start .. text.len {
		b := (*text)[i]
		digit := if b >= `0` && b <= `9` {
			int(b - `0`)
		} else if b >= `a` && b <= `f` {
			int(b - `a`) + 10
		} else if b >= `A` && b <= `F` {
			int(b - `A`) + 10
		} else {
			return error('constant is not hexadecimal')
		}
		if hi >> 60 != 0 { return error('constant overflows signed 128 bits') }
		hi = (hi << 4) | (lo >> 60)
		lo = (lo << 4) | u64(digit)
	}
	if hi >> 63 != 0 { return error('constant magnitude overflows signed 128 bits') }
	if negative {
		lo = ~lo + 1
		hi = ~hi + if lo == 0 { u64(1) } else { u64(0) }
	}
	return ConstantValue{ lo: lo, hi: hi }
}

fn (mut cat Catalogue) read_constant(line &string, state &ReadState) ! {
	at := line.index('=') or { return error('constant without =') }
	name := line[..at].clone()
	if !metadata_identifier(&name) { return error('invalid constant name ${name}') }
	text := line[at + 1..].clone()
	value := parse_constant_value(&text)!
	if name in cat.constant_names { return }
	cat.constant_names[name.clone()] = cat.constants.len
	cat.constants << NamedConstant{ name: name, value: value, source: state.source.clone(), line: state.line }
}

fn constant_name_list(text &string) ![]string {
	if text.len == 0 { return []string{} }
	names := text.split(',')
	for name in names {
		if !metadata_identifier(&name) { return error('invalid constant member ${name}') }
	}
	return names
}

fn (mut cat Catalogue) read_constant_set(line &string, state &ReadState) ! {
	cells := line.split('|')
	if cells.len != 4 || !metadata_identifier(&cells[0]) {
		return error('constant set needs name|kind|names|fields')
	}
	kind := match cells[1] {
		'values' { ConstantKind.values }
		'flags' { ConstantKind.flags }
		'octal' { ConstantKind.octal }
		else { return error('unknown constant set kind ${cells[1]}') }
	}
	names := constant_name_list(&cells[2])!
	mut fields := []ConstantField{}
	if cells[3].len > 0 {
		for field in cells[3].split(';') {
			parts := field.split(':')
			if parts.len != 2 || parts[0].len == 0 || parts[1].len == 0 {
				return error('constant field needs mask:names')
			}
			if parts[0].starts_with('0x') {
				digits := parts[0][2..].clone()
				_ := parse_constant_value(&digits)!
			} else if !metadata_identifier(&parts[0]) {
				return error('invalid constant field mask')
			}
			fields << ConstantField{ mask: parts[0].clone(), names: constant_name_list(&parts[1])! }
		}
	}
	if cells[0] in cat.constant_set_names { return }
	cat.constant_set_names[cells[0].clone()] = cat.constant_sets.len
	cat.constant_sets << ConstantSet{ name: cells[0].clone(), kind: kind, names: names, fields: fields, source: state.source.clone(), line: state.line }
}

fn (mut cat Catalogue) read_constant_arguments(line &string, state &ReadState) ! {
	cells := line.split('|')
	if cells.len != 2 || !metadata_identifier(&cells[0]) {
		return error('constant arguments need function|index:set,...')
	}
	mut args := []ConstantArgument{}
	mut seen := map[int]bool{}
	if cells[1].len > 0 {
		for pair in cells[1].split(',') {
			parts := pair.split(':')
			if parts.len != 2 || !metadata_identifier(&parts[1]) {
				return error('constant argument needs index:set')
			}
			param := metadata_number(&parts[0])!
			if param > 0x7fffffff || int(param) in seen {
				return error('invalid or duplicate constant argument index')
			}
			seen[int(param)] = true
			args << ConstantArgument{ param: int(param), set_name: parts[1].clone(), source: state.source.clone(), line: state.line }
		}
	}
	if cells[0] !in cat.constant_arguments { cat.constant_arguments[cells[0].clone()] = args }
}
