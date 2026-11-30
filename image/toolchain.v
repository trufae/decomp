// Compiler-family evidence from fd-image/toolchain.rs. This does not choose an ABI.
module image

pub enum Compiler {
	unknown
	gnu
	msvc
}

pub struct Toolchain implements IClone {
pub:
	compiler Compiler
	evidence string
}

pub fn identify_toolchain(img &Image) Toolchain {
	if img.format == .elf {
		return Toolchain{ compiler: .gnu, evidence: 'an ELF file (gcc or clang)' }
	}
	if img.format == .macho {
		return Toolchain{ compiler: .gnu, evidence: 'a Mach-O file (clang)' }
	}
	if has_rich_header(&img.data) {
		return Toolchain{ compiler: .msvc, evidence: 'the Rich header of Microsoft linker' }
	}
	for library in img.libraries {
		name := library.to_lower()
		if name.starts_with('libgcc_s_') || name.starts_with('libstdc++') || name.starts_with('libwinpthread') || name == 'libc++.dll' {
			return Toolchain{ compiler: .gnu, evidence: 'an import of the GNU runtime libraries' }
		}
	}
	if has_gnu_strings(img) {
		return Toolchain{ compiler: .gnu, evidence: 'strings of the mingw-w64 runtime or of gcc' }
	}
	linker := pe_linker_major(&img.data) or { 0 }
	if linker == 2 { return Toolchain{ compiler: .gnu, evidence: 'the linker version of GNU ld' } }
	for library in img.libraries {
		name := library.to_lower()
		if name.starts_with('vcruntime') || name.starts_with('msvcp') || (name.starts_with('msvcr') && name != 'msvcrt.dll') {
			return Toolchain{ compiler: .msvc, evidence: 'an import of Microsoft C++ runtime' }
		}
	}
	if linker >= 6 {
		return Toolchain{ compiler: .msvc, evidence: 'the linker version of Microsoft linker (or lld-link), no mark of the GNU runtime' }
	}
	return Toolchain{ compiler: .unknown, evidence: 'nothing in the file says' }
}

fn pe_linker_major(data &[]u8) ?u8 {
	pe := u64(read32(data, 0x3c) or { return none })
	if pe + 26 >= u64(data.len) { return none }
	return (*data)[int(pe) + 26]
}

pub fn has_rich_header(data &[]u8) bool {
	pe := u64(read32(data, 0x3c) or { return false })
	end := if pe < u64(data.len) { int(pe) } else { data.len }
	if end < 8 { return false }
	mut rich := -1
	for at := end - 8; at >= 0; at-- {
		if (*data)[at] == `R` && (*data)[at + 1] == `i` && (*data)[at + 2] == `c` && (*data)[at + 3] == `h` {
			rich = at
			break
		}
	}
	if rich < 0 { return false }
	key := read32(data, u64(rich + 4)) or { return false }
	for at := 0; at + 4 <= rich; at += 4 {
		if (read32(data, u64(at)) or { return false }) ^ key == 0x536e6144 { return true }
	}
	return false
}

fn has_gnu_strings(img &Image) bool {
	mut left := u64(256 << 20)
	for section in img.sections {
		if section.kind !in [.readonly, .data] { continue }
		span := img.file_span(section.address) or { continue }
		size := min_u64(min_u64(u64(span.size), section.file_size), left)
		left -= size
		for needle in ['Mingw-w64 runtime failure', 'GCC: ('] {
			if contains_bytes(&img.data, span.offset, int(size), &needle) { return true }
		}
		if left == 0 { break }
	}
	return false
}

fn contains_bytes(data &[]u8, offset int, size int, needle &string) bool {
	if needle.len == 0 { return true }
	if needle.len > size { return false }
	for i in offset .. offset + size - needle.len + 1 {
		if (*data)[i] != (*needle)[0] { continue }
		mut matches := true
		for j in 1 .. needle.len {
			if (*data)[i + j] != (*needle)[j] {
				matches = false
				break
			}
		}
		if matches { return true }
	}
	return false
}
