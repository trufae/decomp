// Copyright (c) 2026 Dimitri Fourny and V decomp contributors. MIT license.
// fd-pipeline/classdecl.rs: ownership of bytes, packed lanes, base overlays.
module pipeline

import analysis
import metadata
import strings

struct DeclField implements IClone {
mut:
	offset  u32
	bits    int
	kind    analysis.TypeKind
	float_  bool
	pointee int = -1
	name    string
}

fn (field &DeclField) end() u32 { return field.offset + u32(field.bits / 8) }

struct DeclLayout implements IClone {
mut:
	fields []DeclField
	size   u32
	known  bool
	end    u32
}

struct DeclPointer {
mut:
	offset   u32
	class_id int
}

struct DeclPointerList implements IClone {
mut:
	items []DeclPointer
}

struct DeclVisit {
	class_id int
	expanded bool
}

fn decl_max(a u32, b u32) u32 { return if a > b { a } else { b } }

fn decl_min(a u32, b u32) u32 { return if a < b { a } else { b } }

fn decl_field_compare(a &DeclField, b &DeclField) int {
	if a.offset != b.offset { return if a.offset < b.offset { -1 } else { 1 } }
	return if a.bits < b.bits {
		-1
	} else if a.bits > b.bits {
		1
	} else {
		0
	}
}

fn decl_add(mut fields []DeclField, field DeclField) bool {
	for i in 0 .. fields.len {
		if fields[i].offset == field.offset && fields[i].bits == field.bits {
			if fields[i].kind != field.kind {
				fields[i].kind = if fields[i].kind == .unknown {
					field.kind
				} else {
					analysis.TypeKind.unknown
				}
			}
			fields[i].float_ = fields[i].float_ || field.float_
			if fields[i].pointee < 0 { fields[i].pointee = field.pointee }
			return false
		}
	}
	fields << field
	fields.sort_with_compare(decl_field_compare)
	return true
}

fn decl_order(types &ClassTypes) []int {
	mut state := []u8{len: types.classes.len}
	mut order := []int{cap: types.classes.len}
	for root in 0 .. types.classes.len {
		if state[root] != 0 { continue }
		mut todo := [DeclVisit{ class_id: root }]
		for todo.len > 0 {
			visit := todo.pop()
			c := visit.class_id
			if c < 0 || c >= state.len { continue }
			if visit.expanded {
				if state[c] == 1 {
					state[c] = 2
					order << c
				}
				continue
			}
			if state[c] != 0 { continue }
			state[c] = 1
			todo << DeclVisit{ class_id: c, expanded: true }
			base := types.classes[c].primary
			if base >= 0 && state[base] == 0 { todo << DeclVisit{ class_id: base } }
			for overlay in types.classes[c].overlays {
				if state[overlay.class_id] == 0 { todo << DeclVisit{ class_id: overlay.class_id } }
			}
		}
	}
	return order
}

fn decl_region_start(layouts &[]DeclLayout, types &ClassTypes, c int) u32 {
	vptr := if types.is_polymorphic(c) { u32(8) } else { u32(0) }
	base := types.classes[c].primary
	return if base >= 0 { decl_max(layouts[base].end, vptr) } else { vptr }
}

fn decl_split(layout &DeclLayout, start u32) (int, u32) {
	mut end := decl_max(start, layout.size)
	mut count := 0
	for field in layout.fields {
		if layout.known && field.offset >= decl_max(layout.size, start) { break }
		end = decl_max(end, field.end())
		count++
	}
	return count, end
}

fn decl_measure(types &ClassTypes, order &[]int, mut layouts []DeclLayout) {
	for c in *order {
		start := decl_region_start(&layouts, types, c)
		layout := layouts[c].clone()
		_, end := decl_split(&layout, start)
		layouts[c].end = end
	}
}

