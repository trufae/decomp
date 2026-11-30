module libid

fn test_fixed_hash_vectors_and_streaming() {
	empty := new_hasher(0)
	assert empty.finish() == u64(0x83cd62b96d17d778)
	mut h := new_hasher(1)
	bytes := [u8(0x48), 0x8b, 0xc4, 0xc3]
	h.bytes(&bytes)
	assert h.finish() == u64(0xecf94ef17a8628a6)
	name := 'memcpy'
	assert name_hash(&name) == u64(0x32eb3c6870eaa175)
	all := []u8{len: 97, init: u8(index * 19)}
	mut direct := new_hasher(17)
	direct.bytes(&all)
	for split in 0 .. all.len + 1 {
		mut chunked := new_hasher(17)
		chunked.bytes(&all[..split])
		chunked.bytes(&all[split..])
		assert chunked.finish() == direct.finish()
	}
}

fn sample_entry(mut b Builder, code u64, data u64, len u32, name string, library string) Entry {
	return Entry{
		code:    code
		data:    data
		len:     len
		name:    if name.len == 0 {
			no_name
		} else {
			b.intern_name(&name)
		}
		library: b.intern_library(&library) or { panic(err) }
		flags:   if name.len == 0 {
			own
		} else {
			u16(0)
		}
	}
}

fn sample_builder() Builder {
	mut b := Builder{}
	fill_sample(mut b)
	return b
}

fn fill_sample(mut b Builder) {
	b.meta = Meta{ family: 'msvc', libraries: [LibraryBuild{ name: 'libcmt', builds: ['19.38.33030'] }], origin: ['a test'] }
	b.meta.derive()
	a := sample_entry(mut b, 0x8000000000000001, 7, 40, 'memcpy', 'libcmt')
	b.entries << a
	c := sample_entry(mut b, 0x1000000000000002, 8, 20, 'strlen', 'libcmt')
	b.entries << c
	d := sample_entry(mut b, 0x1000000000000002, 8, 20, 'wcslen', 'libcmt')
	b.entries << d
	b.entries << c
	e := sample_entry(mut b, 0x1000000000000002, 9, 20, '', '')
	b.entries << e
	f := sample_entry(mut b, 0x2000000000000003, 9, 12, '', '')
	b.entries << f
}

fn test_file_roundtrip_normalization_and_lookup() {
	mut b := sample_builder()
	stats := b.normalize()
	assert stats == MergeStats{ read: 6, duplicates: 1, conflicts: 1, own_dropped: 1 }
	bytes := b.write() or { panic(err) }
	f := parse(&bytes) or { panic(err) }
	assert f.entries.len == 4
	assert f.meta.family == 'msvc'
	assert f.meta.toolsets == ['14.38']
	assert f.meta.component == 'vc'
	range := f.lookup(0x1000000000000002)
	mut names := []string{}
	for i in range.start .. range.end { names << f.name(f.entries[i].name) }
	assert names == ['strlen', 'wcslen', '']
	assert f.lengths() == [u32(20), 40]
	assert f.lookup(0).start == f.lookup(0).end
	mut again := Builder{}
	again.add_file(&f) or { panic(err) }
	assert (again.write() or { panic(err) }) == bytes
}

fn test_file_every_truncation_and_malformed_reference() {
	mut b := sample_builder()
	bytes := b.write() or { panic(err) }
	for cut in 0 .. bytes.len {
		if result := parse(&bytes[..cut]) {
			assert false, 'accepted truncation ${cut}, ${result.entries.len}'
		}
	}
	mut bad := bytes.clone()
	bad[8] = 9
	if _ := parse(&bad) {
		assert false
	}
	for i in 0 .. bytes.len {
		mut changed := bytes.clone()
		changed[i] ^= 0xff
		if parsed := parse(&changed) {
			for entry in parsed.entries {
				_ = parsed.name(entry.name)
				_ = parsed.library(entry.library)
				_ = parsed.lookup(entry.code)
			}
		}
	}
}

fn test_toolset_selection_and_rich_headers() {
	files := [
		Meta{ family: 'msvc', component: 'vc', toolsets: ['14.38'], builds: ['19.38.33030'] },
		Meta{ family: 'msvc', component: 'vc', toolsets: ['14.44'], builds: ['19.44.35207'] },
		Meta{ family: 'msvc', component: 'ucrt', builds: ['19.38.33145'] },
		Meta{ family: 'gnu' },
	]
	a := select_metadata(&files, &Toolset{ family: 'msvc', builds: [u32(33030), 33145], has_linker: true, linker_major: 14, linker_minor: 38 })
	assert a.files == [SelectedFile{ file: 2, rule: .builds, group: 0 },
		SelectedFile{ file: 0, rule: .builds, group: 1 }]
	b := select_metadata(&files, &Toolset{ family: 'msvc', has_linker: true, linker_major: 14, linker_minor: 44 })
	assert b.files == [SelectedFile{ file: 2, rule: .best, group: 0 },
		SelectedFile{ file: 1, rule: .version, group: 1 }]
	key := u32(0x11223344)
	mut stub := []u8{len: 0x80}
	for word in [u32(0x536e6144), 0, 0, 0, (0x0104 << 16) | 33030, 5, (0x0105 << 16) | 33135, 9] {
		put_integer(mut stub, u64(word ^ key), 4)
	}
	stub << 'Rich'.bytes()
	put_integer(mut stub, u64(key), 4)
	assert rich_builds(&stub, u64(stub.len)) == [u32(33030), 33135]
	immutable_stub := stub
	for cut in 0 .. immutable_stub.len {
		_ = rich_builds(&immutable_stub[..cut], u64(immutable_stub.len))
	}
}
