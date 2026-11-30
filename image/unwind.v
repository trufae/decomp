// SPDX-License-Identifier: MIT
// Discovery retains the fixed-frame facts from Win64 unwind records.
module image

fn unwind_frame_size(img &Image, address u64, count int) ?i32 {
	mut size := u64(0)
	mut i := 0
	for i < count {
		code := img.read_u16(address + u64(i) * 2)?
		op := (code >> 8) & 15
		info := code >> 12
		mut slots := 1
		mut bytes := u64(0)
		match op {
			0 { bytes = 8 }
			1 {
				if info == 0 {
					slots = 2
					bytes = u64(img.read_u16(address + u64(i + 1) * 2)?) * 8
				} else if info == 1 {
					slots = 3
					bytes = u64(img.read_u16(address + u64(i + 1) * 2)?) | (u64(img.read_u16(address + u64(i + 2) * 2)?) << 16)
				} else {
					return none
				}
			}
			2 { bytes = u64(info) * 8 + 8 }
			4, 8 { slots = 2 }
			5, 9 { slots = 3 }
			else { return none }
		}
		if i + slots > count { return none }
		size += bytes
		if size > 2147483647 { return none }
		i += slots
	}
	return i32(size)
}

fn unwind_chain_root(img &Image, first u64) ?u64 {
	mut record := first
	for _ in 0 .. 64 {
		count := img.read_u8(record + 2)?
		trailer := record + 4 + ((u64(count) + 1) & ~u64(1)) * 2
		begin := img.read_u32(trailer)?
		parent := img.read_u32(trailer + 8)?
		if begin == 0 || parent == 0 { return none }
		record = img.image_base + u64(parent)
		flags := img.read_u8(record)?
		if (flags >> 3) & 4 == 0 { return img.image_base + u64(begin) }
	}
	return none
}

fn annotate_pe_unwind(mut img Image, address u64, record u64, flags u8, codes u8) {
	prologue := img.read_u8(record + 1) or { return }
	depth := unwind_frame_size(&img, record + 4, int(codes)) or { i32(-2147483648) }
	chained := (flags >> 3) & 4 != 0
	chain := record + 4 + ((u64(codes) + 1) & ~u64(1)) * 2
	parent := if chained { unwind_chain_root(&img, record) or { u64(0) } } else { u64(0) }
	handler := !chained && (flags >> 3) & 3 != 0 && (img.read_u32(chain) or { u32(0) }) != 0
	for i in 0 .. img.functions.len {
		if img.functions[i].address != address || img.functions[i].source != 'pdata' { continue }
		img.functions[i].unwind_record = record
		img.functions[i].handler = handler
		img.functions[i].chained = chained
		img.functions[i].chain_parent = parent
		img.functions[i].prologue_offset = u32(prologue)
		img.functions[i].frame_depth = if chained { i32(-2147483648) } else { depth }
		img.functions[i].frame_at_start = prologue == 0 && codes > 0
	}
}
