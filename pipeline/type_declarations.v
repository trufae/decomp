// Copyright (c) 2026 Dimitri Fourny and V decomp contributors. MIT license.
// fd-pipeline/typedecl.rs: whole-program declarations, aliases, and local views.
module pipeline

import analysis
import metadata
import project
import strings

pub fn type_declarations(table &analysis.TypeTable, model &metadata.Index, class_types &ClassTypes, user_types &project.TypeLibrary, flow &ClassFlow) !TypeDeclarations {
	if class_types.classes.len != model.classes.len {
		return error('class declaration model does not match the class index')
	}
	mut result := TypeDeclarations{}
	fill_type_declarations(table, model, class_types, user_types, flow, mut result)!
	return result
}

pub fn (s &Session) type_declarations(prepared &Prepared) !TypeDeclarations {
	types := s.class_types()
	return type_declarations(&prepared.type_table, &s.metadata, &types, &s.types, &prepared.class_flow)
}

pub fn declaration_tag(tag u64, classes &ClassTypes, user_types &project.TypeLibrary) string {
	class_id := analysis.tag_class(tag)
	if class_id >= 0 && class_id < classes.classes.len {
		return classes.classes[class_id].tag.clone()
	}
	record := analysis.tag_record(tag)
	if record >= 0 && record < user_types.records.len {
		return user_types.records[record].name.replace('::', '__')
	}
	return 'type_${tag:x}'
}

fn fill_type_declarations(table &analysis.TypeTable, model &metadata.Index, classes &ClassTypes, user_types &project.TypeLibrary, flow &ClassFlow, mut result TypeDeclarations) ! {
	mut out := strings.new_builder(16384)
	out.writeln('#ifndef V_DECOMP_RECOVERED_TYPES_H\n#define V_DECOMP_RECOVERED_TYPES_H\n#include <stdint.h>\n#include <stddef.h>\n#include <stdbool.h>\n')
	out.writeln('/* Recovered layouts and field meanings are likely. Project declarations are assertions. */')
	for class in classes.classes { out.writeln('struct ${class.tag};') }
	for st in table.structs {
		record := analysis.tag_record(st.tag)
		if analysis.tag_class(st.tag) < 0 && (record < 0 || record >= user_types.records.len) {
			out.writeln('struct type_${st.tag:x};')
		}
	}
	declaration_project(user_types, mut out, mut result.struct_stats)!
	out.writeln('/* ${table.stats.structs} merged structures from ${table.stats.tags} tags and ${table.stats.views} function views. */\n')
	declaration_class_layouts(table, model, classes, flow, mut out, mut result.class_stats)
	mut layouts := map[string]string{}
	for st in table.structs {
		tag := declaration_tag(st.tag, classes, user_types)
		class_id := analysis.tag_class(st.tag)
		record := analysis.tag_record(st.tag)
		already_declared := (class_id >= 0 && class_id < classes.classes.len) || (record >= 0 && record < user_types.records.len)
		if !already_declared {
			fields := declaration_fields(table, &st)
			mut extent := u32(0)
			for field in fields { extent = decl_max(extent, field.end()) }
			mut body := strings.new_builder(1024)
			pointers := []DeclPointer{}
			declaration_region(table, classes, &pointers, -1, &fields, 0, extent, '_pad', '\n', 1, mut body)
			members := body.str()
			key := '${extent}:' + members
			if same := layouts[key] {
				out.writeln('#define ${tag} ${same} /* same layout */')
				result.struct_stats.identical_layouts++
			} else {
				layouts[key.clone()] = tag.clone()
				out.writeln('struct ${tag} { /* likely: recovered memory accesses */${members}\n} __attribute__((packed));')
				out.writeln('_Static_assert(sizeof(struct ${tag}) == ${extent}, "recovered layout");\n')
				result.struct_stats.structures++
				result.struct_stats.fields += u64(fields.len)
			}
		}
		if st.aliases_start >= 0 && st.aliases_len >= 0 && st.aliases_start + st.aliases_len <= table.aliases.len {
			for alias in table.aliases[st.aliases_start..st.aliases_start + st.aliases_len] {
				alias_name := declaration_tag(alias, classes, user_types)
				if alias_name != tag {
					out.writeln('#define ${alias_name} ${tag}')
					result.struct_stats.aliases++
				}
			}
		}
	}
	out.writeln('\n#endif /* V_DECOMP_RECOVERED_TYPES_H */')
	result.text = out.str()
}

