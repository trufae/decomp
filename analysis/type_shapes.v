// Copyright (c) 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
// Structure accesses, recursive fields and layout views from types/shapes.rs.
module analysis

import ir

const type_max_offset = i64(1 << 20)

struct TypeFieldKey {
	base   int
	offset i64
	value  int
}

struct TypeStep {
	root int
	step u32
}

fn type_unify_fields(f &ir.Function, mut work TypeWork) int {
	mut rounds := 0
	for _ in 0 .. 8 {
		mut keys := []TypeFieldKey{}
		for access in work.accesses {
			if access.stride != 0 || access.bits != 64 || type_const(f, access.value) || work.flags_of(access.value) & (ty_pointer | ty_ptr_likely) == 0 {
				continue
			}
			keys << TypeFieldKey{ base: work.root(access.base), offset: access.offset, value: work.root(access.value) }
		}
		keys.sort_with_compare(type_field_key_compare)
		mut changed := false
		for index in 1 .. keys.len {
			if keys[index - 1].base == keys[index].base && keys[index - 1].offset == keys[index].offset {
				changed = work.union(keys[index - 1].value, keys[index].value) || changed
			}
		}
		if !changed { break }
		rounds++
	}
	return rounds
}

fn type_derives(ctx &TypeContext, derived int, base int) bool {
	if derived < 0 || base < 0 { return false }
	mut pending := [derived]
	mut seen := []int{}
	for pending.len > 0 {
		class_id := pending.pop()
		if class_id == base { return true }
		if class_id in seen { continue }
		seen << class_id
		for edge in ctx.class_bases { if edge.derived == class_id { pending << edge.base } }
	}
	return false
}

fn type_stored_class(f &ir.Function, ctx &TypeContext, work &TypeWork, root int) int {
	mut best := -1
	for access in work.accesses {
		if access.root != root || !access.write || access.offset != 0 || access.bits != 64 || access.stride != 0 {
			continue
		}
		value := constant(f, access.value) or { continue }
		if value !in ctx.vtable_classes { continue }
		class_id := ctx.vtable_classes[value]
		if best < 0 || type_derives(ctx, class_id, best) {
			best = class_id
		} else if !type_derives(ctx, best, class_id) {
			return -1
		}
	}
	return best
}

fn type_fits_class(ctx &TypeContext, work &TypeWork, root int, class_id int) bool {
	if class_id !in ctx.class_sizes { return false }
	size := i64(ctx.class_sizes[class_id])
	for access in work.accesses {
		if access.root == root && access.stride == 0 && (access.offset < 0 || access.offset > size || i64(access.bits / 8) > size - access.offset) {
			return false
		}
	}
	return true
}

fn type_uniform_elements(work &TypeWork, root int, step u32) bool {
	mut width := i64(0)
	for access in work.accesses {
		if access.root != root || access.stride != 0 { continue }
		w := i64(access.bits / 8)
		if width == 0 { width = w }
		if w == 0 || width != w || access.offset % w != 0 { return false }
	}
	return width != 0 && i64(step) % width == 0
}

fn type_array_like(mut work TypeWork, root int) bool {
	mut width := i64(0)
	for access in work.accesses {
		if access.root != root || access.stride != 0 || access.offset < 0 || access.offset >= type_max_offset {
			continue
		}
		w := i64(access.bits / 8)
		if access.write || w !in [i64(4), 8] || (width != 0 && w != width) || access.offset % w != 0 {
			return false
		}
		width = w
		if work.root(access.value) == root { return false }
	}
	if width == 0 { return false }
	for access in work.accesses {
		if access.root == root && access.stride != 0 && i64(access.stride) == width && i64(access.bits / 8) == width {
			return true
		}
	}
	return false
}

fn type_param_slot(f &ir.Function, mut work TypeWork, root int) int {
	for slot, reg in ir.argument_registers(f.abi) {
		value := type_entry(&work, reg)
		if value >= 0 && work.root(value) == root { return slot }
	}
	return -1
}

fn type_class_at(values &[]ClassedValue, root int) int {
	mut found := -1
	for value in *values {
		if value.value == root {
			if found >= 0 && found != value.class_id { return -1 }
			found = value.class_id
		}
	}
	return found
}

