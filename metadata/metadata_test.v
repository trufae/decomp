// vtest vflags: -ownership
module metadata

import image
import os

fn test_cpp_and_rust_names() {
	cases := {
		'_ZNK4Rect4areaEv':  'Rect::area() const'
		'_ZN3FooC1Ei':       'Foo::Foo(int)'
		'_ZN3FooD1Ev':       'Foo::~Foo()'
		'_Z3fooiPKc':        'foo(int, char const*)'
		'_ZTVN5Godot4NodeE': 'vtable for Godot::Node'
	}
	for raw, full in cases {
		name := demangle(&raw)
		assert name.full == full, '${raw}: ${name.full} != ${full}'
		assert name.scheme == 'itanium'
	}
	rust := '_ZN4test3foo17habcdef0123456789E'
	assert demangle(&rust).short == 'test::foo'
	assert demangle(&rust).scheme == 'rust_legacy'
	msvc := '?area@Rect@@QEBAHXZ'
	assert demangle(&msvc).short == 'Rect::area'
	ctor := '??0Widget@ui@@QEAA@XZ'
	assert demangle(&ctor).short == 'ui::Widget::Widget'
	type_name := 'N5Godot4NodeE'
	assert rtti_name(&type_name)? == 'Godot::Node'
}

fn test_identifier_and_demangler_limits() {
	name := 'std::__cxx11::basic_string'
	assert identifier(&name) == 'std__cxx11__basic_string'
	leading := '2d_move'
	assert identifier(&leading) == '_2d_move'
	reserved := 'int'
	assert identifier(&reserved) == 'int_'
	for raw in ['_Z', '_ZN9999999999999oops', '_Z3foo' + 'P'.repeat(300), '??', '_RN'] {
		result := demangle(&raw)
		assert result.scheme == 'plain'
		assert result.full == raw
	}
}

fn word32(mut data []u8, off int, value u32) {
	for i in 0 .. 4 { data[off + i] = u8(value >> (i * 8)) }
}

fn word64(mut data []u8, off int, value u64) {
	for i in 0 .. 8 { data[off + i] = u8(value >> (i * 8)) }
}

fn itanium_fixture() image.Image {
	mut data := []u8{len: 0x200}
	word64(mut data, 8, 0x2100)
	word64(mut data, 16, 0x1000)
	word64(mut data, 24, 0x1010)
	word64(mut data, 0x108, 0x2120)
	data[0x120] = `1`
	data[0x121] = `A`
	return image.Image{
		data:     data
		format:   .elf
		mappings: [
			image.Mapping{ va: 0x1000, size: 0x100, executable: true, readable: true },
			image.Mapping{ va: 0x2000, size: 0x200, file_size: 0x200, readable: true },
		]
		imports:  [image.Import{ slot: 0x2100, name: '_ZTVN10__cxxabiv117__class_type_infoE' }]
	}
}

fn test_itanium_rtti_and_slot_names() {
	img := itanium_fixture()
	index := analyze(&img)
	assert index.vtables.len == 1
	assert index.vtables[0].address == 0x2010
	assert index.vtables[0].type_info == 0x2100
	assert index.vtables[0].methods == [u64(0x1000), 0x1010]
	assert index.vtables[0].status == 'rtti'
	assert index.classes.len == 1
	assert index.classes[0].name == 'A'
	assert index.classes[0].hierarchy == 'rtti'
	assert index.classes[0].size == 0
	assert index.names.len == 2
	assert index.names[0].name == 'A__vf0'
	assert index.names[0].status == 'likely'
}

fn msvc_fixture() image.Image {
	base := u64(0x140000000)
	mut data := []u8{len: 0x200}
	word64(mut data, 0, base + 0x2080)
	word64(mut data, 8, base + 0x1000)
	word32(mut data, 0x80, 1)
	word32(mut data, 0x8c, 0x2100)
	word32(mut data, 0x90, 0x2140)
	word32(mut data, 0x94, 0x2080)
	for i, byte in '.?AVWidget@@'.bytes() { data[0x110 + i] = byte }
	word32(mut data, 0x148, 1)
	word32(mut data, 0x14c, 0x2160)
	word32(mut data, 0x160, 0x2180)
	word32(mut data, 0x180, 0x2100)
	word32(mut data, 0x18c, 0xffffffff)
	return image.Image{
		data:       data
		format:     .pe
		abi:        .win64
		image_base: base
		mappings:   [
			image.Mapping{ va: base + 0x1000, size: 0x100, executable: true, readable: true },
			image.Mapping{ va: base + 0x2000, size: 0x200, file_size: 0x200, readable: true },
		]
	}
}

fn test_msvc_locator_and_hierarchy_validation() {
	img := msvc_fixture()
	index := analyze(&img)
	assert index.classes.len == 1
	assert index.classes[0].name == 'Widget'
	assert index.classes[0].status == 'rtti'
	assert index.classes[0].hierarchy == 'rtti'
	assert index.vtables[0].address == 0x140002008
	assert index.vtables[0].source == 'msvc_rtti'
	mut invalid := msvc_fixture()
	word32(mut invalid.data, 0x148, 0xffffffff)
	malformed := analyze(&invalid)
	assert malformed.classes.len == 1
	assert malformed.classes[0].hierarchy == 'unknown'
	assert malformed.classes[0].bases.len == 0
}

fn test_pointer_runs_are_not_claimed_as_classes() {
	mut data := []u8{len: 32}
	word64(mut data, 0, 0x1000)
	word64(mut data, 8, 0x1010)
	img := image.Image{
		data:     data
		mappings: [
			image.Mapping{ va: 0x1000, size: 0x100, readable: true, executable: true },
			image.Mapping{ va: 0x2000, size: 32, file_size: 32, readable: true },
		]
	}
	index := analyze(&img)
	assert index.vtables.len == 1
	assert index.vtables[0].status == 'likely'
	assert index.classes.len == 0
	assert index.names.len == 0
}

fn test_real_cpp_elf_rtti_and_symbols() {
	$if linux {
		cxx := os.find_abs_path_of_executable('c++') or { return }
		dir := os.join_path(os.vtmp_dir(), 'decomp_classes_${os.getpid()}')
		os.mkdir_all(dir) or { panic(err) }
		defer { os.rmdir_all(dir) or {} }
		source := os.join_path(dir, 'classes.cpp')
		binary := os.join_path(dir, 'classes')
		os.write_file(source, $embed_file('testdata/classes.cpp').to_string()) or { panic(err) }
		build := os.exec([cxx.clone(), '-O0', '-o', binary.clone(), source.clone()])
		assert build.exit_code == 0, build.output
		img := image.open(binary.clone()) or { panic(err) }
		index := analyze(&img)
		mut found := false
		for class in index.classes {
			if class.name == 'Derived' {
				assert class.hierarchy == 'rtti'
				assert class.bases.len == 1
				assert class.bases[0].name == 'Base'
				assert class.bases[0].offset_known
				assert class.bases[0].offset == 0
				found = true
			}
		}
		assert found, 'the compiled Derived class was not recovered'
		assert index.names.any(it.name == 'Derived__value')
	}
}