fn declaration_fields(table &analysis.TypeTable, st &analysis.MergedStruct) []DeclField {
	mut result := []DeclField{}
	if st.fields_start < 0 || st.fields_len < 0 || st.fields_start + st.fields_len > table.fields.len {
		return result
	}
	for field in table.fields[st.fields_start..st.fields_start + st.fields_len] {
		if field.bits !in [8, 16, 32, 64, 128] || u64(field.offset) + u64(field.bits / 8) > 0xffffffff {
			continue
		}
		decl_add(mut result, DeclField{ offset: field.offset, bits: field.bits, kind: field.kind, float_: field.float_, pointee: field.pointee, name: field.name.clone() })
	}
	return result
}

fn declaration_project(types &project.TypeLibrary, mut out strings.Builder, mut stats TypeDeclarationStats) ! {
	if types.records.len == 0 && types.typedefs.len == 0 && types.enums.len == 0 { return }
	out.writeln('\n/* Asserted project types; fixed-width storage preserves the input ABI. */')
	standard := ['char', 'signed char', 'unsigned char', 'short', 'short int', 'signed short',
		'signed short int', 'unsigned short', 'unsigned short int', 'int', 'signed', 'signed int',
		'unsigned', 'unsigned int', 'long', 'long int', 'signed long', 'signed long int',
		'unsigned long', 'unsigned long int', 'long long', 'long long int', 'signed long long',
		'signed long long int', 'unsigned long long', 'unsigned long long int', 'int8_t', 'uint8_t',
		'int16_t', 'uint16_t', 'int32_t', 'uint32_t', 'int64_t', 'uint64_t', 'size_t', 'ptrdiff_t',
		'intptr_t', 'uintptr_t', 'wchar_t', '__int128', 'unsigned __int128', 'uint128_t']
	mut aliases := map[string]bool{}
	for typ in types.types {
		if typ.kind != .integer || typ.name.len == 0 || typ.name in standard || typ.name in types.typedefs || typ.name in aliases {
			continue
		}
		aliases[typ.name.clone()] = true
		storage := if typ.bits == 128 {
			if typ.signed { '__int128_t' } else { '__uint128_t' }
		} else {
			'${if typ.signed { 'int' } else { 'uint' }}${typ.bits}_t'
		}
		out.writeln('typedef ${storage} ${typ.name};')
	}
	for record in types.records {
		if record.name.len > 0 {
			out.writeln('${if record.is_union { 'union' } else { 'struct' }} ${record.name.replace('::', '__')};')
		}
	}
	for enumeration in types.enums {
		if !enumeration.defined || enumeration.name.len == 0 { continue }
		out.writeln('enum ${enumeration.name.replace('::', '__')} {')
		for value in enumeration.values { out.writeln('    ${value.name} = ${value.value},') }
		out.writeln('};')
	}
	for name in types.typedefs {
		id := types.named(&name) or { continue }
		if id < 0 || id >= types.types.len || types.types[id].kind != .alias { continue }
		declaration := declaration_project_spelling(types.declaration(types.types[id].target, name.clone()))
		out.writeln('typedef ${declaration};')
	}
	mut state := []u8{len: types.records.len}
	for record_id in 0 .. types.records.len {
		declaration_project_record(types, record_id, 0, mut state, mut out, mut stats)!
	}
	out.writeln('')
}

