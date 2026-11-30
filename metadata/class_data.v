// fd-data/vtables.rs inputs used by fd-classes: exact function-pointer runs,
// symbol boundaries, null prefixes, and evidence for RTTI-less headers.
module metadata

import discover
import image

struct ClassCodeWord {
	address  u64
	function u64
}

fn class_data_allowed(img &image.Image, address u64) bool {
	m := img.mapping_at(address) or { return false }
	return m.readable && !m.writable && !m.executable
}

fn class_has_cpp(img &image.Image, index &Index) bool {
	for table in index.vtables {
		if table.source in ['symbol', 'itanium_rtti', 'msvc_rtti'] { return true }
	}
	for sym in img.symbols { if sym.name.starts_with('_Z') { return true } }
	for imp in img.imports {
		if imp.name.starts_with('_Z') || imp.name.starts_with('??') || imp.name in [
			'__cxa_pure_virtual',
			'__cxa_deleted_virtual',
			'__cxa_throw',
			'__cxa_allocate_exception',
			'__cxa_begin_catch',
			'__cxa_end_catch',
			'__cxa_rethrow',
			'__gxx_personality_v0',
			'__gxx_personality_seh0',
			'_purecall',
			'_CxxThrowException',
			'__CxxFrameHandler3',
			'__CxxFrameHandler4',
		] {
			return true
		}
	}
	return false
}

fn class_other_object(img &image.Image, address u64) bool {
	for sym in img.symbols {
		if sym.size > 0 && address >= sym.address && address - sym.address < sym.size {
			return !sym.name.starts_with('_ZTV') && !sym.name.starts_with('_ZTC')
		}
	}
	return false
}

fn class_vtable_symbol(img &image.Image, top u64, address u64) ?int {
	for i, sym in img.symbols {
		if sym.name.starts_with('_ZTV') && (sym.address == top || (top >= sym.address && address >= sym.address && address - sym.address < sym.size)) {
			return i
		}
	}
	return none
}

fn class_null_prefix(img &image.Image, run u64) int {
	for count in 1 .. 3 {
		if run < u64(count) * 8 + 16 { return 0 }
		ap := run - u64(count) * 8
		for k in 0 .. count { if (img.read_u64(ap + u64(k) * 8) or { u64(1) }) != 0 { return 0 } }
		top := i64(img.read_u64(ap - 16) or { u64(1) })
		if top > 0 || top <= -(1 << 24) { continue }
		if si := class_vtable_symbol(img, ap - 16, run) {
			if img.symbols[si].address == ap - 16 || (count == 2 && top < 0 && (img.read_u64(ap - 8) or { u64(1) }) == 0) {
				return count
			}
		}
		if ti := img.read_pointer(ap - 8) {
			if _ := itanium_type_name(img, ti) { return count }
		}
	}
	return 0
}

fn class_data_table(img &image.Image, words &[]ClassCodeWord, start int, end int) VTable {
	run := (*words)[start].address
	nulls := class_null_prefix(img, run)
	address := run - u64(nulls) * 8
	mut table := VTable{ address: address, methods: []u64{len: nulls}, source: 'pointer_run', status: 'likely' }
	for i in start .. end { table.methods << (*words)[i].function }
	if address >= 8 {
		if col := img.read_pointer(address - 8) {
			if loc := msvc_locator(img, col) {
				if name := msvc_type_name(img, loc.type_info) {
					table.type_info = loc.type_info
					table.class_name = name
					table.offset = i64(loc.offset)
					table.source = 'msvc_rtti'
					table.status = 'rtti'
					table.locator = col
				}
			}
		}
	}
	if address >= 16 && table.type_info == 0 {
		top := i64(img.read_u64(address - 16) or { u64(1) })
		if top <= 0 && top > -(1 << 24) {
			if ti := img.read_pointer(address - 8) {
				if ti != 0 {
					if name := itanium_type_name(img, ti) {
						table.type_info = ti
						table.class_name = name
						table.offset = -top
						table.source = 'itanium_rtti'
						table.status = 'rtti'
					}
				}
			}
		}
		if table.type_info == 0 {
			if sym := class_vtable_symbol(img, address - 16, address) {
				raw := img.symbols[sym].name[4..].clone()
				if name := rtti_name(&raw) {
					table.class_name = name
					table.source = 'symbol'
					table.status = 'symbol'
					if top <= 0 && top > -(1 << 24) { table.offset = -top }
				}
			}
		}
	}
	return table
}

fn class_find_program_tables(img &image.Image, program &discover.Program, mut index Index) {
	mut functions := map[u64]bool{}
	for f in program.functions { functions[f.address] = true }
	mut words := []ClassCodeWord{}
	if img.pointers.len > 0 {
		for p in img.pointers {
			if p.slot % 8 == 0 && p.target in functions && class_data_allowed(img, p.slot) {
				words << ClassCodeWord{p.slot, p.target}
			}
		}
	} else {
		for mapping in img.mappings {
			if !mapping.readable || mapping.writable || mapping.executable || mapping.file_size < 8 {
				continue
			}
			mut delta := (u64(0) - mapping.va) & 7
			for delta <= mapping.file_size - 8 {
				address := mapping.va + delta
				if value := img.read_u64(address) {
					if value in functions { words << ClassCodeWord{address, value} }
				}
				delta += 8
			}
		}
	}
	for imp in img.imports {
		if imp.slot % 8 == 0 && imp.name in class_pure_names && class_data_allowed(img, imp.slot) {
			words << ClassCodeWord{imp.slot, 0}
		}
	}
	words.sort(a.address < b.address)
	mut unique := []ClassCodeWord{}
	for w in words {
		if unique.len == 0 || unique[unique.len - 1].address != w.address { unique << w }
	}
	mut cuts := map[u64]bool{}
	for sym in img.symbols {
		if sym.address % 8 == 0 { cuts[sym.address] = true }
		if sym.name.starts_with('_ZTV') || sym.name.starts_with('_ZTC') {
			if sym.size <= ~u64(0) - sym.address { cuts[sym.address + sym.size] = true }
		}
	}
	mut tables := []VTable{}
	mut i := 0
	for i < unique.len {
		mut end := i + 1
		for end < unique.len && unique[end].address == unique[end - 1].address + 8 && unique[end].address !in cuts {
			end++
		}
		tables << class_data_table(img, &unique, i, end)
		i = end
	}
	index.vtables = tables
}
