// vtest vflags: -ownership
module project

import os

fn test_upstream_quick_hash_known_vectors_and_chunk_boundaries() {
	expected := {
		0:   '314eeb374247b784'
		1:   'bb18839d53d841f9'
		7:   '5898cec5b68bbfbd'
		8:   'ec3e33a424c570b3'
		31:  '6eab6beb3f85975c'
		32:  'f61e723b9b9c7fed'
		33:  '05c2b536b9ead3d4'
		63:  'fac8e5cab46a6d9b'
		64:  '7b9fa5f5725f78e2'
		65:  '58cd265ec79371c3'
		255: '616d0caa17511871'
		256: '708480748eb9c231'
		257: 'cc48afa705deb22f'
	}
	for length, hash in expected {
		bytes := []u8{len: length, init: u8(index)}
		assert quick_hash(&bytes) == hash, '${length}: ${quick_hash(&bytes)} != ${hash}'
	}
	abc := 'abc'.bytes()
	assert quick_hash(&abc) == 'b631f349f29afae9'
}

fn test_project_quick_hash_storage_identity_and_legacy_sha_files() {
	root := os.join_path(os.vtmp_dir(), 'decomp_quick_${os.getpid()}')
	defer { os.rmdir_all(root) or {} }
	binary := 'fixture'
	bytes := []u8{len: 65, init: u8(index)}
	init(&binary, &root, &bytes)!
	file := os.join_path(root, 'project.toml')
	original := os.read_file(file)!
	assert original.contains('quick_hash = "58cd265ec79371c3"')
	first := load(&root, &bytes, false)!
	assert first.quick_hash == '58cd265ec79371c3' && first.verified
	os.write_file(file, original.replace('58cd265ec79371c3', '58CD265EC79371C3'))!
	upper := load(&root, &bytes, false)!
	assert upper.quick_hash == first.quick_hash && upper.verified
	os.write_file(file, original.replace('quick_hash = "58cd265ec79371c3"\n', ''))!
	legacy := load(&root, &bytes, false)!
	assert legacy.quick_hash == '' && legacy.verified
	os.write_file(file, original.replace('58cd265ec79371c3', '0000000000000000'))!
	if _ := load(&root, &bytes, false) {
		assert false
	}
	forced := load(&root, &bytes, true)!
	assert !forced.verified
	for bad in ['bad', 'xxxxxxxxxxxxxxxx', '58cd265ec79371c31'] {
		os.write_file(file, original.replace('58cd265ec79371c3', bad))!
		if _ := load(&root, &bytes, true) {
			assert false, bad
		}
	}
	mut other := bytes.clone()
	other[64] = 0
	other_quick := quick_hash(&other)
	os.write_file(file, original.replace('58cd265ec79371c3', other_quick))!
	if _ := load(&root, &other, false) {
		assert false, 'quick hash must not replace SHA-256 identity'
	}
}
