// SPDX-License-Identifier: MIT
module main

import image
import ir
import pipeline

#flag -I @VMODROOT/plugins/radare2
#include "core_vd.h"

@[typedef]
struct C.VdTarget {
	raw_arch       &char
	entries        &u64
	entry_count    int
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
fn C.vd_matches(&C.VdTarget, &u8) bool
fn C.vd_error(&char)
fn C.vd_code_new(&char) &C.VdCode
fn C.vd_code_add_offset(&C.VdCode, int, int, u64)

struct VdInput implements IClone {
	raw_arch    string
	file_offset u64
	raw_base    u64
	slide       u64
	physical    bool
	entries     []u64
}

struct VdCache {
mut:
	ready    bool
	input    VdInput
	session  pipeline.Session
	prepared pipeline.Prepared
	last     VdRendered
}

struct VdRendered {
	index int = -1
	text  string
	spans []ir.SourceSpan
}

struct VdCacheRoot {
mut:
	cache &VdCache
}

@[export: 'decomp_r2_cache_new']
fn cache_new() voidptr {
	// The C plugin session keeps this pointer in memory outside the V heap.
	unsafe {
		mut root := &VdCacheRoot(malloc_uncollectable(int(sizeof(VdCacheRoot))))
		root.cache = &VdCache{}
		return voidptr(root)
	}
}

@[export: 'decomp_r2_cache_free']
fn cache_free(ptr voidptr) {
	unsafe {
		root := &VdCacheRoot(ptr)
		mut cache := root.cache
		*cache = VdCache{}
		free(cache)
		free(root)
	}
}

@[export: 'decomp_r2_render']
fn render(ptr voidptr, target &C.VdTarget) &C.VdCode {
	root := unsafe { &VdCacheRoot(ptr) }
	mut cache := root.cache
	return cache.decompile(target) or {
		message := err.msg()
		C.vd_error(message.str)
		unsafe { nil }
	}
}

fn (input &VdInput) address(img &image.Image, address u64) ?u64 {
	if input.physical {
		if address < input.file_offset { return none }
		return img.file_offset_to_va(address - input.file_offset)
	}
	return address - input.slide
}

fn (mut cache VdCache) prepare(target &C.VdTarget, input &VdInput) ! {
	if cache.ready && target.size == cache.session.img.data.len && cache.input == *input
		&& C.vd_matches(target, unsafe { &u8(cache.session.img.data.data) }) {
		return
	}
	mut bytes := []u8{len: target.size}
	if !C.vd_read(target, unsafe { &u8(bytes.data) }) {
		return error('could not read binary from radare2')
	}
	img := if target.raw {
		image.parse_with_options(bytes, &image.LoadOptions{
			format:       'raw'
			architecture: input.raw_arch.clone()
			base:         target.raw_base
			has_base:     true
		})!
	} else {
		image.parse(bytes)!
	}
	mut entries := []u64{cap: input.entries.len}
	for hint in input.entries {
		address := input.address(&img, hint) or { continue }
		if img.is_executable(address) {
			entries << address
		}
	}
	path := ''
	session := pipeline.open_image(&path, img, &pipeline.Options{
		no_project:    true
		no_debug:      true
		gap_scan:      false
		source_map:    true
		extra_entries: entries
		libsig:        pipeline.LibsigOptions{ off: true }
	})!
	prepared := session.prepare_all()!
	cache.input = input.clone()
	cache.session = session
	cache.prepared = prepared
	cache.last = VdRendered{}
	cache.ready = true
}

fn (mut cache VdCache) decompile(target &C.VdTarget) !&C.VdCode {
	mut entries := []u64{len: target.entry_count}
	for i in 0 .. entries.len {
		entries[i] = unsafe { target.entries[i] }
	}
	entries.sort()
	input := VdInput{
		raw_arch:    if target.raw { unsafe { cstring_to_vstring(target.raw_arch) } } else { '' }
		file_offset: target.file_offset
		raw_base:    target.raw_base
		slide:       target.slide
		physical:    target.physical
		entries:     entries
	}
	cache.prepare(target, &input)!
	address := input.address(&cache.session.img, target.address) or {
		return error('no image mapping for file offset 0x${target.address:x}')
	}
	index := if target.function_entry {
		cache.session.program.function_at(address) or {
			return error('no function at 0x${address:x}')
		}
	} else {
		cache.session.program.find_address(address) or {
			return error('no function contains 0x${address:x}')
		}
	}
	if cache.last.index != index {
		result := cache.session.decompile_prepared(index, &cache.prepared, false)!
		cache.last = VdRendered{ index: index, text: result.text, spans: result.source_spans }
	}
	code := C.vd_code_new(cache.last.text.str)
	if isnil(code) {
		return error('could not allocate radare2 code metadata')
	}
	for span in cache.last.spans {
		offset := if target.physical {
			file_offset := cache.session.img.va_to_file_offset(span.address) or { continue }
			target.file_offset + file_offset
		} else {
			span.address + target.slide
		}
		C.vd_code_add_offset(code, span.start, span.end, offset)
	}
	return code
}
