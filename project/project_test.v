// vtest vflags: -ownership
module project

import os

fn test_append_retract_compact_and_binary_identity() {
	root := os.join_path(os.vtmp_dir(), 'decomp_project_${os.getpid()}')
	defer { os.rmdir_all(root) or {} }
	binary := 'fixture'
	bytes := [u8(1), 2, 3, 4]
	init(&binary, &root, &bytes)!
	append(&root, &Annotation{ func: '0x1000', name: 'first', comment: 'keep me' })!
	append(&root, &Annotation{ func: '0x1000', name: 'second' })!
	append(&root, &Annotation{ func: '0x1000', name: 'ignored', delete: true })!
	p := load(&root, &bytes, false)!
	kind := 'func'
	facts := p.facts(&kind, 0x1000)
	assert facts.name == ''
	assert facts.comment == 'keep me'
	p.compact(false)!
	text := os.read_file(os.join_path(root, 'annotations.jsonl'))!
	q := load(&root, &bytes, false)!
	q.compact(false)!
	assert os.read_file(os.join_path(root, 'annotations.jsonl'))! == text
	wrong := [u8(1), 2, 3, 5]
	if _ := load(&root, &wrong, false) {
		assert false
	}
	forced := load(&root, &wrong, true)!
	assert !forced.verified
}

fn test_rejects_ambiguous_or_invalid_annotations() {
	for line in ['{}', '{"func":"0x10","line":"0x20","name":"bad"}', '{"func":"10","name":"bad"}',
		'{"line":"0x10","sig":"void f()"}', '{"func":"0x10","name":"two words"}',
		'{"func":"0x10","name":""}', '{"func":"0x10","type":"int"}', '{"global":"0x10","sig":"int f()"}',
		'{"func":"0x10","name":123}', '{"func":"0x10","delete":"true"}', '{"func":"0x1_0","name":"f"}',
		'{"func":"0x10","func":"0x20","name":"f"}',
		'{"func":"0x10","name":"first","na\\u006de":"second"}'] {
		if _ := parse_record(&line) {
			assert false, line
		}
	}
	valid := '{"func":"0x10","comment":"say \\"a:b\\" { [] }"}'
	parsed := parse_record(&valid)!
	assert parsed.comment == 'say "a:b" { [] }'
}

fn test_compaction_preserves_per_property_provenance_and_canonical_subjects() {
	root := os.join_path(os.vtmp_dir(), 'decomp_provenance_${os.getpid()}')
	defer { os.rmdir_all(root) or {} }
	binary := 'fixture'
	bytes := [u8(1), 2]
	init(&binary, &root, &bytes)!
	append(&root, &Annotation{ func: '0x0010', name: 'first', comment: 'analysis comment', by: 'alice', note: 'source A' })!
	append(&root, &Annotation{ func: '0x10', name: 'renamed', by: 'bob', note: 'source B' })!
	append(&root, &Annotation{ func: '0x10', sig: 'int renamed(int value)', by: 'alice', note: 'source A' })!
	p := load(&root, &bytes, false)!
	p.validate(false)!
	kind := 'func'
	before := p.facts(&kind, 0x10)
	assert before.name_source.by == 'bob'
	assert before.comment_source.by == 'alice'
	assert before.sig_source.note == 'source A'
	p.compact(false)!
	text := os.read_file(os.join_path(root, 'annotations.jsonl'))!
	assert text.split_into_lines().len == 2
	assert !text.contains('0x0010')
	q := load(&root, &bytes, false)!
	q.validate(false)!
	after := q.facts(&kind, 0x10)
	assert after.name == before.name
	assert after.sig == before.sig
	assert after.comment == before.comment
	assert after.name_source.by == 'bob'
	assert after.name_source.note == 'source B'
	assert after.comment_source.by == 'alice'
	assert after.comment_source.note == 'source A'
	q.compact(false)!
	assert os.read_file(os.join_path(root, 'annotations.jsonl'))! == text
}

