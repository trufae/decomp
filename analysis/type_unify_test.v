// vtest vflags: -ownership
module analysis

fn unify_test_field(offset u32, bits int, kind TypeKind, pointee u64) RecordedField {
	return RecordedField{ offset: offset, bits: bits, kind: kind, pointee: pointee }
}

fn unify_test_record(tag u64, fields []RecordedField, merges []TypeMerge) TypeRecord {
	return TypeRecord{ views: [RecordedView{tag, fields.len}], fields: fields, merges: merges }
}

fn unify_test_shape(tag u64) TypeShape {
	mut shape := TypeShape{}
	shape.tags[0] = tag
	return shape
}

fn test_unifier_checks_integer_nesting_overlap_pointer_conflicts_and_shared_fields() {
	a := type_tag(0x1000, 0)
	b := type_tag(0x2000, 0)
	c := type_tag(0x3000, 0)
	d := type_tag(0x4000, 0)
	e := type_tag(0x5000, 0)
	f := type_tag(0x6000, 0)
	records := [
		unify_test_record(a, [unify_test_field(0, 32, .int_, 0), unify_test_field(8, 64, .pointer, 0)], []TypeMerge{}),
		unify_test_record(b, [unify_test_field(0, 32, .int_, 0), unify_test_field(1, 8, .unknown, 0),
			unify_test_field(16, 32, .int_, 0)], [TypeMerge{b, a}]),
		unify_test_record(c, [unify_test_field(4, 64, .int_, 0)], [TypeMerge{c, a}]),
		unify_test_record(d, [unify_test_field(8, 64, .int_, 0)], [TypeMerge{d, a}]),
		unify_test_record(e, [unify_test_field(0x40, 32, .int_, 0)], [TypeMerge{e, a}]),
		unify_test_record(f, [unify_test_field(0, 32, .int_, 0), unify_test_field(9, 8, .int_, 0)], [TypeMerge{f, a}]),
	]
	shapes := map[u64]TypeShape{}
	table := unify_types(&records, &shapes)
	assert table.stats.structs == 5
	assert table.stats.refused == 4
	index := table.struct_index(a)?
	assert table.struct_aliases(&table.structs[index]) == [b]
	fields := table.struct_fields(&table.structs[index])
	assert fields.len == 4
	assert fields[0].offset == 0 && fields[0].bits == 32
	assert fields[1].offset == 1 && fields[1].bits == 8
	assert fields[2].offset == 8 && fields[2].bits == 64
	assert fields[3].offset == 16 && fields[3].bits == 32
	assert table.group(b) == a
}

fn test_unifier_pointer_fields_links_result_links_and_record_order() {
	a := type_tag(0x1000, 0)
	aa := type_tag(0x1000, 32)
	b := type_tag(0x2000, 0)
	bb := type_tag(0x2000, 32)
	c := type_tag(0x3000, 1)
	records := [
		TypeRecord{
			views:  [RecordedView{a, 1}, RecordedView{aa, 1}]
			fields: [unify_test_field(8, 64, .pointer, aa), unify_test_field(4, 32, .int_, 0)]
		},
		TypeRecord{
			views:  [RecordedView{b, 1}, RecordedView{bb, 1}]
			fields: [unify_test_field(8, 64, .pointer, bb), unify_test_field(12, 32, .int_, 0)]
		},
		TypeRecord{ views: [RecordedView{c, 1}], fields: [unify_test_field(0, 64, .unknown, 0)], links: [TypeLink{ tag: a, callee: 0x2000, slot: 0 }] },
	]
	shapes := {
		u64(0x2000): unify_test_shape(b)
	}
	one := unify_types(&records, &shapes)
	reverse := [records[2].clone(), records[1].clone(), records[0].clone()]
	two := unify_types(&reverse, &shapes)
	assert one.structs == two.structs
	assert one.fields == two.fields
	assert one.groups == two.groups
	assert one.stats.structs == 3
	inner := one.struct_index(aa)?
	assert one.struct_aliases(&one.structs[inner]) == [bb]
	fields := one.struct_fields(&one.structs[inner])
	assert fields.len == 2 && fields[0].offset == 4 && fields[1].offset == 12
	outer := one.struct_index(a)?
	assert one.fields[one.structs[outer].fields_start].pointee == inner
	result_records := [TypeRecord{ views: [RecordedView{a, 0}, RecordedView{b, 0}], links: [TypeLink{ tag: a, callee: 0x2000, slot: type_result_slot }] }]
	result_shapes := {
		u64(0x2000): TypeShape{ result_tag: b }
	}
	result_table := unify_types(&result_records, &result_shapes)
	assert result_table.stats.structs == 1
}

