// vtest vflags: -ownership
module metadata

import discover
import image
import os
import x86

struct ClassBuilt {
	img     image.Image
	program discover.Program
	index   Index
}

fn class_build_fixture(suffix &string, flags &[]string, use_rtti bool) ClassBuilt {
	cxx := os.find_abs_path_of_executable('c++') or { panic('class regression requires host C++ compiler') }
	dir := os.join_path(os.vtmp_dir(), 'decomp_class_model_${os.getpid()}_${*suffix}')
	os.mkdir_all(dir) or { panic(err) }
	defer { os.rmdir_all(dir) or {} }
	source := os.join_path(dir, 'model.cpp')
	second := os.join_path(dir, 'second.cpp')
	binary := os.join_path(dir, 'model')
	os.write_file(source, $embed_file('testdata/class_model.cpp').to_string()) or { panic(err) }
	os.write_file(second, $embed_file('testdata/class_second.cpp').to_string()) or { panic(err) }
	mut args := [cxx.clone(), '-O2', '-o', binary.clone(), source.clone(), second.clone()]
	args << flags
	build := os.exec(args)
	assert build.exit_code == 0, build.output
	img := image.open(binary.clone()) or { panic(err) }
	program := discover.discover(&img, &discover.Options{}) or { panic(err) }
	index := analyze_program(&img, &program, &ClassOptions{ use_rtti: use_rtti })
	return ClassBuilt{img, program, index}
}

fn class_named(index &Index, name &string) int {
	mut found := -1
	for i, c in index.classes {
		if c.name == *name {
			assert found < 0, 'ambiguous ${*name}'
			found = i
		}
	}
	assert found >= 0, 'missing ${*name} in ${index.classes.map(it.name)}'
	return found
}

fn class_symbol(img &image.Image, name &string) u64 {
	for s in img.symbols { if s.name == *name { return s.address } }
	panic('missing symbol ${*name}')
}

fn class_kinds(index &Index, class int) []MethodKind {
	i := index.class_table(class, 0) or { panic('missing primary table') }
	t := index.class_tables[i]
	mut out := []MethodKind{}
	for s in t.first_slot .. t.first_slot + t.len { out << index.slots[s].kind }
	return out
}

fn class_owners(index &Index, class int) []string {
	i := index.class_table(class, 0) or { panic('missing primary table') }
	t := index.class_tables[i]
	mut out := []string{}
	for s in t.first_slot .. t.first_slot + t.len {
		owner := index.slots[s].owner
		out << if owner < 0 { '-' } else { index.classes[owner].name.clone() }
	}
	return out
}

fn test_class_code_value_bounds_and_meet() {
	assert ClassValue{ kind: .this_, offset: 2147483647 }.plus(1).kind == .unknown
	assert ClassValue{ kind: .new_, offset: -2147483648 }.plus(-1).kind == .unknown
	assert ClassValue{ kind: .address, address: 0 }.plus(-1).kind == .unknown
	assert ClassValue{ kind: .address, address: ~u64(0) }.plus(1).kind == .unknown
	assert ClassValue{ kind: .constant, offset: 0x7fffffffffffffff }.plus(1).kind == .unknown
	assert ClassValue{ kind: .this_, offset: 16 }.plus(-8).offset == 8
	// Unequal incoming values fall to unknown; unreachable blocks stay unvisited.
	mut f := discover.Function{ address: 0x1000 }
	bytes := [u8(0x48), 0x89, 0xfb, 0x48, 0x8d, 0x05, 0xf6, 0x0f, 0, 0, 0x48, 0x89, 0x03, 0x48,
		0x89, 0xf8, 0xc3]
	mut at := 0
	mut ids := []int{}
	for at < bytes.len {
		ins := x86.decode(&bytes[at..], u64(0x1000 + at)) or { panic(err) }
		at += ins.length
		ids << f.instructions.len
		f.instructions << ins
	}
	f.blocks << discover.Block{ address: 0x1000, end_address: 0x1000 + u64(bytes.len), instructions: ids, end: .ret }
	program := discover.Program{ functions: [f] }
	img := image.Image{ data: bytes.clone(), mappings: [image.Mapping{ va: 0x1000, size: u64(bytes.len), file_size: u64(bytes.len), readable: true, executable: true }] }
	aps := [u64(0x2000)]
	functions := [0]
	facts := class_walk(&img, &program, &aps, &functions)
	assert facts.skipped == 0 && facts.functions.len == 1
	assert facts.events.any(it.kind == .store && it.base == .this_ && it.offset == 0 && it.table == 0)
	assert facts.events.any(it.kind == .return_ && it.returns_this)
}