fn test_checked_append_validates_full_types_and_abi_before_writing() {
	root := os.join_path(os.vtmp_dir(), 'decomp_checked_${os.getpid()}')
	defer { os.rmdir_all(root) or {} }
	binary := 'fixture'
	bytes := [u8(3), 4]
	init(&binary, &root, &bytes)!
	alias := 'typedef long AbiLong;'
	append_types_for_abi(&root, &alias, true)!
	declaration := 'struct Windows @size(4) { AbiLong value; };'
	before := os.read_file(os.join_path(root, 'types.h'))!
	if _ := append_types_for_abi(&root, &declaration, false) {
		assert false
	}
	assert os.read_file(os.join_path(root, 'types.h'))! == before
	append_types_for_abi(&root, &declaration, true)!
	append_checked(&root, &Annotation{ func: '0x10', sig: 'int f(struct Windows *value)' }, true)!
	append_checked(&root, &Annotation{ global: '0x20', typ: 'struct Windows[2]', name: 'items' }, true)!
	annotations := os.read_file(os.join_path(root, 'annotations.jsonl'))!
	if _ := append_checked(&root, &Annotation{ func: '0x10', sig: 'int f(Unknown value)' }, true) {
		assert false
	}
	if _ := append_checked(&root, &Annotation{ global: '0x20', typ: 'void' }, true) {
		assert false
	}
	assert os.read_file(os.join_path(root, 'annotations.jsonl'))! == annotations
	p := load(&root, &bytes, false)!
	p.validate(true)!
	if _ := p.validate(false) {
		assert false
	}
}

fn test_effective_validation_allows_repairs_and_empty_property_retractions() {
	root := os.join_path(os.vtmp_dir(), 'decomp_repair_${os.getpid()}')
	defer { os.rmdir_all(root) or {} }
	binary := 'fixture'
	bytes := [u8(5)]
	init(&binary, &root, &bytes)!
	file := os.join_path(root, 'annotations.jsonl')
	os.write_file(file, '// analyst note\n\n{"func":"0x10","sig":"invalid","comment":"keep"}')!
	p := load(&root, &bytes, false)!
	if _ := p.validate(false) {
		assert false
	}
	append_checked(&root, &Annotation{ func: '0x10', sig: 'int repaired(void)' }, false)!
	q := load(&root, &bytes, false)!
	q.validate(false)!
	assert q.records.len == 2
	kind := 'func'
	facts := q.facts(&kind, 0x10)
	assert facts.comment_source.line == 3
	assert facts.sig_source.line == 4
	text := '{"func":"0x10","sig":"","delete":true}'
	retract := parse_record(&text)!
	append_checked(&root, &retract, false)!
	r := load(&root, &bytes, false)!
	r.validate(false)!
	remaining := r.facts(&kind, 0x10)
	assert remaining.sig == ''
	assert remaining.comment == 'keep'
}

fn test_validation_reports_structural_errors_and_incomplete_globals() {
	root := os.join_path(os.vtmp_dir(), 'decomp_invalid_${os.getpid()}')
	defer { os.rmdir_all(root) or {} }
	binary := 'fixture'
	bytes := [u8(6)]
	init(&binary, &root, &bytes)!
	declaration := 'struct Opaque;'
	append_types(&root, &declaration)!
	append_checked(&root, &Annotation{ global: '0x20', typ: 'struct Opaque *' }, false)!
	if _ := append_checked(&root, &Annotation{ global: '0x28', typ: 'struct Opaque' }, false) {
		assert false
	}
	os.write_file(os.join_path(root, 'annotations.jsonl'), '\nnot json\n')!
	p := load(&root, &bytes, false)!
	assert p.diagnostics.len == 1
	assert p.diagnostics[0].contains(':2:')
	if _ := p.validate(false) {
		assert false
	}
	if _ := p.compact(false) {
		assert false
	}
}