fn decl_chain_fields(layouts &[]DeclLayout, types &ClassTypes, c int) []DeclField {
	mut fields := []DeclField{}
	mut at := c
	for _ in 0 .. 64 {
		if at < 0 || at >= layouts.len { break }
		fields << layouts[at].fields.clone()
		at = types.classes[at].primary
	}
	return fields
}

fn decl_attribute(types &ClassTypes, order &[]int, mut layouts []DeclLayout, mut stats ClassLayoutStats) {
	decl_measure(types, order, mut layouts)
	mut evidence := []u32{cap: layouts.len}
	for layout in layouts { evidence << layout.end }
	for _ in 0 .. 64 {
		decl_measure(types, order, mut layouts)
		mut changed := false
		for c in *order {
			base := types.classes[c].primary
			if base >= 0 {
				limit := if layouts[base].known {
					layouts[base].end
				} else {
					decl_min(layouts[base].end, evidence[base])
				}
				mut keep := []DeclField{}
				old := layouts[c].fields.clone()
				for field in old {
					if field.offset < limit {
						stats.moved++
						decl_add(mut layouts[base].fields, field.clone())
						changed = true
					} else {
						keep << field.clone()
					}
				}
				layouts[c].fields = keep
			}
			for overlay in types.classes[c].overlays {
				limit := if layouts[overlay.class_id].known {
					layouts[overlay.class_id].end
				} else {
					decl_min(layouts[overlay.class_id].end, evidence[overlay.class_id])
				}
				chain := decl_chain_fields(&layouts, types, c)
				for field in chain {
					if field.offset < overlay.offset { continue }
					offset := field.offset - overlay.offset
					if offset < 8 || offset >= limit || types.overlaps_vptr(overlay.class_id, offset, field.bits) {
						continue
					}
					if decl_add(mut layouts[overlay.class_id].fields, DeclField{ offset: offset, bits: field.bits, kind: field.kind, float_: field.float_, pointee: field.pointee, name: field.name.clone() }) {
						stats.copied++
						changed = true
					}
				}
			}
		}
		if !changed { break }
	}
	decl_measure(types, order, mut layouts)
}

fn decl_join_class(types &ClassTypes, a int, b int) int {
	mut at := a
	for _ in 0 .. 64 {
		if at < 0 || at >= types.classes.len { return -1 }
		if types.is_primary_ancestor(at, b) { return at }
		at = types.classes[at].primary
	}
	return -1
}

fn decl_pointer_lanes(layouts &[]DeclLayout, types &ClassTypes, flow &ClassFlow) []DeclPointerList {
	mut lanes := []DeclPointerList{len: layouts.len}
	for field in flow.fields {
		mut at := field.owner
		for _ in 0 .. 64 {
			if at < 0 || at >= layouts.len { break }
			mut found := false
			for own in layouts[at].fields {
				if own.offset == field.offset && own.bits == 64 {
					found = true
					break
				}
			}
			if found {
				if layouts[at].known && u64(field.offset) + 8 > u64(layouts[at].size) { break }
				mut existing := -1
				for i, item in lanes[at].items {
					if item.offset == field.offset {
						existing = i
						break
					}
				}
				if existing >= 0 {
					lanes[at].items[existing].class_id = decl_join_class(types, lanes[at].items[existing].class_id, field.class_id)
				} else {
					lanes[at].items << DeclPointer{ offset: field.offset, class_id: field.class_id }
				}
				break
			}
			at = types.classes[at].primary
		}
	}
	for i in 0 .. lanes.len {
		lanes[i].items = lanes[i].items.filter(it.class_id >= 0 && it.class_id < types.classes.len)
		lanes[i].items.sort(a.offset < b.offset)
	}
	return lanes
}

fn decl_struct_size(layouts &[]DeclLayout, types &ClassTypes, c int, depth int) u32 {
	mut size := layouts[c].end
	for field in layouts[c].fields { size = decl_max(size, field.end()) }
	if depth < 8 {
		for overlay in types.classes[c].overlays {
			inside := decl_struct_size(layouts, types, overlay.class_id, depth + 1)
			if inside <= 0xffffffff - overlay.offset {
				size = decl_max(size, overlay.offset + inside)
			}
		}
	}
	return size
}

