// vtest vflags: -ownership
module pipeline

import analysis
import discover
import metadata
import os
import project

fn declaration_test_model() metadata.Index {
	mut model := metadata.Index{
		classes:          [
			metadata.Class{ name: 'A', ident: 'A', size: 16, source: 'rtti', status: 'rtti', hierarchy: 'rtti', type_info: 0x3000, derived: [2] },
			metadata.Class{ name: 'B', ident: 'B', size: 16, source: 'rtti', status: 'rtti', hierarchy: 'rtti', type_info: 0x3100, derived: [2] },
			metadata.Class{
				name:      'Derived'
				ident:     'Derived'
				size:      48
				source:    'rtti'
				status:    'rtti'
				hierarchy: 'rtti'
				type_info: 0x3200
				bases:     [
					metadata.Base{ class: 0, offset: 0, offset_known: true, status: 'rtti' },
					metadata.Base{ class: 1, offset: 24, offset_known: true, status: 'rtti' },
				]
				derived:   [3]
			},
			metadata.Class{ name: 'Child', ident: 'Child', size: 56, source: 'code', status: 'likely', hierarchy: 'likely', bases: [metadata.Base{ class: 2, offset: 0, offset_known: true, status: 'likely', evidence: metadata.class_edge_store_order }] },
		]
		class_tables:     [
			metadata.ClassTable{ class: 0, address: 0x2000, first_slot: 0, len: 2 },
			metadata.ClassTable{ class: 1, address: 0x2200, first_slot: 2, len: 1 },
			metadata.ClassTable{ class: 2, address: 0x2400, first_slot: 3, len: 3 },
			metadata.ClassTable{ class: 2, address: 0x2600, offset: 24, first_slot: 6, len: 1 },
			metadata.ClassTable{ class: 3, address: 0x2800, first_slot: 7, len: 3 },
		]
		slots:            [
			metadata.ClassSlot{ function: 0x100, owner: 0, kind: .destructor },
			metadata.ClassSlot{ function: 0x110, owner: 0, kind: .introduced },
			metadata.ClassSlot{ function: 0x120, owner: 1, kind: .introduced },
			metadata.ClassSlot{ function: 0x100, owner: 0, kind: .inherited },
			metadata.ClassSlot{ function: 0x130, owner: 2, kind: .override_ },
			metadata.ClassSlot{ function: 0x140, owner: 2, kind: .introduced },
			metadata.ClassSlot{ function: 0x150, owner: 1, kind: .thunk, target: 0x120, adjust: -24, likely: true },
			metadata.ClassSlot{ function: 0x100, owner: 0, kind: .inherited },
			metadata.ClassSlot{ function: 0x130, owner: 2, kind: .inherited },
			metadata.ClassSlot{ function: 0x140, owner: 2, kind: .inherited },
		]
		structors:        [
			metadata.Structor{ function: 0x100, class: 0, kind: .destructor, evidence: metadata.structor_slot },
			metadata.Structor{ function: 0x160, class: 2, kind: .constructor, evidence: metadata.structor_installs | metadata.structor_after_alloc },
		]
		table_references: [metadata.TableReference{ table: 2, function: 0x160 }]
	}
	for i, table in model.class_tables {
		for k in 0 .. table.len {
			model.roles << metadata.ClassRole{ function: model.slots[table.first_slot + k].function, kind: .slot, class: table.class, table: i, slot: k }
		}
	}
	for i, structor in model.structors {
		model.roles << metadata.ClassRole{ function: structor.function, kind: .structor, class: structor.class, structor: i }
	}
	return model
}

fn declaration_test_program() discover.Program {
	return discover.Program{
		functions: [
			discover.Function{ address: 0x100, name: '_ZN1AD1Ev', short_name: 'A::~A', c_name: 'A__dtor', source: 'symbol' },
			discover.Function{ address: 0x110, name: 'read', short_name: 'A::read', c_name: 'A__read', source: 'symbol' },
			discover.Function{ address: 0x120, name: 'right', short_name: 'B::right', c_name: 'B__right', source: 'symbol' },
			discover.Function{ address: 0x130, name: 'read', short_name: 'Derived::read', c_name: 'Derived__read', source: 'symbol' },
			discover.Function{ address: 0x140, name: 'extra', short_name: 'Derived::extra', c_name: 'Derived__extra', source: 'symbol' },
			discover.Function{ address: 0x150, name: 'thunk', source: 'vtable' },
			discover.Function{ address: 0x160, name: 'ctor', short_name: 'Derived::Derived', c_name: 'Derived__ctor', source: 'symbol' },
		]
	}
}

fn declaration_test_types() project.TypeLibrary {
	text := 'enum Mode { mode_a = 1, mode_b = 2 }; typedef int (*Visitor)(struct Context *ctx, double value); struct Context { uint64_t cookie; enum Mode mode; }; struct A { void *vt; int count; float weight; }; struct Derived { void *vt; int count; float weight; struct Context *next; void *other_vt; int other_value; uint32_t extra; Visitor visit; };'
	return project.parse_types(&text, false) or { panic(err) }
}