fn type_push_view(f &ir.Function, ctx &TypeContext, mut work TypeWork, mut out TypeFacts, root int, tag u64, record int) {
	view := out.views.len
	work.views[root] = view
	fields_start := out.fields.len
	class_id := tag_class(tag)
	limit := if class_id >= 0 && class_id in ctx.class_sizes {
		i64(ctx.class_sizes[class_id])
	} else {
		type_max_offset
	}
	mut index := 0
	for index < work.accesses.len {
		access := work.accesses[index]
		if access.root != root || access.stride != 0 || access.offset < 0 || access.offset >= type_max_offset || access.offset >= limit {
			index++
			continue
		}
		mut field := TypeField{ offset: u32(access.offset), bits: access.bits }
		mut kind := TypeKind.unknown
		mut mixed := false
		mut next := index
		for next < work.accesses.len {
			other := work.accesses[next]
			if other.root != root || other.stride != 0 || other.offset != access.offset || other.bits != access.bits {
				break
			}
			value_root := work.root(other.value)
			flags := if type_const(f, other.value) { u16(0) } else { work.flags[value_root] }
			mut vt, _ := type_decide(flags, other.bits)
			if other.write && other.bits == 64 {
				if value := constant(f, other.value) {
					if value != 0 && ctx.image_addresses[value] { vt.kind = .pointer }
				}
			}
			if vt.kind != .unknown {
				mixed = mixed || (kind != .unknown && kind != vt.kind)
				kind = vt.kind
			}
			if other.write { field.written = true } else { field.read = true }
			if other.bits == 64 && !type_const(f, other.value) && flags & (ty_pointer | ty_ptr_likely) != 0 {
				work.pointees << FieldPointee{ field: out.fields.len, root: value_root }
			}
			next++
		}
		field.kind = if mixed { .unknown } else { kind }
		if record >= 0 && record < ctx.records.len {
			for known in ctx.records[record].fields {
				if known.offset == field.offset && known.bits == field.bits {
					field.name = known.name.clone()
					break
				}
			}
		}
		out.fields << field
		index = next
	}
	arrays_start := out.arrays.len
	mut arrays := []ArrayAccess{}
	for access in work.accesses {
		if access.root == root && access.stride != 0 {
			item := ArrayAccess{ offset: access.offset, stride: access.stride, bits: access.bits }
			if item !in arrays { arrays << item }
		}
	}
	arrays.sort_with_compare(type_array_compare)
	out.arrays << arrays
	out.views << StructView{
		tag:          tag
		fields_start: fields_start
		fields_len:   out.fields.len - fields_start
		arrays_start: arrays_start
		arrays_len:   out.arrays.len - arrays_start
		size:         if record >= 0 && record < ctx.records.len {
			ctx.records[record].size
		} else {
			u32(0)
		}
	}
	out.stats.views++
	out.stats.fields += out.fields.len - fields_start
	if record >= 0 { out.stats.library_views++ }
}