fn test_unifier_member_and_global_objects_merge_but_reused_frame_slots_do_not() {
	owner := type_tag(0x9000, 0)
	f := type_tag(0x1000, 0)
	h := type_tag(0x2000, 0)
	m := type_tag(0x3000, 0)
	member := ObjectKey{ kind: .member, tag: owner, offset: 24 }
	frame := ObjectKey{ kind: .frame, offset: -48 }
	records := [
		TypeRecord{
			views:  [RecordedView{owner, 2}]
			fields: [unify_test_field(0, 64, .int_, 0), unify_test_field(8, 64, .int_, 0)]
			passes: [ObjectPass{member, 0x1000}, ObjectPass{member, 0x2000},
				ObjectPass{member, 0x4000}]
		},
		TypeRecord{ passes: [ObjectPass{frame, 0x1000}, ObjectPass{frame, 0x3000}] },
		unify_test_record(f, [unify_test_field(0, 64, .int_, 0)], []TypeMerge{}),
		unify_test_record(h, [unify_test_field(8, 64, .int_, 0)], []TypeMerge{}),
		unify_test_record(m, [unify_test_field(0, 64, .int_, 0), unify_test_field(16, 64, .int_, 0)], []TypeMerge{}),
	]
	shapes := {
		u64(0x1000): unify_test_shape(f)
		u64(0x2000): unify_test_shape(h)
		u64(0x3000): unify_test_shape(m)
		u64(0x4000): TypeShape{}
	}
	table := unify_types(&records, &shapes)
	index := table.struct_index(f)?
	assert table.struct_aliases(&table.structs[index]) == [h]
	assert table.group(h) == f
	assert table.group(m) == m
	assert table.by_callers == [CallerGroup{0x4000, f}]
	assert table.stats.object_pairs == 1
	global_object := ObjectKey{ kind: .global, address: 0x8000 }
	globals := [
		TypeRecord{
			passes: [ObjectPass{global_object, 0x1000}, ObjectPass{global_object, 0x3000},
				ObjectPass{ObjectKey{ kind: .struct_, tag: f }, 0x4000},
				ObjectPass{ObjectKey{ kind: .struct_, tag: h }, 0x4000}]
		},
		unify_test_record(f, [unify_test_field(0, 64, .int_, 0)], []TypeMerge{}),
		unify_test_record(h, [unify_test_field(8, 64, .int_, 0)], []TypeMerge{}),
		unify_test_record(m, [unify_test_field(16, 64, .int_, 0)], []TypeMerge{}),
	]
	global_table := unify_types(&globals, &shapes)
	assert global_table.group(m) == f
	assert global_table.group(h) == h
	assert global_table.by_callers.len == 0
}

fn test_unifier_local_values_join_layouts_without_claiming_one_object_type() {
	f := type_tag(0x1000, 0)
	h := type_tag(0x2000, 0)
	local := type_tag(0x5000, type_local_base)
	records := [
		unify_test_record(f, [unify_test_field(0, 64, .int_, 0)], []TypeMerge{}),
		unify_test_record(h, [unify_test_field(0, 64, .int_, 0)], []TypeMerge{}),
		unify_test_record(local, [unify_test_field(0, 64, .int_, 0)], [TypeMerge{local, f},
			TypeMerge{local, h}]),
	]
	shapes := map[u64]TypeShape{}
	table := unify_types(&records, &shapes)
	index := table.struct_index(f)?
	assert table.struct_aliases(&table.structs[index]) == [h, local]
	assert table.group(h) == h && table.group(local) == local
	direct_records := [
		unify_test_record(f, [unify_test_field(0, 64, .int_, 0)], []TypeMerge{}),
		unify_test_record(h, [unify_test_field(0, 64, .int_, 0)], [TypeMerge{h, f}]),
	]
	direct := unify_types(&direct_records, &shapes)
	assert direct.group(h) == f
}