fn test_class_vote_resolution_and_cycle_breaking() {
	votes := [ClassVote{0, 1, 0, 4, class_edge_store_order},
		ClassVote{0, 2, 0, 1, class_edge_structor_call},
		ClassVote{1, 2, 0, 2, class_edge_structor_call}, ClassVote{3, 4, 0, 5, class_edge_store_order},
		ClassVote{4, 3, 0, 5, class_edge_store_order}]
	mut edges := class_resolve_votes(5, &votes)
	assert edges[0].items.len == 1 && edges[0].items[0].class == 1
	assert edges[1].items.len == 1 && edges[1].items[0].class == 2
	assert edges[3].items.len == 0 && edges[4].items.len == 0
	edges[2].items << ClassEdge{ class: 0, known: true }
	assert class_break_cycles(mut edges) == 1
	assert edges[2].items.len == 0
}

fn test_class_rtti_symbols_slots_virtual_bases_and_sizes() {
	$if linux {
		label := 'rtti'
		flags := []string{}
		b := class_build_fixture(&label, &flags, true)
		index := &b.index
		base_name := 'Base'
		mid_name := 'Mid'
		leaf_name := 'Leaf'
		multi_name := 'Multi'
		diamond_name := 'Diamond'
		base := class_named(index, &base_name)
		mid := class_named(index, &mid_name)
		leaf := class_named(index, &leaf_name)
		multi := class_named(index, &multi_name)
		diamond := class_named(index, &diamond_name)
		assert index.classes[mid].hierarchy == 'rtti'
		assert index.classes[mid].bases.len == 1 && index.classes[mid].bases[0].class == base && index.classes[mid].bases[0].offset_known
		assert class_kinds(index, base) == [MethodKind.destructor, .deleting_destructor, .introduced,
			.introduced]
		assert class_kinds(index, mid) == [MethodKind.destructor, .deleting_destructor, .override_,
			.inherited, .introduced]
		assert class_owners(index, mid) == ['Mid', 'Mid', 'Mid', 'Base', 'Mid']
		assert class_kinds(index, leaf) == [MethodKind.destructor, .deleting_destructor, .inherited,
			.inherited, .override_, .introduced]
		assert class_owners(index, leaf) == ['Leaf', 'Leaf', 'Mid', 'Base', 'Leaf', 'Leaf']
		assert index.classes[mid].derived == [leaf]
		assert index.classes[multi].bases.len == 2 && index.classes[multi].bases[1].offset == 16
		secondary := index.class_table(multi, 16) or { panic('missing secondary') }
		table := &index.class_tables[secondary]
		method_name := '_ZN5Multi2a2Ev'
		method := class_symbol(&b.img, &method_name)
		thunk := &index.slots[table.first_slot + 2]
		assert thunk.kind == .thunk && thunk.target == method && thunk.adjust == -16
		assert index.classes[diamond].bases.len == 2
		assert index.class_table(diamond, 8) != none && index.class_table(diamond, 16) != none
		assert index.class_stats.construction_tables == 4, '${index.class_stats}'
		vr_name := 'VR'
		vr := class_named(index, &vr_name)
		assert index.classes[vr].vtables.len == 0
		for name in ['Box<int>', 'Box<double>'] {
			c := class_named(index, &name)
			assert class_kinds(index, c) == [MethodKind.destructor, .deleting_destructor, .introduced]
		}
		ctor_name := '_ZN3MidC2Ev'
		ctor := class_symbol(&b.img, &ctor_name)
		assert index.structors.any(it.function == ctor && it.class == mid && it.kind == .constructor)
		assert index.classes[mid].size == 16, 'Mid size ${index.classes[mid].size}'
		assert index.class_base_offset(leaf, base)? == 0
		impls := index.class_implementations(base, 0, 2)
		assert impls.len == 2
		mut same := []int{}
		for i, c in index.classes { if c.name == '(anonymous namespace)::Same' { same << i } }
		assert same.len == 2, 'anonymous names: ${index.classes.map(it.name)}'
		assert index.classes[same[0]].ident != index.classes[same[1]].ident
		inferred := analyze_program(&b.img, &b.program, &ClassOptions{ use_rtti: false })
		evaluation := compare_classes(index, &inferred)
		assert evaluation.wrong == 0 && evaluation.correct >= 1, '${evaluation}'
	}
}

