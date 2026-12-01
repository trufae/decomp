// SPDX-License-Identifier: MIT
module pipeline

import encoding.utf16
import math

const memory_pattern_limit = 256

pub struct MemorySearch {
pub:
	pattern    string
	encoding   string
	start      string
	end        string
	resume     string
	limit      int
	alignment  int = 1
	width      int
	unsigned   bool
	byte_order string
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

fn binary_pattern(input &string) ![]MaskedByte {
	mut result := []MaskedByte{}
	for group in input.fields() {
		if group.len > 8 {
			return error('Use one to eight bits per binary byte, separated by spaces.')
		}
		mut value := u8(0)
		// Bits omitted on the left are literal zeroes.
		mut mask := u8(0xff)
		for bit in group.bytes() {
			value <<= 1
			mask <<= 1
			match bit {
				`0` { mask |= 1 }
				`1` {
					value |= 1
					mask |= 1
				}
				`?`, `.` {}
				else { return error('Binary patterns use 0, 1, ? or . in each byte.') }
			}
		}
		result << MaskedByte{ value: value, mask: mask }
		if result.len > memory_pattern_limit { break }
	}
	return result
}

fn parse_memory_pattern(query &MemorySearch) ![]MaskedByte {
	pattern := match query.encoding {
		'', 'hex' { hex_pattern(&query.pattern)! }
		'binary' { binary_pattern(&query.pattern)! }
		'decimal', 'float', 'double' { numeric_memory_pattern(query)! }
		'utf8' { query.pattern.bytes().map(MaskedByte{ value: it, mask: 0xff }) }
		'utf16le' {
			utf16.encode_le(query.pattern.clone()).map(MaskedByte{ value: it, mask: 0xff })
		}
		else { return error('Unknown memory search format.') }
	}
	if pattern.len == 0 || pattern.len > memory_pattern_limit {
		return error('The search pattern must encode 1 to ${memory_pattern_limit} bytes.')
	}
	return pattern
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
	if query.alignment < 1 { return error('Byte alignment must be a positive integer.') }
	alignment := u64(query.alignment)
	if query.pattern.len > 4096 { return error('The search pattern is too long.') }
	pattern := parse_memory_pattern(query)!
	lower := memory_bound_address(&query.start, 0)!
	upper := memory_bound_address(&query.end, ~u64(0))!
	if lower >= upper { return error('The start address must be less than the end address.') }
	resume := memory_bound_address(&query.resume, lower)!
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
		padding := (alignment - start % alignment) % alignment
		if padding >= scan_end - start { continue }
		// Empty mappings may have an arbitrary file offset.
		file_offset := if mapping.file_size == 0 { u64(0) } else { mapping.file_offset }
		if file_offset > u64(s.img.data.len) || mapping.file_size > u64(s.img.data.len) - file_offset {
			return error('Mapped file bytes are truncated.')
		}
		file := s.img.data[int(file_offset)..int(file_offset + mapping.file_size)]
		for address := start + padding; address < scan_end; address += math.min(alignment, scan_end - address) {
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
