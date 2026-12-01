// SPDX-License-Identifier: MIT
module pipeline

import encoding.utf16
import strconv

const memory_pattern_limit = 256

pub struct MemorySearch {
pub:
	pattern  string
	encoding string
	start    string
	end      string
	resume   string
	limit    int
}

pub struct MemorySearchResults {
pub:
	matches []MemoryBytes
	next    string
}

struct MaskedByte {
	value u8
	mask  u8
}

fn hex_nibble(character u8) !u8 {
	if character.is_digit() { return character - `0` }
	lower := character | 0x20
	if lower >= `a` && lower <= `f` { return lower - `a` + 10 }
	return error('Use hexadecimal digits, ? wildcards, and spaces between bytes.')
}

fn hex_pattern(input &string) ![]MaskedByte {
	mut result := []MaskedByte{}
	mut value := u8(0)
	mut mask := u8(0)
	mut half := false
	for character in input.bytes() {
		if character.is_space() {
			if half { return error('Enter two hex digits or wildcards per byte.') }
			continue
		}
		value <<= 4
		mask <<= 4
		if character != `?` {
			value |= hex_nibble(character)!
			mask |= 0xf
		}
		half = !half
		if !half {
			result << MaskedByte{ value: value, mask: mask }
			if result.len > memory_pattern_limit { break }
		}
	}
	if half { return error('Enter two hex digits or wildcards per byte.') }
	return result
}

fn parse_memory_pattern(input &string, encoding &string) ![]MaskedByte {
	pattern := match *encoding {
		'', 'hex' { hex_pattern(input)! }
		'utf8' { input.bytes().map(MaskedByte{ value: it, mask: 0xff }) }
		'utf16le' { utf16.encode_le(input).map(MaskedByte{ value: it, mask: 0xff }) }
		else { return error('Choose hex, UTF-8 or UTF-16LE.') }
	}
	if pattern.len == 0 || pattern.len > memory_pattern_limit {
		return error('The search pattern must encode 1 to ${memory_pattern_limit} bytes.')
	}
	return pattern
}

fn search_address(text &string, fallback u64) !u64 {
	address := text.trim_space()
	if address == '' { return fallback }
	base := if address.starts_with('0x') || address.starts_with('0X') { 0 } else { 10 }
	return strconv.parse_uint(address, base, 64) or { return error('Invalid address ${address}.') }
}

fn memory_pattern_matches(file &[]u8, offset u64, pattern &[]MaskedByte) bool {
	for index, part in pattern {
		position := offset + u64(index)
		value := if position < u64(file.len) { file[int(position)] } else { u8(0) }
		if value & part.mask != part.value { return false }
	}
	return true
}

// Search in address order, with a continuation at the first omitted hit.
// A hit can span file bytes and zero-fill in one mapping.
pub fn (s &Session) search_memory(query &MemorySearch) !MemorySearchResults {
	if query.limit < 1 || query.limit > 500 {
		return error('The memory search limit must be between 1 and 500.')
	}
	if query.pattern.len > 4096 { return error('The search pattern is too long.') }
	pattern := parse_memory_pattern(&query.pattern, &query.encoding)!
	lower := search_address(&query.start, 0)!
	upper := search_address(&query.end, ~u64(0))!
	if lower >= upper { return error('The start address must be less than the end address.') }
	resume := search_address(&query.resume, lower)!
	if resume < lower || resume >= upper {
		return error('The continuation is outside the address range.')
	}
	allows_zero := pattern.all(it.value == 0)
	width := u64(pattern.len)
	mut matches := []MemoryBytes{cap: query.limit}
	for mapping in s.img.mappings {
		start := if resume > mapping.va { resume } else { mapping.va }
		mapping_end := mapping.va + mapping.size
		end := if upper < mapping_end { upper } else { mapping_end }
		if start >= end || width > end - start { continue }
		file_end := mapping.va + mapping.file_size
		stop := end - width + 1
		scan_end := if allows_zero || stop < file_end { stop } else { file_end }
		if start >= scan_end { continue }
		// Empty mappings may have an arbitrary file offset.
		file_offset := if mapping.file_size == 0 { u64(0) } else { mapping.file_offset }
		if file_offset > u64(s.img.data.len) || mapping.file_size > u64(s.img.data.len) - file_offset {
			return error('Mapped file bytes are truncated.')
		}
		file := s.img.data[int(file_offset)..int(file_offset + mapping.file_size)]
		for address := start; address < scan_end; address++ {
			if address < file_end && !memory_pattern_matches(&file, address - mapping.va, &pattern) {
				continue
			}
			if matches.len == query.limit {
				return MemorySearchResults{ matches: matches, next: '0x${address:x}' }
			}
			bytes := s.img.bytes_at(address, width)!
			matches << MemoryBytes{ address: '0x${address:x}', length: pattern.len, hex: bytes.hex() }
		}
	}
	return MemorySearchResults{ matches: matches }
}