fn test_class_stripped_and_inferred_models() {
	$if linux {
		label := 'stripped'
		flags := ['-s']
		b := class_build_fixture(&label, &flags, true)
		base_name := 'Base'
		mid_name := 'Mid'
		base := class_named(&b.index, &base_name)
		mid := class_named(&b.index, &mid_name)
		assert class_kinds(&b.index, base)[..2] == [MethodKind.destructor, .deleting_destructor]
		primary := b.index.class_table(base, 0)?
		assert b.index.slots[b.index.class_tables[primary].first_slot].likely
		assert b.index.names.any(it.full == 'Mid::vf4')
		assert b.index.names.any(it.full == 'Base::vf3')
		assert b.index.classes[mid].size == 16
		plain_label := 'no_rtti'
		plain_flags := ['-fno-rtti']
		plain := class_build_fixture(&plain_label, &plain_flags, true)
		pmid := class_named(&plain.index, &mid_name)
		pbase := class_named(&plain.index, &base_name)
		assert plain.index.class_stats.with_rtti == 0
		assert plain.index.classes[pmid].bases.len == 1
		assert plain.index.classes[pmid].bases[0].class == pbase && plain.index.classes[pmid].bases[0].status == 'likely'
		bare_label := 'bare'
		bare_flags := ['-fno-rtti', '-s']
		bare := class_build_fixture(&bare_label, &bare_flags, true)
		assert bare.index.classes.len == plain.index.classes.len, 'bare ${bare.index.classes.len}, named ${plain.index.classes.len}'
		assert bare.index.classes.all(it.name.starts_with('class_'))
		assert bare.index.class_stats.edges_likely >= 1
	}
}

struct ClassTestFixup {
	offset int
	target string
}

struct ClassTestPe {
mut:
	text     []u8
	data     []u8
	labels   map[string]u64
	relative []ClassTestFixup
	rvas     []ClassTestFixup
	pointers []ClassTestFixup
}

fn ct_put32(mut bytes []u8, at int, value u32) {
	for i in 0 .. 4 { bytes[at + i] = u8(value >> (8 * i)) }
}

fn ct_put64(mut bytes []u8, at int, value u64) {
	for i in 0 .. 8 { bytes[at + i] = u8(value >> (8 * i)) }
}

fn (mut p ClassTestPe) code_label(name string) {
	for p.text.len % 16 != 0 { p.text << u8(0xcc) }
	p.labels[name] = u64(0x140001000) + u64(p.text.len)
}

fn (mut p ClassTestPe) raw(bytes []u8) { p.text << bytes }

fn (mut p ClassTestPe) rel(opcode []u8, target string) {
	p.text << opcode
	p.relative << ClassTestFixup{p.text.len, target}
	p.text << [u8(0), 0, 0, 0]
}

fn (mut p ClassTestPe) data_label(name string) {
	for p.data.len % 8 != 0 { p.data << u8(0) }
	p.labels[name] = u64(0x140002000) + u64(p.data.len)
}

fn (mut p ClassTestPe) word(value u32) {
	for i in 0 .. 4 { p.data << u8(value >> (8 * i)) }
}

fn (mut p ClassTestPe) rva(target string) {
	p.rvas << ClassTestFixup{p.data.len, target}
	p.word(0)
}

fn (mut p ClassTestPe) pointer(target string) {
	p.pointers << ClassTestFixup{p.data.len, target}
	for _ in 0 .. 8 { p.data << u8(0) }
}

fn (mut p ClassTestPe) type_(label string, name string) {
	p.data_label(label)
	for _ in 0 .. 16 { p.data << u8(0) }
	p.data << name.bytes()
	p.data << u8(0)
}

fn (mut p ClassTestPe) bcd(label string, td string, contained u32, offset u32, chd string) {
	p.data_label(label)
	p.rva(td)
	p.word(contained)
	p.word(offset)
	p.word(0xffffffff)
	p.word(0)
	p.word(0x40)
	p.rva(chd)
}

fn (mut p ClassTestPe) hierarchy(label string, array string, entries []string, attributes u32) {
	p.data_label(array.clone())
	for entry in entries { p.rva(entry.clone()) }
	p.data_label(label)
	p.word(0)
	p.word(attributes)
	p.word(u32(entries.len))
	p.rva(array)
}