fn declaration_test_table() analysis.TypeTable {
	return analysis.TypeTable{
		structs: [
			analysis.MergedStruct{ tag: analysis.class_tag(0), fields_start: 0, fields_len: 2 },
			analysis.MergedStruct{ tag: analysis.class_tag(1), fields_start: 2, fields_len: 0 },
			analysis.MergedStruct{ tag: analysis.class_tag(2), fields_start: 2, fields_len: 6 },
			analysis.MergedStruct{ tag: analysis.class_tag(3), fields_start: 8, fields_len: 1 },
			analysis.MergedStruct{ tag: analysis.type_tag(0x1000, 0), fields_start: 9, fields_len: 2, aliases_start: 0, aliases_len: 1 },
			analysis.MergedStruct{ tag: analysis.type_tag(0x2000, 0), fields_start: 11, fields_len: 2 },
		]
		fields:  [analysis.MergedField{ offset: 8, bits: 32, kind: .int_ },
			analysis.MergedField{ offset: 12, bits: 32, kind: .float_, float_: true },
			analysis.MergedField{ offset: 8, bits: 64 },
			analysis.MergedField{ offset: 16, bits: 64, kind: .pointer },
			analysis.MergedField{ offset: 32, bits: 32, kind: .int_ },
			analysis.MergedField{ offset: 36, bits: 32, kind: .int_ },
			analysis.MergedField{ offset: 40, bits: 64, kind: .pointer },
			analysis.MergedField{ offset: 56, bits: 64 }, analysis.MergedField{ offset: 48, bits: 64 },
			analysis.MergedField{ offset: 4, bits: 32 },
			analysis.MergedField{ offset: 8, bits: 64, kind: .float_, float_: true },
			analysis.MergedField{ offset: 4, bits: 32 },
			analysis.MergedField{ offset: 8, bits: 64, kind: .float_, float_: true }]
		aliases: [analysis.type_tag(0x3000, 0)]
		stats:   analysis.UnifyStats{ structs: 6, tags: 7, views: 10 }
	}
}

fn compile_declaration_fixture(header &string, source &string) {
	path := os.join_path(os.vtmp_dir(), 'decomp_class_declarations_${os.getpid()}')
	os.mkdir_all(path) or { panic(err) }
	defer { os.rmdir_all(path) or {} }
	os.write_file(os.join_path(path, 'types.h'), *header) or { panic(err) }
	file := os.join_path(path, 'fixture.c')
	binary := os.join_path(path, 'fixture')
	os.write_file(file, '#include "types.h"\n' + *source) or { panic(err) }
	result := os.exec(['cc', '-std=gnu11', '-Wall', '-Wextra', '-Werror', file.clone(), '-o',
		binary.clone()])
	assert result.exit_code == 0, result.output + '\n' + *header
	run := os.exec([binary])
	assert run.exit_code == 0, run.output
}

fn test_class_declarations_compile_and_keep_all_offsets() {
	model := declaration_test_model()
	program := declaration_test_program()
	user := declaration_test_types()
	types := build_class_types(&model, &program, &user)
	table := declaration_test_table()
	flow := ClassFlow{ fields: [FlowField{ owner: 2, offset: 16, class_id: 0 }] }
	decl := type_declarations(&table, &model, &types, &user, &flow) or { panic(err) }
	assert types.tag(0) == 'A_class'
	assert types.tag(2) == 'Derived_class'
	assert (types.slot_name(2, 1) or { panic('missing inherited slot') }) == 'vf1_read'
	assert (types.slot_name(2, 2) or { panic('missing introduced slot') }) == 'vf2_extra'
	assert decl.class_stats.moved == 1
	assert decl.class_stats.copied == 2
	assert decl.class_stats.beyond_size == 1
	assert decl.class_stats.pointer_fields == 1
	assert decl.struct_stats.identical_layouts == 1
	assert decl.struct_stats.aliases == 1
	assert decl.struct_stats.project_records == 3
	assert (types.this_class(&model, 0x100) or { panic('missing destructor class') }) == 0
	assert (types.this_class(&model, 0x150) or { panic('missing thunk class') }) == 1
	assert (types.this_class(&model, 0x160) or { panic('missing constructor class') }) == 2
	vptrs := types.vptrs(3)
	assert vptrs.len == 2 && vptrs[1].offset == 24 && vptrs[1].member == 'B_base.vt'
	assert types.overlaps_vptr(3, 28, 64)
	assert !types.overlaps_vptr(3, 32, 32)
	source := '
_Static_assert(sizeof(struct A_class) == 16, "A size");
_Static_assert(offsetof(struct A_class, count) == 8, "inherited int");
_Static_assert(offsetof(struct A_class, weight) == 12, "float alias");
_Static_assert(offsetof(struct A_class, weight_bits) == 12, "integer float lane");
_Static_assert(offsetof(struct A_class, f0x8_64) == 8, "overlap");
_Static_assert(offsetof(struct Derived_class, B_base) == 24, "secondary base");
_Static_assert(offsetof(struct Derived_class, B_base.vt) == 24, "secondary vptr");
_Static_assert(offsetof(struct Derived_class, next) == 16, "project field");
_Static_assert(offsetof(struct Derived_class, f0x10_p) == 16, "flow pointer");
_Static_assert(offsetof(struct Derived_class, visit) == 40, "callback lane");
_Static_assert(offsetof(struct Derived_class, f0x38_64) == 56, "beyond size retained");
_Static_assert(sizeof(struct Derived_class) == 64, "observed extent");
_Static_assert(sizeof(struct Child) == 56, "beyond-size member not inherited");
_Static_assert(offsetof(struct Child, f0x30_64) == 48, "child starts at parent extent");
_Static_assert(offsetof(struct Derived_class_vtbl, vf1_read) == 8, "inherited slot");
_Static_assert(offsetof(struct Derived_class_vtbl, vf2_extra) == 16, "new slot");
_Static_assert(sizeof(struct Derived_class_vtbl) == 24, "slot widths");
_Static_assert(sizeof(struct type_10000000) == 16, "anonymous recovered layout");
_Static_assert(sizeof(struct type_20000000) == 16, "identical layout alias");
_Static_assert(sizeof(struct type_30000000) == 16, "merged tag alias");
static int callback(struct Context *context, double value) { return (int)context->cookie + (int)value; }
int main(void) { struct Context context = { .cookie = 7 }; struct Derived object = { .visit = callback }; struct Derived_class view = {0}; view.count = 3; view.f0x10_p = 0; return object.visit(&context, 2.0) == 9 && view.count == 3 ? 0 : 1; }
'
	compile_declaration_fixture(&decl.text, &source)
}

