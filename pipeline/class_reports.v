// Copyright (c) 2026 Dimitri Fourny and V decomp contributors. MIT license.
// fd-pipeline/classes.rs: evidence-preserving reports and export indexes.
module pipeline

import metadata
import strings

const class_tsv_header = 'id\tname\tname_source\thierarchy\tbases\ttables\tslots\tsize\tconstructors\tdestructors\tabstract\traw\tc_name\n'

fn class_tsv_text(text &string) string {
	return text.replace('\t', ' ').replace('\n', ' ').replace('\r', ' ')
}

fn class_comment(text &string) string {
	return text.replace('*/', '* /').replace('\r', ' ').replace('\n', ' ')
}

fn class_method_kind(kind metadata.MethodKind) string {
	return kind.str().trim_right('_').replace('_', '-')
}

fn class_structor_kind(kind metadata.StructorKind) string { return kind.str().replace('_', '-') }

fn class_evidence(bits u8, structor bool) []string {
	names := if structor {
		['installs', 'slot', 'called-by-dtor', 'frees', 'returns-this', 'after-alloc', 'symbol']
	} else {
		['store-order', 'structor-call', 'shape', 'subobject', 'destructor']
	}
	mut result := []string{}
	for i, name in names { if bits & (u8(1) << i) != 0 { result << name.clone() } }
	return result
}

fn class_signed_hex(value i64, plus bool) string {
	if value < 0 { return '-0x${u64(-(value + 1)) + 1:x}' }
	return (if plus { '+' } else { '' }) + '0x${u64(value):x}'
}

fn class_join_list(items &[]string, limit int) string {
	if items.len == 0 { return '-' }
	n := if items.len < limit { items.len } else { limit }
	return items[..n].join(',') + if items.len > limit { ',(+${items.len - limit})' } else { '' }
}

fn (s &Session) class_function_name(address u64, c_name bool) string {
	if id := s.program.function_at(address) {
		function := &s.program.functions[id]
		if c_name && function.c_name.len > 0 { return function.c_name.clone() }
		if !c_name && function.demangled.len > 0 { return function.demangled.clone() }
		if function.name.len > 0 { return function.name.clone() }
	}
	return '0x${address:x}'
}

fn (s &Session) class_row(id int) string {
	if id < 0 || id >= s.metadata.classes.len { return '' }
	class := &s.metadata.classes[id]
	mut bases := []string{}
	for base in class.bases {
		mut value := if base.is_virtual { 'virtual ' } else { '' }
		value += '${base.class}@' + if base.offset_known {
			class_signed_hex(base.offset, false)
		} else {
			'?'
		}
		if base.status == 'likely' {
			evidence := class_evidence(base.evidence, false)
			value += '(likely:${evidence.join('+')})'
		}
		bases << value
	}
	mut tables := []string{}
	mut slots := 0
	for table in s.metadata.class_tables {
		if table.class != id { continue }
		tables << '0x${table.address:x}@' + class_signed_hex(table.offset, false)
		if table.offset == 0 { slots = table.len }
	}
	mut ctors := []string{}
	mut dtors := []string{}
	for structor in s.metadata.structors {
		if structor.class != id { continue }
		if structor.kind == .constructor {
			ctors << s.class_function_name(structor.function, true)
		} else {
			dtors << s.class_function_name(structor.function, true)
		}
	}
	fields := [id.str(), class_tsv_text(&class.name), class.source.clone(), class.hierarchy.clone(),
		class_join_list(&bases, 32), class_join_list(&tables, 32), slots.str(),
		if class.size > 0 { class.size.str() } else { '-' }, class_join_list(&ctors, 32),
		class_join_list(&dtors, 32), if class.is_abstract { 'yes' } else { 'no' },
		if class.raw.len > 0 { class_tsv_text(&class.raw) } else { '-' }, class_tsv_text(&class.ident)]
	return fields.join('\t') + '\n'
}

pub fn (s &Session) classes_tsv() string {
	mut out := strings.new_builder(4096)
	out.write_string(class_tsv_header)
	for id in 0 .. s.metadata.classes.len { out.write_string(s.class_row(id)) }
	return out.str()
}