fn (mut p ClassTestPe) locator(label string, offset u32, td string, chd string) {
	p.data_label(label.clone())
	p.word(1)
	p.word(offset)
	p.word(0)
	p.rva(td)
	p.rva(chd)
	p.rva(label)
}

fn (mut p ClassTestPe) table(label string, locator string, entries []string, rtti bool) {
	if rtti { p.pointer(locator) }
	p.data_label(label)
	for entry in entries { p.pointer(entry.clone()) }
}

fn class_msvc_image(rtti bool, callbacks bool) image.Image {
	mut p := ClassTestPe{}
	p.code_label('main')
	p.raw([u8(0x48), 0x83, 0xec, 0x28])
	for target in ['base_ctor', 'derived_ctor', 'multi_ctor', 'multi_i2f'] {
		p.rel([u8(0xe8)], target.clone())
	}
	if callbacks { p.rel([u8(0x48), 0x8d, 0x05], 'callbacks') }
	p.raw([u8(0x48), 0x83, 0xc4, 0x28, 0xc3])
	p.code_label('base_ctor')
	p.rel([u8(0x48), 0x8d, 0x05], 'base_vft')
	p.raw([u8(0x48), 0x89, 0x01, 0x48, 0x89, 0xc8, 0xc3])
	for kind in ['derived', 'multi'] {
		p.code_label('${kind}_ctor')
		p.raw([u8(0x53), 0x48, 0x83, 0xec, 0x20, 0x48, 0x89, 0xcb])
		p.rel([u8(0xe8)], 'base_ctor')
		p.rel([u8(0x48), 0x8d, 0x05], '${kind}_vft')
		p.raw([u8(0x48), 0x89, 0x03])
		if kind == 'multi' {
			p.rel([u8(0x48), 0x8d, 0x05], 'multi_i2_vft')
			p.raw([u8(0x48), 0x89, 0x43, 0x08])
		}
		p.raw([u8(0x48), 0x89, 0xd8, 0x48, 0x83, 0xc4, 0x20, 0x5b, 0xc3])
	}
	for k, kind in ['base', 'derived', 'multi'] {
		p.code_label('${kind}_sdd')
		p.raw([u8(0x53), 0x48, 0x83, 0xec, 0x20, 0x48, 0x89, 0xcb])
		p.rel([u8(0x48), 0x8d, 0x05], '${kind}_vft')
		p.raw([u8(0x48), 0x89, 0x01, 0xf6, 0xc2, 1, 0x74, 0x0d, 0xba])
		size := u32(16 + 8 * k)
		for shift in 0 .. 4 { p.text << u8(size >> (8 * shift)) }
		p.raw([u8(0x48), 0x89, 0xd9])
		p.rel([u8(0xe8)], 'delete')
		p.raw([u8(0x48), 0x89, 0xd8, 0x48, 0x83, 0xc4, 0x20, 0x5b, 0xc3])
	}
	for k, label in ['base_f', 'base_g', 'derived_f', 'multi_i2f', 'i2_f'] {
		p.code_label(label.clone())
		p.raw([u8(0xb8), u8(0x10 + k), 0, 0, 0, 0xc3])
	}
	p.code_label('multi_i2f_thunk')
	p.raw([u8(0x48), 0x83, 0xe9, 8])
	p.rel([u8(0xe9)], 'multi_i2f')
	p.code_label('delete')
	p.raw([u8(0xc3)])
	if rtti {
		for pair in [['base', 'Base'], ['derived', 'Derived'], ['i2', 'I2'], ['multi', 'Multi']] {
			p.type_('td_${pair[0]}', '.?AV${pair[1]}@@')
		}
		p.bcd('bcd_base', 'td_base', 0, 0, 'chd_base')
		p.bcd('bcd_derived', 'td_derived', 1, 0, 'chd_derived')
		p.bcd('bcd_i2', 'td_i2', 0, 8, 'chd_i2')
		p.bcd('bcd_i2_self', 'td_i2', 0, 0, 'chd_i2')
		p.bcd('bcd_multi', 'td_multi', 2, 0, 'chd_multi')
		p.hierarchy('chd_base', 'bca_base', ['bcd_base'], 0)
		p.hierarchy('chd_derived', 'bca_derived', ['bcd_derived', 'bcd_base'], 0)
		p.hierarchy('chd_i2', 'bca_i2', ['bcd_i2_self'], 0)
		p.hierarchy('chd_multi', 'bca_multi', ['bcd_multi', 'bcd_base', 'bcd_i2'], 1)
		p.locator('col_base', 0, 'td_base', 'chd_base')
		p.locator('col_derived', 0, 'td_derived', 'chd_derived')
		p.locator('col_multi', 0, 'td_multi', 'chd_multi')
		p.locator('col_multi_i2', 8, 'td_multi', 'chd_multi')
	}
	p.table('base_vft', 'col_base', ['base_sdd', 'base_f', 'base_g'], rtti)
	p.table('derived_vft', 'col_derived', ['derived_sdd', 'derived_f', 'base_g'], rtti)
	p.table('multi_vft', 'col_multi', ['multi_sdd', 'base_f', 'base_g'], rtti)
	p.table('multi_i2_vft', 'col_multi_i2', ['multi_i2f_thunk'], rtti)
	if callbacks {
		p.data_label('callbacks')
		p.pointer('i2_f')
		p.pointer('base_f')
	}
	for fix in p.relative {
		ct_put32(mut p.text, fix.offset, u32(p.labels[fix.target] - (u64(0x140001000) + u64(fix.offset) + 4)))
	}
	for fix in p.rvas {
		ct_put32(mut p.data, fix.offset, u32(p.labels[fix.target] - u64(0x140000000)))
	}
	mut pointers := []image.PointerSlot{}
	for fix in p.pointers {
		target := p.labels[fix.target]
		ct_put64(mut p.data, fix.offset, target)
		pointers << image.PointerSlot{ slot: u64(0x140002000) + u64(fix.offset), target: target }
	}
	text_size := p.text.len
	data_size := p.data.len
	mut bytes := p.text.clone()
	bytes << p.data
	return image.Image{
		data:       bytes
		arch:       .x86_64
		format:     .pe
		abi:        .win64
		image_base: 0x140000000
		entry:      p.labels['main']
		mappings:   [
			image.Mapping{ va: 0x140001000, size: u64(text_size), file_size: u64(text_size), readable: true, executable: true },
			image.Mapping{ va: 0x140002000, size: u64(data_size), file_offset: u64(text_size), file_size: u64(data_size), readable: true },
		]
		pointers:   pointers
		exports:    [image.Export{ address: p.labels['delete'], name: '??3@YAXPEAX_K@Z' }]
	}
}

