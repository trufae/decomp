// Copyright (c) 2026 fast-decomp contributors and V decomp contributors. MIT license.
// fd-data/src/constant.rs: only loader-final immutable bytes satisfy premise P5.
module image

// read_constant implements the optimizer's borrowed ConstMemory interface.
// Relocation targets replace raw RELA bytes; imports and ifuncs stay runtime values.
pub fn (img &Image) read_constant(address u64, bits int) ?u64 {
	if bits !in [8, 16, 32, 64] { return none }
	bytes := img.constant_bytes(address, bits / 8)?
	mut value := u64(0)
	for i, byte in bytes { value |= u64(byte) << (8 * i) }
	return value
}

pub fn (img &Image) constant_bytes(address u64, size int) ?[]u8 {
	if size <= 0 || size > 64 || u64(size) > ~u64(0) - address { return none }
	end := address + u64(size)
	mapping := img.mapping_at(address)?
	if !mapping.readable || mapping.writable || u64(size) > mapping.size - (address - mapping.va) {
		return none
	}
	for section in img.sections {
		if section.address >= end || section.size == 0 { continue }
		if address >= section.address && address - section.address >= section.size { continue }
		if section.kind == .other || section.name == '.00cfg' { return none }
	}
	low := if address >= 7 { address - 7 } else { u64(0) }
	for imported in img.imports {
		if imported.slot != 0 && imported.slot >= low && imported.slot < end { return none }
	}
	mut pointer := -1
	for index, slot in img.pointers {
		if slot.slot < low || slot.slot >= end { continue }
		if slot.ifunc || pointer >= 0 || slot.slot != address || size != 8 { return none }
		pointer = index
	}
	if pointer < 0 && mapping.relro { return none }
	mut result := []u8{len: size}
	if pointer >= 0 {
		value := img.pointers[pointer].target
		for i in 0 .. 8 { result[i] = u8(value >> (8 * i)) }
		return result
	}
	delta := address - mapping.va
	for i in 0 .. size {
		at := delta + u64(i)
		if at >= mapping.file_size { continue }
		if mapping.file_offset > u64(img.data.len) || at >= u64(img.data.len) - mapping.file_offset {
			return none
		}
		result[i] = img.data[int(mapping.file_offset + at)]
	}
	return result
}
