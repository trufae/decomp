// SPDX-License-Identifier: MIT
// fd-project/record.rs and lib.rs subject/persistence regressions.
module project

import os

fn test_source_subject_records_round_trip_canonical_json() {
	lines := [
		'{"func":"0x14d0","name":"list_sum","sig":"int list_sum(struct node *p)","by":"agent","note":"loop over ->next"}',
		'{"line":"0x14e2","comment":"walk the list"}',
		'{"global":"0x4038","name":"g_count","type":"int32_t"}',
		'{"local":{"func":"0x14d0","param":1},"name":"head"}',
		'{"local":{"func":"0x14d0","frame":"-0x18"},"name":"buf"}',
		'{"field":{"struct":"node","offset":"0x8"},"name":"next","type":"struct node *","comment":"singly linked"}',
		'{"func":"0x14d0","name":"list_sum","delete":true}',
		'{"func":"0x14d0","name":"Player::~Player","fp":"0123456789abcdef","size":29}',
		'{"local":{"func":"0x10","param":64},"type":"double","by":"","note":""}',
	]
	for line in lines {
		r := parse_record(&line)!
		assert encode_record(&r) == line
	}
}

fn test_local_and_field_identity_canonicalizes_addresses_and_offsets() {
	for line in ['{"local":{"func":"0X000010","frame":-24},"name":"buf"}',
		'{"local":{"func":"0x10","frame":"-0X18"},"name":"buf"}',
		'{"local":{"func":"0x10","frame":"-24"},"name":"buf"}'] {
		r := parse_record(&line)!
		subject := r.subject()!
		assert subject.kind == .frame
		assert subject.address == 16
		assert subject.offset == -24
		assert subject.function()? == 16
		assert encode_record(&r) == '{"local":{"func":"0x10","frame":"-0x18"},"name":"buf"}'
	}
	line := '{"field":{"struct":"game::Node","offset":16},"name":"value","type":"int"}'
	r := parse_record(&line)!
	s := r.subject()!
	assert s.key() == 'field:game::Node:0x10'
	assert s.function() == none
}

fn test_nested_schema_rejects_ambiguous_duplicate_and_wrong_property_records() {
	for line in [
		'{"local":{"func":"0x10","param":1,"frame":"-0x8"},"name":"n"}',
		'{"local":{"func":"0x10"},"name":"n"}',
		'{"local":{"func":"0x10","param":0},"name":"n"}',
		'{"local":{"func":"0x10","param":65},"name":"n"}',
		'{"local":{"func":"0x10","param":1.0},"name":"n"}',
		'{"local":{"func":"0x10","param":"1"},"name":"n"}',
		'{"local":{"func":"0x10","param":true},"name":"n"}',
		'{"local":{"func":"0x10","frame":"-0x100000000"},"name":"n"}',
		'{"local":{"func":"0x10","frame":4294967296},"name":"n"}',
		'{"local":{"func":"0x10","param":1},"comment":"bad"}',
		'{"local":{"func":"0x10","frame":"0x8"},"type":"int"}',
		'{"local":{"func":"0x10","param":1},"name":"scope::bad"}',
		'{"local":{"func":"0x10","param":1},"global":"0x20","name":"n"}',
		'{"local":{"func":"0x10","param":1,"param":2},"name":"n"}',
		'{"field":{"struct":"P","offset":"0x4","o\\u0066fset":"0x8"},"name":"n","type":"int"}',
		'{"field":{"struct":"P","offset":"0x4"},"name":"n"}',
		'{"field":{"struct":"P","offset":"0x4"},"type":"int"}',
		'{"field":{"struct":"P","offset":-1},"name":"n","type":"int"}',
		'{"field":{"struct":"P","offset":"0x100000000"},"name":"n","type":"int"}',
		'{"field":{"struct":"P","offset":"0x4","extra":0},"name":"n","type":"int"}',
		'{"field":{"struct":"P","offset":"0x4"},"sig":"int f(void)"}',
		'{"func":"0x10","name":"ok","fp":"bad"}',
		'{"func":"0x10","name":"ok","size":-1}',
		'{"func":"0x10","comment":"a\\u0000b"}',
		'{"func":"0x10","noreturn":true}',
	] {
		if _ := parse_record(&line) {
			assert false, line
		}
	}
}