fn declaration_class_layouts(table &analysis.TypeTable, model &metadata.Index, types &ClassTypes, flow &ClassFlow, mut out strings.Builder, mut stats ClassLayoutStats) {
	if model.classes.len == 0 { return }
	mut layouts := []DeclLayout{len: model.classes.len}
	for c, class in model.classes {
		layouts[c].known = class.size > 0 && class.size <= 0xffffffff
		layouts[c].size = if layouts[c].known { u32(class.size) } else { u32(0) }
		layouts[c].end = if types.is_polymorphic(c) { 8 } else { 0 }
	}
	for st in table.structs {
		c := analysis.tag_class(st.tag)
		if c < 0 || c >= layouts.len || st.fields_start < 0 || st.fields_len < 0 || st.fields_start + st.fields_len > table.fields.len {
			continue
		}
		for field in table.fields[st.fields_start..st.fields_start + st.fields_len] {
			if field.bits !in [8, 16, 32, 64, 128] || u64(field.offset) + u64(field.bits / 8) > 0xffffffff || types.overlaps_vptr(c, field.offset, field.bits) {
				continue
			}
			decl_add(mut layouts[c].fields, DeclField{ offset: field.offset, bits: field.bits, kind: field.kind, float_: field.float_, pointee: field.pointee })
		}
	}
	order := decl_order(types)
	decl_attribute(types, &order, mut layouts, mut stats)
	lanes := decl_pointer_lanes(&layouts, types, flow)
	for lane in lanes { stats.pointer_fields += u64(lane.items.len) }
	out.writeln('/* C++ layouts are likely: inherited members retain byte offsets; secondary bases are overlaid members. */')
	for c in order { declaration_vtable(types, c, mut out) }
	for c in order {
		declaration_class(table, model, types, &layouts, &lanes[c].items, c, mut out, mut stats)
	}
}

fn declaration_vtable(types &ClassTypes, c int, mut out strings.Builder) {
	if !types.is_polymorphic(c) { return }
	typ := &types.classes[c]
	if typ.slots.len == 0 {
		out.writeln('struct ${typ.vtbl}; /* no vtable of its own in the image */')
		return
	}
	out.write_string('#define FD_SLOTS_${typ.tag}')
	if typ.slot_base >= 0 { out.write_string(' FD_SLOTS_${types.classes[typ.slot_base].tag}') }
	for k in typ.inherited_slots .. typ.slots.len {
		out.write_string(' \\\n    uint64_t (*${typ.slots[k]})();')
	}
	out.writeln('')
	out.writeln('struct ${typ.vtbl} { FD_SLOTS_${typ.tag} } __attribute__((packed));')
	out.writeln('_Static_assert(sizeof(struct ${typ.vtbl}) == ${8 * typ.slots.len}, "vtable layout");\n')
}