pub fn (s &Session) methods_tsv() string {
	mut out := strings.new_builder(8192)
	out.writeln('class_id\tclass\ttable\toffset\tslot\tfunction\tname\towner\tkind\tstatus\tfolded\ttarget')
	for table in s.metadata.class_tables {
		if table.class < 0 || table.class >= s.metadata.classes.len { continue }
		class := &s.metadata.classes[table.class]
		for k in 0 .. table.len {
			at := table.first_slot + k
			if at < 0 || at >= s.metadata.slots.len { continue }
			slot := &s.metadata.slots[at]
			kind := class_method_kind(slot.kind) + if slot.kind == .thunk {
				class_signed_hex(slot.adjust, true)
			} else {
				''
			}
			fields := [table.class.str(), class_tsv_text(&class.name), '0x${table.address:x}',
				class_signed_hex(table.offset, false), k.str(),
				if slot.function == 0 { '-' } else { '0x${slot.function:x}' },
				if slot.function == 0 { '-' } else { s.class_function_name(slot.function, true) },
				if slot.owner < 0 { '-' } else { slot.owner.str() }, kind,
				if slot.likely { 'likely' } else { 'rtti' }, if slot.folded { 'yes' } else { 'no' },
				if slot.kind == .thunk { s.class_function_name(slot.target, true) } else { '-' }]
			out.writeln(fields.join('\t'))
		}
	}
	return out.str()
}

pub fn (s &Session) matching_classes(filter &string) []int {
	needle := filter.to_lower()
	mut result := []int{}
	for id, class in s.metadata.classes {
		if needle.len == 0 || class.name.to_lower().contains(needle) || class.ident.to_lower().contains(needle) || class.raw.to_lower().contains(needle) {
			result << id
		}
	}
	return result
}

struct ClassTreeVisit {
	class_id int
	depth    int
}

pub fn (s &Session) class_list(ids &[]int, tree bool) string {
	mut out := strings.new_builder(4096)
	if !tree {
		out.write_string(class_tsv_header)
		for id in *ids { out.write_string(s.class_row(id)) }
		return out.str()
	}
	model := &s.metadata
	mut shown := []bool{len: model.classes.len, init: ids.len == model.classes.len}
	for id in *ids {
		if id < 0 || id >= shown.len { continue }
		descendants := model.class_subtree(id)
		for c in descendants { if c >= 0 && c < shown.len { shown[c] = true } }
		mut up := [id]
		mut visited := map[int]bool{}
		for up.len > 0 {
			c := up.pop()
			if c < 0 || c >= shown.len || c in visited { continue }
			visited[c] = true
			shown[c] = true
			for base in model.classes[c].bases { if base.class >= 0 { up << base.class } }
		}
	}
	mut printed := []bool{len: shown.len}
	for root in 0 .. shown.len {
		if !shown[root] { continue }
		mut parent := false
		for base in model.classes[root].bases {
			if base.class >= 0 && base.class < shown.len && shown[base.class] { parent = true }
		}
		if parent { continue }
		mut stack := [ClassTreeVisit{ class_id: root }]
		for stack.len > 0 {
			visit := stack.pop()
			c := visit.class_id
			if printed[c] { continue }
			printed[c] = true
			class := &model.classes[c]
			for _ in 0 .. visit.depth { out.write_string('  ') }
			slots := if primary := model.class_table(c, 0) {
				model.class_tables[primary].len
			} else {
				0
			}
			out.write_string('${class.name} [${slots} slots')
			if class.size > 0 { out.write_string(', ${class.size} bytes') }
			if class.hierarchy == 'likely' { out.write_string(', bases likely') }
			if class.is_abstract { out.write_string(', abstract') }
			out.write_string(']')
			mut others := []string{}
			for i, base in class.bases {
				if i > 0 && base.class >= 0 && base.class < shown.len {
					others << (if base.is_virtual { 'virtual ' } else { '' }) + model.classes[base.class].name
				}
			}
			if others.len > 0 { out.write_string(' (also derives from ${others.join(', ')})') }
			out.writeln('')
			for k := class.derived.len - 1; k >= 0; k-- {
				child := class.derived[k]
				if child < 0 || child >= shown.len || !shown[child] { continue }
				mut first := -1
				for base in model.classes[child].bases {
					if base.class >= 0 && base.class < shown.len && shown[base.class] {
						first = base.class
						break
					}
				}
				if first == c { stack << ClassTreeVisit{ class_id: child, depth: visit.depth + 1 } }
			}
		}
	}
	return out.str()
}