fn test_local_provenance_survives_reload_compaction_and_selective_retraction() {
	root := os.join_path(os.vtmp_dir(), 'decomp_subjects_${os.getpid()}')
	defer { os.rmdir_all(root) or {} }
	binary := 'fixture'
	bytes := [u8(7)]
	init(&binary, &root, &bytes)!
	for line in [
		'{"local":{"func":"0x0010","param":1},"name":"first","type":"int","by":"A","fp":"0123456789abcdef","size":20}',
		'{"local":{"func":"0x10","param":1},"name":"head","by":"B","note":"rename"}',
		'{"local":{"func":"0x10","frame":"-24"},"name":"scratch"}',
		'{"field":{"struct":"Node","offset":"0x8"},"name":"next","type":"struct Node *","by":"A"}',
		'{"field":{"struct":"Node","offset":"0x8"},"comment":"link","by":"B"}',
	] {
		r := parse_record(&line)!
		append(&root, &r)!
	}
	p := load(&root, &bytes, false)!
	p.validate(false)!
	assert p.subjects().len == 3
	before := p.facts_for(&Subject{ kind: .param, address: 16, index: 1 })
	assert before.name_source.by == 'B'
	assert before.type_source.fp == '0123456789abcdef'
	assert before.type_source.size? == 20
	p.compact(false)!
	canonical := os.read_file(os.join_path(root, 'annotations.jsonl'))!
	q := load(&root, &bytes, false)!
	q.validate(false)!
	q.compact(false)!
	assert os.read_file(os.join_path(root, 'annotations.jsonl'))! == canonical
	after := q.facts_for(&Subject{ kind: .param, address: 16, index: 1 })
	assert after.name == before.name
	assert after.typ == before.typ
	assert after.type_source.fp == before.type_source.fp
	props := {
		'name': ''
	}
	empty := ''
	r := new_annotation(&Subject{ kind: .param, address: 16, index: 1 }, &props, true, &empty, &empty)!
	append_checked(&root, &r, false)!
	remaining := load(&root, &bytes, false)!
	facts := remaining.facts_for(&Subject{ kind: .param, address: 16, index: 1 })
	assert facts.name == ''
	assert facts.typ == 'int'
}

fn subject_project(types string, lines []string) Project {
	mut records := []Annotation{}
	for line in lines { records << parse_record(&line) or { panic(err) } }
	return Project{ types: types, records: records }
}

fn test_field_records_bind_real_layouts_without_mutating_header_library() {
	p := subject_project('struct Node @size(32) { int old @ 4; };', [
		'{"field":{"struct":"Node","offset":"0x4"},"name":"count","type":"uint32_t"}',
		'{"field":{"struct":"Node","offset":"0x10"},"name":"next","type":"struct Node *","comment":"link */ safe"}',
		'{"local":{"func":"0x10","param":1},"type":"struct Node *"}',
	])
	base := parse_types(&p.types, false)!
	bound := p.bind_fields(&base)!
	assert base.records[0].fields.len == 1
	assert base.records[0].fields[0].name == 'old'
	assert bound.records[0].fields.len == 2
	assert bound.records[0].fields[0].name == 'count'
	assert bound.records[0].fields[0].offset == 4
	assert bound.records[0].fields[1].offset == 16
	assert bound.records[0].size == 32
	assert bound.leaves(0).map(it.path) == ['count', 'next']
	text := bound.render_record(0)!
	assert text.contains('link * / safe')
	assert text.contains('struct Node *next;')
	assert text.contains('_Static_assert(sizeof(struct Node) == 32')
	again := p.bind_fields(&bound)!
	assert again.render_record(0)! == text
	p.validate_with_types(&bound)!
}

