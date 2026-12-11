// SPDX-License-Identifier: MIT
module main

import image
import pipeline

#flag -I @VMODROOT/plugins/radare2
#include "core_vd.h"

@[typedef]
struct C.VdTarget {
	raw_arch       &char
	size           int
	file_offset    u64
	address        u64
	slide          u64
	raw_base       u64
	raw            bool
	physical       bool
	function_entry bool
}

@[typedef]
struct C.VdCode {}

@[typedef]
struct C.RLibStruct {}

// Keep the C registration symbol visible through V's shared-library export list.
@[export: 'radare_plugin']
__global C.radare_plugin C.RLibStruct

fn C.vd_read(&C.VdTarget, &u8) bool
fn C.vd_error(&char)
fn C.vd_code_new(&char) &C.VdCode
fn C.vd_code_add_offset(&C.VdCode, int, int, u64)

@[export: 'decomp_r2_render']
fn render(target &C.VdTarget) &C.VdCode {
	return decompile(target) or {
		message := err.msg()
		C.vd_error(message.str)
		unsafe { nil }
	}
}

fn decompile(target &C.VdTarget) !&C.VdCode {
	mut bytes := []u8{len: target.size}
	if !C.vd_read(target, unsafe { &u8(bytes.data) }) {
		return error('could not read binary from radare2')
	}
	img := if target.raw {
		image.parse_with_options(bytes, &image.LoadOptions{
			format:       'raw'
			architecture: unsafe { cstring_to_vstring(target.raw_arch) }
			base:         target.raw_base
			has_base:     true
		})!
	} else {
		image.parse(bytes)!
	}
	address := if target.physical {
		img.file_offset_to_va(target.address - target.file_offset) or {
			return error('no image mapping for file offset 0x${target.address:x}')
		}
	} else {
		target.address - target.slide
	}
	path := ''
	session := pipeline.open_image(&path, img, &pipeline.Options{
		no_project:    true
		no_debug:      true
		gap_scan:      false
		source_map:    true
		extra_entries: if target.function_entry { [address] } else { []u64{} }
		libsig:        pipeline.LibsigOptions{ off: true }
	})!
	index := session.select(&path, address, true)!
	result := session.decompile(index)!
	code := C.vd_code_new(result.text.str)
	if isnil(code) { return error('could not allocate radare2 code metadata') }
	for span in result.source_spans {
		offset := if target.physical {
			(target.file_offset + (session.img.va_to_file_offset(span.address) or { continue }))
		} else {
			span.address + target.slide
		}
		C.vd_code_add_offset(code, span.start, span.end, offset)
	}
	return code
}