fn declaration_class(table &analysis.TypeTable, model &metadata.Index, types &ClassTypes, layouts &[]DeclLayout, pointers &[]DeclPointer, c int, mut out strings.Builder, mut stats ClassLayoutStats) {
	typ := &types.classes[c]
	class := &model.classes[c]
	layout := &(*layouts)[c]
	start := decl_region_start(layouts, types, c)
	count, end := decl_split(layout, start)
	inside := layout.fields[..count].clone()
	beyond := layout.fields[count..].clone()
	if layout.fields.len > 0 {
		stats.classes++
		stats.fields += u64(layout.fields.len)
	}
	if layout.known {
		for field in layout.fields { if field.end() > layout.size { stats.beyond_size++ } }
	}
	out.write_string('/* class ' + class.name.replace('*/', '* /'))
	if typ.primary >= 0 {
		out.write_string(': ${types.classes[typ.primary].tag} at +0')
	} else {
		out.write_string(': no base at +0 known')
	}
	for overlay in typ.overlays {
		out.write_string(', ${types.classes[overlay.class_id].tag} at +0x${overlay.offset:x}')
	}
	out.write_string(if layout.known { '; ${layout.size} bytes' } else { '; size unknown' })
	out.writeln('; ${layout.fields.len} own fields; ${beyond.len} beyond the declared extent */')
	out.write_string('#define FD_FIELDS_${typ.tag}')
	mut overlaps_base := false
	for field in inside { if field.offset < start { overlaps_base = true } }
	if typ.primary >= 0 && overlaps_base {
		// A wide access can straddle an unknown base's measured extent. Keep
		// the derived field at its original offset instead of shifting it after
		// the inherited macro; the two exact byte views overlap in a union.
		newline := ' \\\n'
		decl_line(&newline, 1, mut out)
		out.write_string('union {')
		decl_line(&newline, 2, mut out)
		out.write_string('struct __attribute__((packed)) { FD_FIELDS_${types.classes[typ.primary].tag} };')
		decl_line(&newline, 2, mut out)
		out.write_string('struct __attribute__((packed)) {')
		root_start := if typ.polymorphic { u32(8) } else { u32(0) }
		declaration_region(table, types, pointers, c, &inside, root_start, end, '_overlap_pad', newline.clone(), 3, mut out)
		decl_line(&newline, 2, mut out)
		out.write_string('};')
		decl_line(&newline, 1, mut out)
		out.write_string('};')
	} else {
		if typ.primary >= 0 { out.write_string(' FD_FIELDS_${types.classes[typ.primary].tag}') }
		declaration_region(table, types, pointers, c, &inside, start, end, '_pad', ' \\\n', 1, mut out)
	}
	out.writeln('')
	vptr := if typ.polymorphic { 'struct ${typ.vtbl} *vt; ' } else { '' }
	if typ.overlays.len == 0 && beyond.len == 0 {
		out.writeln('struct ${typ.tag} { ${vptr}FD_FIELDS_${typ.tag} } __attribute__((packed));')
	} else {
		out.writeln('struct ${typ.tag} {\n    union {')
		out.writeln('        struct __attribute__((packed)) { ${vptr}FD_FIELDS_${typ.tag} };')
		if beyond.len > 0 {
			at := if layout.known {
				decl_min(layout.size, beyond[0].offset)
			} else {
				beyond[0].offset
			}
			mut last := at
			for field in beyond { last = decl_max(last, field.end()) }
			out.write_string('        struct __attribute__((packed)) {')
			if at > 0 { out.write_string(' uint8_t _beyond_size[${at}];') }
			declaration_region(table, types, pointers, c, &beyond, at, last, '_xpad', '\n', 3, mut out)
			out.writeln('\n        };')
		}
		for overlay in typ.overlays {
			out.writeln('        struct __attribute__((packed)) { uint8_t _at_${overlay.name}[${overlay.offset}]; struct ${types.classes[overlay.class_id].tag} ${overlay.name}; };')
		}
		out.writeln('    };\n} __attribute__((packed));')
	}
	size := decl_struct_size(layouts, types, c, 0)
	out.writeln('_Static_assert(sizeof(struct ${typ.tag}) == ${size}, "class layout");\n')
}

fn decl_line(newline &string, indent int, mut out strings.Builder) {
	out.write_string(*newline)
	for _ in 0 .. indent { out.write_string('    ') }
}

fn decl_pad(at u32, end u32, prefix &string, lane int, newline &string, indent int, mut out strings.Builder) {
	if end <= at { return }
	decl_line(newline, indent, mut out)
	lane_suffix := if lane == 0 { '' } else { lane.str() }
	out.write_string('uint8_t ${*prefix}${lane_suffix}_0x${at:x}[${end - at}];')
}

