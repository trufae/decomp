// Copyright (c) 2026 Dimitri Fourny and V decomp contributors. MIT license.
module dataindex

import image
import encoding.utf8

pub const min_run = 4
pub const min_referenced = 2
pub const max_run = 65536

// Reject overlong encodings, surrogate values, out-of-range scalars and controls.
pub fn utf8_char(bytes &[]u8, at int) int {
	if at < 0 || at >= bytes.len { return 0 }
	b := bytes[at]
	if b in [u8(9), 10, 13] || (b >= 0x20 && b <= 0x7e) { return 1 }
	n := if b >= 0xc2 && b <= 0xdf {
		2
	} else if b >= 0xe0 && b <= 0xef {
		3
	} else if b >= 0xf0 && b <= 0xf4 {
		4
	} else {
		return 0
	}
	if at > bytes.len - n { return 0 }
	mut value := u32(b & u8((1 << (7 - n)) - 1))
	for i in 1 .. n {
		if bytes[at + i] & 0xc0 != 0x80 { return 0 }
		value = (value << 6) | u32(bytes[at + i] & 63)
	}
	if (n == 2 && value < 0x80) || (n == 3 && value < 0x800) || (n == 4 && value < 0x10000) || value > 0x10ffff || (value >= 0xd800 && value <= 0xdfff) || utf8.is_control(rune(value)) {
		return 0
	}
	return n
}

fn utf16_unit(unit u16) bool {
	return unit in [u16(9), 10, 13] || (unit >= 0x20 && unit <= 0x7e) || (unit >= 0xa0 && unit <= 0xff)
}

pub fn scan_runs(base u64, bytes &[]u8) []Run {
	mut out := []Run{}
	mut start := 0
	mut i := 0
	for i < bytes.len {
		if bytes[i] == 0 {
			len := i - start
			if len >= min_run && len <= max_run { out << Run{base + u64(start), len, .utf8} }
			i++
			start = i
			continue
		}
		n := utf8_char(bytes, i)
		if n > 0 {
			i += n
		} else {
			i++
			start = i
		}
	}
	start = int(base & 1)
	i = start
	for i + 1 < bytes.len {
		unit := u16(bytes[i]) | (u16(bytes[i + 1]) << 8)
		if unit == 0 {
			if i - start >= min_run * 2 && i - start <= max_run {
				out << Run{base + u64(start), i - start, .utf16}
			}
			start = i + 2
		} else if !utf16_unit(unit) {
			start = i + 2
		}
		i += 2
	}
	out.sort_with_compare(fn (a &Run, b &Run) int {
		if a.va != b.va { return if a.va < b.va { -1 } else { 1 } }
		return int(a.encoding) - int(b.encoding)
	})
	return out
}

pub fn scan_strings(img &image.Image) []Run {
	mut out := []Run{}
	for section in img.sections {
		if section.kind !in [.readonly, .data] || section.file_size == 0 { continue }
		span := img.file_span(section.address) or { continue }
		size := int(if section.size < u64(span.size) { section.size } else { u64(span.size) })
		out << scan_runs(section.address, &img.data[span.offset..span.offset + size])
	}
	out.sort_with_compare(fn (a &Run, b &Run) int {
		if a.va != b.va { return if a.va < b.va { -1 } else { 1 } }
		return int(a.encoding) - int(b.encoding)
	})
	return out
}

pub fn text(bytes &[]u8, encoding Encoding) string {
	if encoding == .utf8 { return bytes.bytestr() }
	mut chars := []rune{cap: bytes.len / 2}
	for i := 0; i + 1 < bytes.len; i += 2 {
		chars << rune(u16(bytes[i]) | (u16(bytes[i + 1]) << 8))
	}
	return chars.string()
}

pub fn plausible(bytes &[]u8, encoding Encoding) bool {
	t := text(bytes, encoding)
	mut total := 0
	mut good := 0
	mut letter := false
	for c in t.runes() {
		total++
		if (c >= `a` && c <= `z`) || (c >= `A` && c <= `Z`) { letter = true }
		if utf8.is_letter(c) || utf8.is_number(c) || c == ` ` { good++ }
	}
	return total >= min_run && letter && good * 2 >= total
}

pub fn string_at(img &image.Image, va u64) ?Run {
	span := img.file_span(va)?
	n := if span.size <= max_run + 2 { span.size } else { max_run + 2 }
	bytes := img.data[span.offset..span.offset + n].clone()
	mut i := 0
	mut chars := 0
	for i < bytes.len && i <= max_run {
		if bytes[i] == 0 {
			if chars >= min_referenced { return Run{va, i, .utf8} }
			break
		}
		size := utf8_char(&bytes, i)
		if size == 0 { break }
		i += size
		chars++
	}
	if va & 1 != 0 { return none }
	for at := 0; at + 1 < bytes.len && at <= max_run; at += 2 {
		unit := u16(bytes[at]) | (u16(bytes[at + 1]) << 8)
		if unit == 0 {
			if at / 2 >= min_referenced { return Run{va, at, .utf16} }
			return none
		}
		if !utf16_unit(unit) { return none }
	}
	return none
}

pub fn run_containing(runs &[]Run, va u64) ?Run {
	mut lo := 0
	mut hi := runs.len
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if runs[mid].va <= va { lo = mid + 1 } else { hi = mid }
	}
	for back in 1 .. 5 {
		if back > lo { break }
		r := runs[lo - back]
		if va - r.va < u64(r.len) && (va - r.va) % u64(r.encoding.unit()) == 0 { return r }
	}
	return none
}

pub fn (s &Statics) literal(img &image.Image, va u64) ?string {
	run := run_containing(&s.runs, va)?
	len := int(run.va + u64(run.len) - va)
	if run.encoding != .utf8 || len < 4 || len > 4096 { return none }
	section := section_at(img, va)?
	mapping := img.mapping_at(va)?
	if section.kind != .readonly || !mapping.readable || mapping.writable { return none }
	span := img.file_span(va)?
	if len > span.size || img.data[span.offset] & 0xc0 == 0x80 { return none }
	return img.data[span.offset..span.offset + len].bytestr()
}
