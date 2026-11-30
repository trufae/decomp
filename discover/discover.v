// SPDX-License-Identifier: MIT
module discover

import image
import x86

fn decode_at(img &image.Image, address u64) !x86.Instruction {
	if !img.is_executable(address) { return error('non-executable address 0x${address:x}') }
	span := img.file_span(address) or { return error('unbacked address 0x${address:x}') }
	end := span.offset + if span.size < 15 { span.size } else { 15 }
	return x86.decode(&img.data[span.offset..end], address)
}

fn import_name(img &image.Image, target u64, slot u64) string {
	if index := img.import_index(target, slot) { return img.imports[index].name.clone() }
	for s in img.symbols { if s.address == target && s.kind == .function { return s.name.clone() } }
	return ''
}