fn type_views(f &ir.Function, ctx &TypeContext, mut work TypeWork, mut out TypeFacts) {
	mut candidates := []int{}
	for index in 0 .. work.accesses.len {
		root := work.root(work.accesses[index].base)
		work.accesses[index].root = root
		if root !in candidates { candidates << root }
	}
	work.accesses.sort_with_compare(type_access_compare)
	for index in 0 .. work.adopted.len {
		root := work.root(work.adopted[index].value)
		work.adopted[index].value = root
		if root !in candidates { candidates << root }
	}
	work.adopted.sort_with_compare(type_tagged_compare)
	for index in 0 .. work.records.len {
		root := work.root(work.records[index].value)
		work.records[index].value = root
		if root !in candidates { candidates << root }
	}
	work.records.sort_with_compare(type_classed_compare)
	for index in 0 .. work.casts.len {
		root := work.root(work.casts[index].value)
		work.casts[index].value = root
		if root !in candidates { candidates << root }
	}
	for index in 0 .. work.flow_roots.len {
		root := work.root(work.flow_roots[index].value)
		work.flow_roots[index].value = root
		if root !in candidates { candidates << root }
	}
	this_root := work.root(work.this_value)
	if this_root >= 0 && this_root !in candidates { candidates << this_root }
	candidates.sort()
	mut steps := []TypeStep{}
	for id, inst in f.insts {
		if inst.op !in [.add, .sub] { continue }
		mut x := inst.a
		mut c := constant(f, inst.b) or {
			if inst.op != .add { continue }
			x = inst.b
			constant(f, inst.a) or { continue }
		}
		if inst.op == .sub { c = u64(0) - c }
		root := work.root(id)
		if c != 0 && work.root(x) == root {
			abs := if i64(c) < 0 { u64(0) - c } else { c }
			steps << TypeStep{
				root: root
				step: if abs > 0xffffffff {
					u32(0xffffffff)
				} else {
					u32(abs)
				}
			}
		}
	}
	steps.sort_with_compare(type_step_compare)
	mut locals := 0
	for root in candidates {
		if root < 0 || root in work.vptr_roots { continue }
		flags := work.flags[root]
		vt, _ := type_decide(flags, 64)
		if vt.kind != .pointer || flags & (ty_origin | ty_returned) == 0 { continue }
		mut offsets := []i64{}
		mut bytes_only := true
		for access in work.accesses {
			if access.root == root && access.stride == 0 && access.offset >= 0 && access.offset < type_max_offset {
				if access.offset !in offsets { offsets << access.offset }
				bytes_only = bytes_only && access.bits == 8
			}
		}
		field_like := offsets.len >= 2 || (offsets.len == 1 && offsets[0] != 0)
		mut tags := []u64{}
		for adopted in work.adopted {
			if adopted.value == root && adopted.tag !in tags { tags << adopted.tag }
		}
		adopted := if tags.len > 0 { tags[0] } else { u64(0) }
		mut record := -1
		for item in work.records {
			if item.value == root {
				record = item.class_id
				break
			}
		}
		mut class_id := -1
		mut why := ClassSource.bound
		if this_root == root {
			class_id = work.this_class
			why = .this_
		}
		if class_id < 0 {
			class_id = type_stored_class(f, ctx, &work, root)
			if class_id >= 0 { why = .built }
		}
		if class_id < 0 {
			class_id = type_class_at(&work.casts, root)
			if class_id >= 0 { why = .built }
		}
		if class_id < 0 {
			class_id = type_class_at(&work.flow_roots, root)
			if class_id >= 0 { why = .flow }
		}
		if class_id < 0 {
			for tag in tags {
				candidate := tag_class(tag)
				if candidate >= 0 && (offsets.len == 0 || type_fits_class(ctx, &work, root, candidate)) {
					class_id = candidate
					break
				}
			}
		}
		if class_id >= 0 {
			tag := class_tag(u32(class_id))
			work.classed << ClassedRoot{ root: root, class_id: class_id, why: why }
			for other in tags {
				if tag_class(other) < 0 { out.merges << TypeMerge{ first: tag, second: other } }
			}
			if why == .flow {
				out.stats.flow_views++
			} else if why != .this_ {
				out.stats.adopted++
			}
			type_push_view(f, ctx, mut work, mut out, root, tag, -1)
			continue
		}
		if !field_like && adopted == 0 && record < 0 { continue }
		mut cursor := false
		for step in steps {
			if step.root == root {
				cursor = type_uniform_elements(&work, root, step.step)
				break
			}
		}
		if adopted == 0 && record < 0 && (cursor || (offsets.len >= 2 && bytes_only) || type_array_like(mut work, root)) {
			continue
		}
		mut tag := u64(0)
		if record >= 0 && record < ctx.records.len {
			tag = library_tag(u32(record))
			for other in tags { out.merges << TypeMerge{ first: tag, second: other } }
		} else if adopted != 0 && offsets.len == 0 {
			tag = adopted
			out.stats.adopted++
			for other in tags {
				if other != tag { out.merges << TypeMerge{ first: tag, second: other } }
			}
		} else {
			slot := type_param_slot(f, mut work, root)
			mut index := slot
			if index < 0 {
				if flags & ty_returned != 0 {
					index = int(type_result_index)
				} else {
					index = int(type_local_base) + locals
					locals++
				}
			}
			if index > 65535 { index = 65535 }
			tag = type_tag(f.address, u16(index))
			if tag == 0 { continue }
			if adopted != 0 { out.stats.adopted++ }
			for other in tags { out.merges << TypeMerge{ first: tag, second: other } }
		}
		type_push_view(f, ctx, mut work, mut out, root, tag, record)
	}
	for pointee in work.pointees {
		view := work.views[pointee.root]
		if view >= 0 && (out.fields[pointee.field].pointee < 0 || view < out.fields[pointee.field].pointee) {
			out.fields[pointee.field].pointee = view
		}
	}
	out.merges.sort_with_compare(type_merge_compare)
	mut compact := []TypeMerge{}
	for merge in out.merges { if compact.len == 0 || compact.last() != merge { compact << merge } }
	out.merges = compact
}