fn test_unifier_class_boundaries_known_and_observed_extents() {
	class_a := class_tag(1)
	class_b := class_tag(2)
	good := type_tag(0x1000, 0)
	too_large := type_tag(0x2000, 0)
	records := [
		unify_test_record(class_a, [unify_test_field(0, 64, .pointer, 0)], []TypeMerge{}),
		unify_test_record(class_b, [unify_test_field(0, 64, .pointer, 0)], [TypeMerge{class_b, class_a}]),
		unify_test_record(good, [unify_test_field(0, 64, .pointer, 0),
			unify_test_field(8, 32, .int_, 0)], [TypeMerge{good, class_a}]),
		unify_test_record(too_large, [unify_test_field(0, 64, .pointer, 0),
			unify_test_field(16, 32, .int_, 0)], [TypeMerge{too_large, class_a}]),
	]
	shapes := map[u64]TypeShape{}
	sizes := {
		1: u32(16)
		2: u32(16)
	}
	table := unify_types_classes(&records, &shapes, &sizes)
	assert table.stats.structs == 3
	assert table.stats.refused_classes == 1
	assert table.stats.refused == 1
	assert table.structs[table.struct_index(good)?].tag == class_a
	assert table.structs[table.struct_index(too_large)?].tag == too_large
	observed := unify_types(&records, &shapes)
	assert observed.stats.structs == 4
	assert observed.stats.refused == 2
	assert observed.stats.refused_classes == 1
}

fn test_unifier_preserves_float_access_field_names_and_record_pointee_tags() {
	a := type_tag(0x1000, 0)
	b := type_tag(0x1000, 32)
	types := TypeFacts{
		views:      [StructView{ tag: a, fields_start: 0, fields_len: 2 },
			StructView{ tag: b, fields_start: 2, fields_len: 2 }]
		fields:     [
			TypeField{ offset: 0, bits: 64, kind: .pointer, pointee: 1, name: 'next' },
			TypeField{ offset: 8, bits: 32, kind: .int_ },
			TypeField{ offset: 4, bits: 32, kind: .float_, name: 'value' },
			TypeField{ offset: 4, bits: 32, kind: .int_ },
		]
		first_role: type_first_returned
	}
	record := type_record(&types)?
	assert record.first_role == type_first_returned
	assert record.fields[0].pointee == b
	assert record.fields[0].name == 'next'
	records := [record.clone()]
	shapes := map[u64]TypeShape{}
	table := unify_types(&records, &shapes)
	i := table.struct_index(a)?
	j := table.struct_index(b)?
	first := &table.fields[table.structs[i].fields_start]
	assert first.name == 'next' && first.pointee == j
	inner := &table.fields[table.structs[j].fields_start]
	assert inner.kind == .unknown && inner.float_ && inner.name == 'value'
	empty := TypeFacts{}
	assert type_record(&empty) == none
}

fn test_unifier_large_sorted_field_sets_keep_order_and_balanced_storage() {
	mut records := []TypeRecord{}
	base := type_tag(0x1000, 0)
	for i in 0 .. 256 {
		tag := type_tag(u64(0x1000 + i), 0)
		merges := if i == 0 { []TypeMerge{} } else { [TypeMerge{tag, base}] }
		records << unify_test_record(tag, [unify_test_field(0, 32, .int_, 0),
			unify_test_field(u32(8 + i * 8), 64, .int_, 0)], merges)
	}
	shapes := map[u64]TypeShape{}
	table := unify_types(&records, &shapes)
	assert table.structs.len == 1
	assert table.fields.len == 257
	assert table.aliases.len == 255
	for i in 1 .. table.fields.len {
		assert table.fields[i].offset == u32(i * 8)
	}
	assert table.stats.merged == 255
	mut work := TypeUnifier{}
	mut root := -1
	for i in 0 .. 4096 {
		field := UnifyField{ offset: u32(i * 8), bits: 64, kind: .int_ }
		work.nodes << UnifyNode{ field: field, end: field.end() }
		root = work.insert_node(root, i)
	}
	assert work.height(root) <= 16
	order := work.node_indices(root)
	assert order.len == 4096
	for i, node in order {
		assert work.nodes[node].field.offset == u32(i * 8)
	}
}
