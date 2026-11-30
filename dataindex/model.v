// Copyright (c) 2026 Dimitri Fourny and V decomp contributors. MIT license.
// fd-data: deterministic, owned image-data and cross-reference indexes.
module dataindex

import image

pub const read = u8(1)
pub const write = u8(2)
pub const address = u8(4)
pub const argument = u8(8)
pub const stored = u8(16)
pub const call = u8(32)
pub const tail = u8(64)
pub const indexed = u8(128)

pub struct Use {
pub mut:
	va     u64
	kinds  u8
	widths u8
}

pub fn kind_names(kinds u8) []string {
	mut names := []string{}
	for i, name in ['read', 'write', 'addr', 'arg', 'stored', 'call', 'tail', 'indexed'] {
		if kinds & (u8(1) << i) != 0 { names << name.clone() }
	}
	return names
}

pub fn width_bit(bits int) u8 {
	bytes := if bits / 8 > 1 { bits / 8 } else { 1 }
	mut k := 0
	for k < 6 && (1 << k) < bytes { k++ }
	return u8(1) << k
}

pub fn widths(mask u8) []int {
	mut out := []int{}
	for k in 0 .. 7 { if mask & (u8(1) << k) != 0 { out << 1 << k } }
	return out
}

pub enum Encoding {
	utf8
	utf16
}

pub fn (e Encoding) unit() int { return if e == .utf8 { 1 } else { 2 } }

pub struct Run {
pub:
	va       u64
	len      int
	encoding Encoding
}

pub struct StringEntry {
pub:
	va         u64
	len        int
	encoding   Encoding
	referenced bool
	writable   bool
}

pub struct Global {
pub mut:
	va      u64
	section image.SectionKind
	relro   bool
	size    u64
	widths  u8
	kinds   u8
}

pub struct Xref {
pub:
	function int
	va       u64
	kinds    u8
	widths   u8
}

pub struct Index implements IClone {
pub:
	strings   []StringEntry
	globals   []Global
	xrefs     []Xref
	by_target []Xref
	starts    []int
}

pub struct Statics implements IClone {
pub:
	runs []Run
}

pub fn statics(img &image.Image) Statics { return Statics{ runs: scan_strings(img) } }

pub fn section_at(img &image.Image, va u64) ?image.Section {
	for section in img.sections {
		if va >= section.address && va - section.address < section.size { return section }
	}
	return none
}

pub fn in_image(img &image.Image, va u64) bool {
	section := section_at(img, va) or { return false }
	if section.kind == .other { return false }
	img.mapping_at(va) or { return false }
	return true
}

pub fn merge_uses(mut uses []Use) {
	uses.sort(a.va < b.va)
	mut out := []Use{cap: uses.len}
	for use in uses {
		if out.len > 0 && out[out.len - 1].va == use.va {
			out[out.len - 1].kinds |= use.kinds
			out[out.len - 1].widths |= use.widths
		} else {
			out << use
		}
	}
	uses = out.clone()
}
