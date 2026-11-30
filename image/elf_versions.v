// ELF version requirements bind undefined dynamic symbols to a library and
// version node. Keep this identity separate from the undecorated symbol name.
module image

struct ElfVersion implements IClone {
	library string
	version string
}

struct ElfVersions {
	offset u64
	count  u64
mut:
	definitions map[u16]ElfVersion
}

fn elf_versions(img &Image, tags &map[u64]u64, symbols ElfSymbols) !ElfVersions {
	versym := (*tags)[u64(0x6ffffff0)]
	verneed := (*tags)[u64(0x6ffffffe)]
	need_count := (*tags)[u64(0x6fffffff)]
	if versym == 0 || verneed == 0 || symbols.count == 0 { return ElfVersions{} }
	if need_count > 32768 { return error('ELF version-need chain is too long') }
	version_span := img.file_span(versym) or { return error('ELF symbol version table is not file-backed') }
	if symbols.count > u64(version_span.size) / 2 {
		return error('truncated ELF symbol version table')
	}
	need_span := img.file_span(verneed) or { return error('ELF version requirements are not file-backed') }
	mut result := ElfVersions{ offset: u64(version_span.offset), count: symbols.count }
	elf_fill_versions(img, symbols, need_span, need_count, mut result)!
	return result
}

fn elf_fill_versions(img &Image, symbols ElfSymbols, need_span FileSpan, need_count u64, mut versions ElfVersions) ! {
	mut need_offset := u64(0)
	mut budget := u64(32768)
	for need_index in u64(0) .. need_count {
		if need_offset > u64(need_span.size) || u64(need_span.size) - need_offset < 16 {
			return error('invalid ELF version-need chain')
		}
		need := u64(need_span.offset) + need_offset
		if read16(&img.data, need)! != 1 { return error('unsupported ELF version-need format') }
		count := u64(read16(&img.data, need + 2)!)
		file_name := read32(&img.data, need + 4)!
		aux := u64(read32(&img.data, need + 8)!)
		next := u64(read32(&img.data, need + 12)!)
		library := elf_version_string(img, symbols, file_name)!
		if library.len == 0 { return error('ELF version requirement has an empty library') }
		if count > 0 && aux < 16 { return error('invalid ELF version auxiliary offset') }
		mut aux_offset := checked_add(need_offset, aux)!
		for aux_index in u64(0) .. count {
			if budget == 0 { return error('ELF version auxiliary chain is too long') }
			budget--
			if aux_offset > u64(need_span.size) || u64(need_span.size) - aux_offset < 16 {
				return error('invalid ELF version auxiliary chain')
			}
			record := u64(need_span.offset) + aux_offset
			index := read16(&img.data, record + 6)! & 0x7fff
			name := read32(&img.data, record + 8)!
			aux_next := u64(read32(&img.data, record + 12)!)
			version := elf_version_string(img, symbols, name)!
			if index < 2 || version.len == 0 {
				return error('invalid ELF version requirement index or name')
			}
			if index in versions.definitions {
				previous := versions.definitions[index].clone()
				if previous.library != library || previous.version != version {
					return error('conflicting ELF version requirement index')
				}
			} else {
				versions.definitions[index] = ElfVersion{ library: library.clone(), version: version.clone() }
			}
			if aux_index + 1 < count {
				if aux_next < 16 { return error('truncated ELF version auxiliary chain') }
				aux_offset = checked_add(aux_offset, aux_next)!
			} else if aux_next != 0 {
				return error('ELF version auxiliary count does not match its chain')
			}
		}
		if need_index + 1 < need_count {
			if next < 16 { return error('truncated ELF version-need chain') }
			need_offset = checked_add(need_offset, next)!
		} else if next != 0 {
			return error('ELF version-need count does not match its chain')
		}
	}
}

fn elf_version_string(img &Image, table ElfSymbols, index u32) !string {
	if u64(index) >= table.string_size {
		return error('ELF version name is outside the dynamic string table')
	}
	return cstring(&img.data, checked_add(table.strings, u64(index))!, table.string_size - u64(index))
}

fn (versions &ElfVersions) of_symbol(img &Image, symbol u64) ?ElfVersion {
	if symbol >= versions.count { return none }
	index := (read16(&img.data, versions.offset + symbol * 2) or { return none }) & 0x7fff
	if index < 2 { return none }
	if identity := versions.definitions[index] { return identity.clone() }
	return none
}