pub fn (s &Session) class_page(id int) !string {
	model := &s.metadata
	if id < 0 || id >= model.classes.len { return error('class index out of range') }
	class := &model.classes[id]
	mut out := strings.new_builder(4096)
	out.write_string('class ${class.name} (id ${id}; name from ${class.source}')
	if class.raw.len > 0 { out.write_string(': ${class.raw}') }
	out.write_string('; C name ${class.ident}')
	if class.type_info != 0 { out.write_string('; RTTI at 0x${class.type_info:x}') }
	out.writeln(')')
	out.writeln('hierarchy ${class.hierarchy}; size ${if class.size > 0 {
		'${class.size} bytes [likely]'
	} else {
		'unknown'
	}}; ${if class.is_abstract { 'abstract (a slot is pure)' } else { 'not abstract' }}')
	out.writeln('bases:')
	if class.bases.len == 0 { out.writeln('  (none known)') }
	for base in class.bases {
		base_name := if base.class >= 0 && base.class < model.classes.len {
			model.classes[base.class].name.clone()
		} else {
			base.name.clone()
		}
		out.write_string('  ${if base.is_virtual { 'virtual ' } else { '' }}${base_name}')
		out.write_string(if base.offset_known {
			' at ' + class_signed_hex(base.offset, true)
		} else {
			' at a run-time offset'
		})
		evidence := class_evidence(base.evidence, false)
		out.writeln(' [${base.status}${if evidence.len > 0 {
			', ' + evidence.join(', ')
		} else {
			''
		}}]')
	}
	mut derived := []string{}
	for c in class.derived {
		if c >= 0 && c < model.classes.len { derived << model.classes[c].name.clone() }
	}
	out.writeln('derived classes (${derived.len}): ${class_join_list(&derived, 64)}')
	for table_index, table in model.class_tables {
		if table.class != id { continue }
		out.writeln('vtable 0x${table.address:x} for the subobject at ${class_signed_hex(table.offset, true)}: ${table.len} slots')
		out.writeln('  slot\tfunction\tname\towner\tkind')
		for k in 0 .. table.len {
			at := table.first_slot + k
			if at < 0 || at >= model.slots.len { continue }
			slot := &model.slots[at]
			out.write_string('  ${k}\t')
			out.write_string(if slot.function == 0 {
				'-\t(pure virtual)'
			} else {
				'0x${slot.function:x}\t' + s.class_function_name(slot.function, false)
			})
			owner := if slot.owner >= 0 && slot.owner < model.classes.len {
				model.classes[slot.owner].name.clone()
			} else {
				'-'
			}
			out.write_string('\t${owner}\t${class_method_kind(slot.kind)}')
			if slot.kind == .thunk {
				out.write_string(' ${class_signed_hex(slot.adjust, true)} to ${s.class_function_name(slot.target, false)}')
			}
			if slot.folded { out.write_string(' (folded: one body in unrelated classes)') }
			if slot.likely { out.write_string(' [likely]') }
			out.writeln('')
		}
		mut references := []string{}
		for reference in model.table_references {
			if reference.table == table_index {
				references << s.class_function_name(reference.function, true)
			}
		}
		if references.len > 0 {
			out.writeln('  referenced by: ${class_join_list(&references, 32)}')
		}
	}
	mut wrote_structors := false
	for structor in model.structors {
		if structor.class != id { continue }
		if !wrote_structors {
			out.writeln('constructors and destructors (likely):')
			wrote_structors = true
		}
		evidence := class_evidence(structor.evidence, true)
		out.writeln('  ${class_structor_kind(structor.kind)}\t0x${structor.function:x}\t${s.class_function_name(structor.function, true)}\t[${evidence.join(', ')}]')
	}
	return out.str()
}

fn (s &Session) class_overridden(owner int, offset i64, slot int) string {
	model := &s.metadata
	mut at := owner
	for _ in 0 .. 64 {
		if at < 0 || at >= model.classes.len { break }
		mut next := -1
		for base in model.classes[at].bases {
			if !base.is_virtual && base.offset_known && base.offset == if at == owner {
				offset
			} else {
				i64(0)
			} {
				next = base.class
				break
			}
		}
		if next < 0 || next >= model.classes.len { break }
		if primary := model.class_table(next, 0) {
			table := &model.class_tables[primary]
			k := table.first_slot + slot
			if slot >= 0 && slot < table.len && k >= 0 && k < model.slots.len {
				entry := &model.slots[k]
				return if entry.kind == .pure {
					'pure ${model.classes[next].name}::vf${slot}'
				} else {
					s.class_function_name(entry.function, false)
				}
			}
		}
		at = next
	}
	return "a base's slot"
}