fn test_fields_only_structure_keeps_unknown_total_size_and_resolves_pointer() {
	p := subject_project('', [
		'{"field":{"struct":"Node","offset":"0x0"},"name":"value","type":"int"}',
		'{"field":{"struct":"Node","offset":"0x8"},"name":"next","type":"struct Node *"}',
		'{"func":"0x10","sig":"int sum(struct Node *head)"}',
	])
	bound := p.bound_types(false)!
	assert bound.records[0].from_fields
	assert !bound.records[0].size_known
	assert bound.records[0].fields.len == 2
	assert bound.render_record(0)!.contains('total size unknown')
	assert !bound.render_record(0)!.contains('_Static_assert')
}

fn test_field_conflicts_and_nonscalar_parameters_are_rejected() {
	for record in [
		'{"field":{"struct":"P","offset":"0x2"},"name":"bad","type":"int"}',
		'{"field":{"struct":"P","offset":"0x0"},"name":"bad","type":"uint64_t"}',
		'{"field":{"struct":"P","offset":"0x8"},"name":"old","type":"int"}',
		'{"field":{"struct":"P","offset":"0x10"},"name":"bad","type":"char"}',
		'{"field":{"struct":"P","offset":"0x8"},"name":"bad","type":"void"}',
		'{"field":{"struct":"P","offset":"0x8"},"name":"_pad8","type":"int"}',
		'{"field":{"struct":"U","offset":"0x0"},"name":"bad","type":"int"}',
		'{"local":{"func":"0x10","param":1},"type":"struct P"}',
		'{"local":{"func":"0x10","param":1},"type":"int[2]"}',
	] {
		p := subject_project('struct P @size(16) { int old; }; union U { int value; };', [record.clone()])
		if _ := p.bound_types(false) {
			assert false, record
		}
	}
}

fn test_field_half_retractions_compact_without_invalid_record_or_lost_fact() {
	for property in ['name', 'type'] {
		p := subject_project('', [
			'{"field":{"struct":"P","offset":"0x4"},"name":"value","type":"int","by":"A","fp":"0123456789abcdef","size":1}',
			'{"field":{"struct":"P","offset":"0x4"},"${property}":"","delete":true}',
		])
		text := p.compacted()!
		q := subject_project('', text.split_into_lines())
		assert q.compacted()! == text
		before := p.facts_for(&Subject{ kind: .field, record: 'P', offset: 4 })
		after := q.facts_for(&Subject{ kind: .field, record: 'P', offset: 4 })
		assert after.name == before.name
		assert after.typ == before.typ
		if property == 'name' {
			assert after.type_source.fp == before.type_source.fp
		} else {
			assert after.name_source.fp == before.name_source.fp
		}
	}
}

fn test_service_envelope_preserves_exact_integer_tokens_and_bound_stamp() {
	raw := '{"record":{"local":{"func":"0x10","param":1},"name":"x","size":18446744073709551615}}'
	line := json_property(&raw, 'record')!
	r := parse_record(&line)!
	assert r.size? == ~u64(0)
	assert encode_record(&r).contains('18446744073709551615')
	retract_text := '{"local":{"func":"0x10","param":1},"name":"","delete":true}'
	retract := parse_record(&retract_text)!
	bound := retract.with_fingerprint('0123456789abcdef', 0)
	assert encode_record(&bound) == '{"local":{"func":"0x10","param":1},"name":"","delete":true,"fp":"0123456789abcdef","size":0}'
}

fn test_field_extensions_preserve_explicit_offsets_and_source_extent() {
	p := subject_project('struct P { uint64_t first; };', [
		'{"field":{"struct":"P","offset":"0x8"},"name":"one","type":"char"}',
		'{"field":{"struct":"P","offset":"0x9"},"name":"two","type":"char"}',
	])
	bound := p.bound_types(false)!
	assert bound.records[0].size == 10
	assert bound.records[0].fields.map(it.offset) == [u64(0), 8, 9]
	again := p.bind_fields(&bound)!
	assert again.records[0].size == 10
}