fn declaration_region(table &analysis.TypeTable, types &ClassTypes, pointers &[]DeclPointer, c int, fields &[]DeclField, start u32, end u32, prefix string, newline string, indent int, mut out strings.Builder) {
	mut lane_of := []int{cap: fields.len}
	mut ends := []u32{}
	for field in *fields {
		mut lane := -1
		for i, at in ends {
			if at <= field.offset {
				lane = i
				break
			}
		}
		if lane >= 0 {
			lane_of << lane
			ends[lane] = field.end()
		} else {
			lane_of << ends.len
			ends << field.end()
		}
	}
	if ends.len <= 1 {
		declaration_lane(table, types, pointers, c, fields, &lane_of, 0, start, end, &prefix, &newline, indent, mut out)
		return
	}
	decl_line(&newline, indent, mut out)
	out.write_string('union {')
	for lane, own_end in ends {
		decl_line(&newline, indent + 1, mut out)
		out.write_string('struct __attribute__((packed)) {')
		declaration_lane(table, types, pointers, c, fields, &lane_of, lane, start, if lane == 0 {
			end
		} else {
			own_end
		}, &prefix, &newline, indent + 2, mut out)
		decl_line(&newline, indent + 1, mut out)
		out.write_string('};')
	}
	decl_line(&newline, indent, mut out)
	out.write_string('};')
}

fn declaration_lane(table &analysis.TypeTable, types &ClassTypes, pointers &[]DeclPointer, c int, fields &[]DeclField, lane_of &[]int, lane int, start u32, end u32, prefix &string, newline &string, indent int, mut out strings.Builder) {
	mut at := start
	for i, field in *fields {
		if lane_of[i] != lane { continue }
		decl_pad(at, field.offset, prefix, lane, newline, indent, mut out)
		decl_line(newline, indent, mut out)
		name := if field.name.len > 0 {
			field.name.clone()
		} else {
			analysis.field_name(field.offset, field.bits)
		}
		user := types.user_field(c, field.offset, field.bits) or { ClassUserField{ name: name.clone() } }
		float_ := (field.float_ && field.bits in [32, 64] && (c >= 0 || field.name.len == 0)) || user.float_name.len > 0
		mut pointer := -1
		if field.bits == 64 && !float_ {
			for candidate in *pointers {
				if candidate.offset == field.offset {
					pointer = candidate.class_id
					break
				}
			}
		}
		if float_ || pointer >= 0 { out.write_string('union { ') }
		storage := if field.bits == 128 { '__uint128_t' } else { 'uint${field.bits}_t' }
		out.write_string('${storage} ${user.name};')
		if float_ {
			float_name := if user.float_name.len > 0 {
				user.float_name.clone()
			} else {
				'f0x${field.offset:x}_f${field.bits}'
			}
			out.write_string(' ${if field.bits == 32 { 'float' } else { 'double' }} ${float_name}; };')
		}
		if pointer >= 0 {
			out.write_string(' struct ${types.classes[pointer].tag} *f0x${field.offset:x}_p; };')
		} else if field.pointee >= 0 && field.pointee < table.structs.len {
			tag := table.structs[field.pointee].tag
			class_id := analysis.tag_class(tag)
			pointee := if class_id >= 0 && class_id < types.classes.len {
				types.classes[class_id].tag.clone()
			} else {
				'type_${tag:x}'
			}
			out.write_string(' /* struct ${pointee} * */')
		} else if field.kind == .float_ && !float_ {
			out.write_string(if field.bits == 32 { ' /* float */' } else { ' /* double */' })
		} else if field.kind == .pointer {
			out.write_string(' /* pointer */')
		}
		if user.path.len > 0 && user.path != user.name && user.float_name.len == 0 {
			out.write_string(' /* project member: ' + user.path.replace('*/', '* /') + ' */')
		}
		at = decl_max(at, field.end())
	}
	decl_pad(at, end, prefix, lane, newline, indent, mut out)
}