fn class_inheritors(model &metadata.Index, address u64, owner int) int {
	mut derived := map[int]bool{}
	for role in model.roles {
		if role.function != address || role.kind != .slot || role.class == owner || role.table < 0 || role.table >= model.class_tables.len {
			continue
		}
		table := &model.class_tables[role.table]
		k := table.first_slot + role.slot
		if role.slot < 0 || role.slot >= table.len || k < 0 || k >= model.slots.len { continue }
		slot := &model.slots[k]
		if slot.owner == owner && slot.kind == .inherited { derived[role.class] = true }
	}
	return derived.len
}

// Lines are ready for inclusion inside a function's existing block comment.
pub fn (s &Session) class_header_lines(address u64) string {
	model := &s.metadata
	mut out := strings.new_builder(1024)
	mut lines := 0
	mut more := 0
	mut described := map[string]bool{}
	mut folded := []string{}
	mut has_structor := false
	for role in model.roles {
		if role.function == address && role.kind == .structor { has_structor = true }
	}
	for role in model.roles {
		if role.function != address || role.class < 0 || role.class >= model.classes.len {
			continue
		}
		if role.kind == .structor {
			if role.structor < 0 || role.structor >= model.structors.len { continue }
			if lines == 4 {
				more++
				continue
			}
			lines++
			structor := &model.structors[role.structor]
			evidence := class_evidence(structor.evidence, true)
			name := class_comment(&model.classes[structor.class].name)
			out.writeln(' * ${if structor.kind == .constructor {
				'constructor candidate of '
			} else {
				'destructor of '
			}}${name}${if structor.kind == .deleting_destructor { ' (deleting)' } else { '' }} [likely: ${evidence.join(', ')}]')
			continue
		}
		if role.table < 0 || role.table >= model.class_tables.len { continue }
		table := &model.class_tables[role.table]
		k := table.first_slot + role.slot
		if role.slot < 0 || role.slot >= table.len || k < 0 || k >= model.slots.len { continue }
		slot := &model.slots[k]
		if slot.kind == .thunk {
			if lines == 4 {
				more++
				continue
			}
			lines++
			name := class_comment(&model.classes[role.class].name)
			target := s.class_function_name(slot.target, false)
			out.writeln(' * class: thunk in slot ${role.slot} of the table of ${name} for its subobject at ${class_signed_hex(table.offset, true)}: adds ${class_signed_hex(slot.adjust, true)} to this, then ${class_comment(&target)}')
			continue
		}
		if slot.folded {
			name := class_comment(&model.classes[role.class].name)
			value := '${name} slot ${role.slot}'
			if value !in folded { folded << value }
			continue
		}
		if slot.owner < 0 || slot.owner >= model.classes.len { continue }
		offset := if slot.owner == role.class { table.offset } else { i64(0) }
		key := '${slot.owner}:${offset}:${role.slot}'
		if key in described { continue }
		described[key] = true
		mut own_index := k
		if primary := model.class_table(slot.owner, offset) {
			t := &model.class_tables[primary]
			if role.slot < t.len && t.first_slot + role.slot < model.slots.len {
				own_index = t.first_slot + role.slot
			}
		}
		own := &model.slots[own_index]
		if own.kind in [.destructor, .deleting_destructor] && has_structor { continue }
		if lines == 4 {
			more++
			continue
		}
		lines++
		name := class_comment(&model.classes[slot.owner].name)
		out.write_string(' * class: ${name} (slot ${role.slot}')
		if offset != 0 { out.write_string(' of its table at ${class_signed_hex(offset, true)}') }
		match own.kind {
			.introduced { out.write_string(', introduced') }
			.override_ {
				replaced := s.class_overridden(slot.owner, offset, role.slot)
				out.write_string(', overrides ' + class_comment(&replaced))
			}
			.destructor { out.write_string(', destructor') }
			.deleting_destructor { out.write_string(', deleting destructor') }
			else {}
		}
		inheritors := class_inheritors(model, address, slot.owner)
		if inheritors > 0 {
			out.write_string('; also inherited by ${inheritors} class${if inheritors == 1 {
				''
			} else {
				'es'
			}}')
		}
		out.writeln(')${if own.likely || slot.likely { ' [likely]' } else { '' }}')
	}
	if folded.len > 0 {
		folded.sort()
		out.writeln(' * class: one body in the slots of unrelated classes (identical code; owner ambiguous): ${class_join_list(&folded, 8)}')
	}
	if more > 0 { out.writeln(' * class: (${more} more roles)') }
	return out.str()
}