fn test_class_msvc_recursive_rtti_code_tables_destructors_and_size() {
	img := class_msvc_image(true, true)
	program := discover.discover(&img, &discover.Options{}) or { panic(err) }
	index := analyze_program(&img, &program, &ClassOptions{})
	base_name := 'Base'
	derived_name := 'Derived'
	multi_name := 'Multi'
	i2_name := 'I2'
	base := class_named(&index, &base_name)
	derived := class_named(&index, &derived_name)
	multi := class_named(&index, &multi_name)
	i2 := class_named(&index, &i2_name)
	assert index.class_stats.with_rtti == 4
	assert index.classes[derived].bases.len == 1 && index.classes[derived].bases[0].class == base
	assert index.classes[multi].bases.len == 2 && index.classes[multi].bases[1].class == i2 && index.classes[multi].bases[1].offset == 8
	assert index.classes[i2].vtables.len == 0
	assert class_kinds(&index, derived) == [MethodKind.deleting_destructor, .override_, .inherited]
	secondary := index.class_table(multi, 8)?
	table := index.class_tables[secondary]
	assert table.len == 1
	assert index.slots[table.first_slot].kind == .thunk && index.slots[table.first_slot].adjust == -8
	assert index.structors.any(it.class == derived && it.kind == .constructor && it.evidence & structor_returns_this != 0)
	assert index.classes[base].size == 16 && index.classes[derived].size == 24
	inferred := analyze_program(&img, &program, &ClassOptions{ use_rtti: false })
	evaluation := compare_classes(&index, &inferred)
	assert evaluation.correct == 2 && evaluation.wrong == 0, '${evaluation}'
	bare := class_msvc_image(false, true)
	bare_program := discover.discover(&bare, &discover.Options{}) or { panic(err) }
	bare_index := analyze_program(&bare, &bare_program, &ClassOptions{})
	assert bare_index.classes.len == 3, '${bare_index.classes}'
	assert bare_index.class_tables.len == 4
	assert bare_index.class_stats.edges_likely == 2
}