fn declaration_project_record(types &project.TypeLibrary, id int, depth int, mut state []u8, mut out strings.Builder, mut stats TypeDeclarationStats) ! {
	if id < 0 || id >= types.records.len || depth > 64 {
		return error('invalid project record dependency')
	}
	if state[id] == 2 { return }
	if state[id] == 1 { return error('project record contains itself by value') }
	state[id] = 1
	for field in types.records[id].fields {
		mut current := types.strip(field.type_id)
		for _ in 0 .. 64 {
			if current < 0 || current >= types.types.len {
				return error('invalid project member type')
			}
			typ := &types.types[current]
			if typ.kind == .record {
				declaration_project_record(types, typ.record, depth + 1, mut state, mut out, mut stats)!
				break
			}
			if typ.kind != .array { break }
			current = types.strip(typ.target)
		}
	}
	text := types.render_record(id)!
	out.writeln(declaration_project_spelling(text))
	stats.project_records++
	state[id] = 2
}

// Local class reminders preserve the program-wide declaration identity. Anonymous
// memory views are declared locally when no shared recovered header is emitted.
pub fn view_declarations(facts &analysis.TypeFacts, classes &ClassTypes, user_types &project.TypeLibrary) string {
	mut out := strings.new_builder(4096)
	mut done := map[u64]bool{}
	for view in facts.views {
		if view.tag in done { continue }
		done[view.tag] = true
		tag := declaration_tag(view.tag, classes, user_types)
		class_id := analysis.tag_class(view.tag)
		record := analysis.tag_record(view.tag)
		mut fields := []DeclField{}
		mut size := view.size
		for same in facts.views {
			if same.tag != view.tag { continue }
			size = decl_max(size, same.size)
			if same.fields_start < 0 || same.fields_len < 0 || same.fields_start + same.fields_len > facts.fields.len {
				continue
			}
			for field in facts.fields[same.fields_start..same.fields_start + same.fields_len] {
				if field.bits !in [8, 16, 32, 64, 128] || classes.overlaps_vptr(class_id, field.offset, field.bits) {
					continue
				}
				decl_add(mut fields, DeclField{ offset: field.offset, bits: field.bits, kind: field.kind, float_: field.kind == .float_, name: field.name.clone() })
			}
		}
		if class_id >= 0 || record >= 0 {
			mut members := []string{}
			leaves := if record >= 0 && record < user_types.records.len {
				user_types.leaves(record)
			} else {
				[]project.TypeLeaf{}
			}
			for i, field in fields {
				if i >= 16 { break }
				mut name := analysis.field_name(field.offset, field.bits)
				if user := classes.user_field(class_id, field.offset, field.bits) {
					name = if user.float_name.len > 0 {
						user.float_name.clone()
					} else {
						user.name.clone()
					}
				}
				for leaf in leaves {
					if leaf.offset == u64(field.offset) && leaf.bits == field.bits {
						name = leaf.path.clone()
						break
					}
				}
				members << name
			}
			out.writeln('struct ${tag}; /* ${if class_id >= 0 {
				'likely class'
			} else {
				'project type'
			}}; declared in types.h; members used here: ${members.join(', ')}${if fields.len > 16 {
				', ... (${fields.len} total)'
			} else {
				''
			}} */\n')
		} else if fields.len == 0 && size == 0 {
			out.writeln('struct ${tag}; /* likely: accessed elsewhere (types.h) */\n')
		} else {
			for field in fields { size = decl_max(size, field.end()) }
			table := analysis.TypeTable{}
			pointers := []DeclPointer{}
			out.write_string('struct ${tag} { /* likely: fields used by this function */')
			declaration_region(&table, classes, &pointers, -1, &fields, 0, size, '_pad', '\n', 1, mut out)
			out.writeln('\n} __attribute__((packed));\n_Static_assert(sizeof(struct ${tag}) == ${size}, "recovered view");\n')
		}
	}
	return out.str()
}

fn declaration_project_spelling(text string) string {
	mut out := strings.new_builder(text.len)
	mut pos := 0
	for pos < text.len {
		if pos + 9 <= text.len && text[pos..pos + 9] == 'uint128_t' && (pos == 0 || (!text[pos - 1].is_alnum() && text[pos - 1] != `_`)) && (pos + 9 == text.len || (!text[pos + 9].is_alnum() && text[pos + 9] != `_`)) {
			out.write_string('__uint128_t')
			pos += 9
		} else {
			out.write_u8(text[pos])
			pos++
		}
	}
	return out.str()
}