fn test_class_reports_keep_evidence_slots_and_thunks() {
	model := declaration_test_model()
	program := declaration_test_program()
	s := Session{ metadata: model, program: program }
	classes := s.classes_tsv()
	assert classes.split_into_lines().len == 5
	assert classes.contains('store-order') && classes.contains('Derived__ctor')
	methods := s.methods_tsv()
	assert methods.split_into_lines().len == 11
	assert methods.contains('thunk-0x18\tlikely\tno\tB__right')
	header := s.class_header_lines(0x130)
	assert header.contains('overrides') && header.contains('also inherited by 1 class')
	ctor := s.class_header_lines(0x160)
	assert ctor.contains('constructor candidate of Derived') && ctor.contains('after-alloc')
	page := s.class_page(2) or { panic(err) }
	assert page.contains('referenced by: Derived__ctor') && page.contains('-0x18 to')
	filter := 'derived'
	matching := s.matching_classes(&filter)
	assert matching == [2]
	tree := s.class_list(&matching, true)
	assert tree.contains('A [') && tree.contains('B [') && tree.contains('Derived [') && tree.contains('Child [')
}

fn test_class_name_suffixes_match_source_rules() {
	for pair in [['node::BaseObject::MemoryInfo', 'MemoryInfo'], ['Rect::~Rect', '~Rect'],
		['a::B<x::y>::f<int>', 'f']] {
		assert class_last_component(&pair[0]) == pair[1]
	}
	destructor := '~Rect'
	operator := 'operator=='
	assert class_member_identifier(&destructor) == 'dtor'
	assert class_member_identifier(&operator) == 'operator___'
}

fn test_unknown_base_extent_does_not_absorb_every_derived_field() {
	model := metadata.Index{
		classes:      [metadata.Class{ name: 'UnknownBase', ident: 'UnknownBase' },
			metadata.Class{ name: 'WideStore', ident: 'WideStore', bases: [metadata.Base{ class: 0, offset_known: true }] }]
		class_tables: [metadata.ClassTable{ class: 0, address: 0x1000, len: 1 },
			metadata.ClassTable{ class: 1, address: 0x2000, first_slot: 1, len: 1 }]
		slots:        [metadata.ClassSlot{ function: 0x3000 }, metadata.ClassSlot{ function: 0x3000 }]
	}
	program := discover.Program{}
	user := project.TypeLibrary{}
	types := build_class_types(&model, &program, &user)
	table := analysis.TypeTable{
		structs: [
			analysis.MergedStruct{ tag: analysis.class_tag(0), fields_len: 1 },
			analysis.MergedStruct{ tag: analysis.class_tag(1), fields_start: 1, fields_len: 2 },
		]
		fields:  [analysis.MergedField{ offset: 8, bits: 64 },
			analysis.MergedField{ offset: 8, bits: 128 }, analysis.MergedField{ offset: 16, bits: 64 }]
	}
	flow := ClassFlow{}
	decl := type_declarations(&table, &model, &types, &user, &flow) or { panic(err) }
	assert decl.class_stats.moved == 1
	source := '_Static_assert(offsetof(struct WideStore, f0x10_64) == 16, "straddling base access preserves derived offset"); _Static_assert(sizeof(struct WideStore) == 24, "overlapping fields share bytes"); int main(void) { return 0; }'
	compile_declaration_fixture(&decl.text, &source)
}
