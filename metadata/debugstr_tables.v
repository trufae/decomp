module metadata

import discover
import image

struct SourceRecord {
	address  u64
	name     string
	function u64
}

struct SourceTableIndex {
mut:
	functions map[u64]bool
	pointers  map[u64]u64
	imports   map[u64]bool
}

fn source_constant(img &image.Image, va u64) bool {
	m := img.mapping_at(va) or { return false }
	return m.readable && (!m.writable || m.relro) && !m.executable
}

fn source_table_pointer(img &image.Image, index &SourceTableIndex, address u64) ?u64 {
	if address in index.imports { return none }
	if target := index.pointers[address] { return target }
	if img.pointers.len != 0 { return none }
	return img.read_u64(address)
}

fn source_registration_identifier(text &string) bool {
	if text.len == 0 || text.len > 64 || (!(*text)[0].is_letter() && (*text)[0] != `_`) {
		return false
	}
	for i in 0 .. text.len {
		c := (*text)[i]
		if !c.is_alnum() && c !in [u8(`_`), `.`, `:`, `-`] { return false }
	}
	return true
}

fn source_section_start(img &image.Image, address u64) u64 {
	mut found := ~u64(0)
	for section in img.sections {
		if address >= section.address && address - section.address < section.size {
			if found == ~u64(0) || section.address > found { found = section.address }
		}
	}
	return found
}

fn source_registrations(img &image.Image, program &discover.Program) []Registration {
	mut out := []Registration{}
	fill_source_registrations(img, program, mut out)
	return out
}

fn fill_source_registrations(img &image.Image, program &discover.Program, mut out []Registration) {
	mut index := SourceTableIndex{}
	for f in program.functions { index.functions[f.address] = true }
	for pointer in img.pointers {
		if !pointer.ifunc { index.pointers[pointer.slot] = pointer.target }
	}
	for imported in img.imports { if imported.slot != 0 { index.imports[imported.slot] = true } }
	mut words := []image.PointerSlot{}
	if img.pointers.len > 0 {
		for pointer in img.pointers {
			if pointer.slot & 7 == 0 && !pointer.ifunc && pointer.target in index.functions && source_constant(img, pointer.slot) {
				words << pointer
			}
		}
	} else {
		for mapping in img.mappings {
			if !source_constant(img, mapping.va) { continue }
			span := img.file_span(mapping.va) or { continue }
			skip := int((8 - (mapping.va & 7)) & 7)
			mut at := skip
			for at + 8 <= span.size {
				address := mapping.va + u64(at)
				if target := img.read_u64(address) {
					if target in index.functions {
						words << image.PointerSlot{ slot: address, target: target }
					}
				}
				at += 8
			}
		}
	}
	mut records := []SourceRecord{}
	for word in words {
		if word.slot < 8 { continue }
		address := word.slot - 8
		pointer := source_table_pointer(img, &index, address) or { continue }
		text := source_read_text(img, pointer, false) or { continue }
		if source_registration_identifier(&text) {
			records << SourceRecord{address, text.clone(), word.target}
		}
	}
	records.sort(a.address < b.address)
	mut by_address := map[u64]int{}
	for i, record in records { by_address[record.address] = i }
	mut used := []bool{len: records.len}
	for i in 0 .. records.len {
		if used[i] { continue }
		start := records[i].address
		for stride in [u64(16), 24, 32] {
			if start >= stride && start - stride in by_address { continue }
			mut chain := [i]
			mut next := start
			for next <= ~u64(0) - stride {
				next += stride
				if j := by_address[next] { chain << j } else { break }
			}
			if chain.len < 3 { continue }
			for k in chain { used[k] = true }
			mut ambiguous := false
			if start >= stride - 8 {
				before := start - (stride - 8)
				if source_section_start(img, before) == source_section_start(img, start) {
					if target := source_table_pointer(img, &index, before) {
						ambiguous = target in index.functions
					}
				}
			}
			mut distinct := map[u64]bool{}
			for k in chain { distinct[records[k].function] = true }
			if !ambiguous && distinct.len * 4 >= chain.len * 3 {
				for k in chain {
					out << Registration{ function: records[k].function, name: records[k].name.clone(), table: start, entries: u32(chain.len) }
				}
			}
			break
		}
	}
}
