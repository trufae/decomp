// Copyright (c) 2026 Dimitri Fourny and V decomp contributors. MIT license.
// fd-project/record.rs: exact numbers, checked subjects and property constraints.
module project

import strconv

const reserved_assertions = ['noreturn', 'returns', 'function_start', 'start', 'code', 'not_code',
	'data', 'jump_table', 'switch', 'bound']

fn integer_json(node &ProjectJsonNode) !string {
	if node.kind != .number { return error('expected an integer') }
	for i, byte in node.text.bytes() {
		if !byte.is_digit() && !(i == 0 && byte == `-`) { return error('expected an integer') }
	}
	return node.text.clone()
}

fn unsigned_json(node &ProjectJsonNode) !u64 {
	text := integer_json(node)!
	if text.starts_with('-') { return error('expected a nonnegative integer') }
	return strconv.parse_uint(text, 10, 64)
}

fn annotation_text(node &ProjectJsonNode) !string {
	if node.kind != .text { return error('${node.key} must be a string') }
	if node.text.len > 65536 { return error('${node.key} exceeds 64 KiB') }
	if node.text.contains('\x00') { return error('${node.key} contains NUL') }
	return node.text.clone()
}

fn nested_subject(doc &ProjectJson, id int) !Subject {
	node := &doc.nodes[id]
	if node.kind != .object { return error('${node.key} must be an object') }
	local := node.key == 'local'
	mut child := node.first
	for child >= 0 {
		name := doc.nodes[child].key.clone()
		if (local && name !in ['func', 'param', 'frame']) || (!local && name !in [
			'struct',
			'offset',
		]) {
			return error('unsupported ${node.key} key ${name}')
		}
		child = doc.nodes[child].next
	}
	if local {
		function_id := doc.member(id, 'func') or { return error('local needs a function address') }
		function := annotation_text(&doc.nodes[function_id])!
		address := annotation_address(&function)!
		param_id := doc.member(id, 'param') or { -1 }
		frame_id := doc.member(id, 'frame') or { -1 }
		if (param_id >= 0) == (frame_id >= 0) {
			return error('local needs exactly one param or frame')
		}
		if param_id >= 0 {
			param := unsigned_json(&doc.nodes[param_id])!
			if param < 1 || param > 64 { return error('parameter position must be 1..64') }
			return Subject{ kind: .param, address: address, index: u32(param) }
		}
		frame := &doc.nodes[frame_id]
		text := if frame.kind == .text { annotation_text(frame)! } else { integer_json(frame)! }
		return Subject{ kind: .frame, address: address, offset: parse_frame_offset(&text)! }
	}
	record_id := doc.member(id, 'struct') or { return error('field needs a structure name') }
	offset_id := doc.member(id, 'offset') or { return error('field needs an offset') }
	record := annotation_text(&doc.nodes[record_id])!
	offset_node := &doc.nodes[offset_id]
	offset := if offset_node.kind == .text {
		annotation_address(&offset_node.text)!
	} else {
		unsigned_json(offset_node)!
	}
	if offset > 0xffffffff { return error('field offset must be below 4 GiB') }
	subject := Subject{ kind: .field, record: record, offset: i64(offset) }
	validate_subject(&subject)!
	return subject
}

// The service uses the same exact parser before decoding request envelopes.
pub fn validate_json_keys(text &string) ! {
	doc := project_json(text)!
	if doc.nodes[0].kind != .object { return error('request must be a JSON object') }
}

pub fn parse_record(line &string) !Annotation {
	if line.len > 1024 * 1024 { return error('annotation record exceeds 1 MiB') }
	doc := project_json(line)!
	if doc.nodes[0].kind != .object { return error('record must be a JSON object') }
	allowed := ['func', 'line', 'global', 'local', 'field', 'name', 'sig', 'comment', 'type', 'delete',
		'by', 'note', 'fp', 'size']
	mut texts := map[string]string{}
	mut target := Subject{}
	mut subjects := 0
	mut deleted := false
	mut present := u8(0)
	mut meta_bits := u8(0)
	mut size := ?u64(none)
	mut child := doc.nodes[0].first
	for child >= 0 {
		node := &doc.nodes[child]
		key := node.key.clone()
		if key in reserved_assertions {
			return error('${key} changes analysis and is not a supported presentation assertion')
		}
		if key !in allowed { return error('unsupported annotation key ${key}') }
		if key in ['func', 'line', 'global', 'local', 'field'] { subjects++ }
		if key == 'delete' {
			if node.kind != .boolean { return error('delete must be a boolean') }
			deleted = node.text == 'true'
		} else if key == 'size' {
			size = unsigned_json(node)!
			meta_bits |= 8
		} else if key in ['local', 'field'] {
			target = nested_subject(&doc, child)!
		} else {
			texts[key.clone()] = annotation_text(node)!
		}
		present |= property_bit(&key)
		meta_bits |= match key {
			'by' { u8(1) }
			'note' { u8(2) }
			'fp' { u8(4) }
			else { u8(0) }
		}
		child = node.next
	}
	if subjects != 1 {
		return error('record needs exactly one func, line, global, local, or field subject')
	}
	r := Annotation{
		func:     texts['func'].clone()
		line:     texts['line'].clone()
		global:   texts['global'].clone()
		target:   target
		name:     texts['name'].clone()
		sig:      texts['sig'].clone()
		comment:  texts['comment'].clone()
		typ:      texts['type'].clone()
		delete:   deleted
		by:       texts['by'].clone()
		note:     texts['note'].clone()
		fp:       texts['fp'].clone()
		size:     size
		present:  present
		metadata: meta_bits
	}
	subject := r.subject()!
	if present & ~subject.properties() != 0 {
		return error('${subject.kind} does not accept one of the selected properties')
	}
	if present == 0 && !r.delete { return error('record has no properties') }
	for key, value in texts {
		if property_bit(&key) != 0 && !r.delete && value.trim_space().len == 0 {
			return error('${key} is empty; use delete to retract it')
		}
	}
	if !r.delete && r.name.len > 0 {
		valid := if subject.kind in [.func, .global] {
			valid_annotation_name(&r.name, subject.kind == .func)
		} else {
			r.name.len <= 1024 && valid_identifier(&r.name)
		}
		if !valid { return error('invalid name for ${subject.kind}') }
	}
	if !r.delete && subject.kind == .field && ((present & 1 != 0) != (present & 8 != 0)) {
		return error('field records give both name and type')
	}
	if r.metadata & 4 != 0 {
		if r.fp.len != 16 { return error('fp must contain 16 hexadecimal digits') }
		for byte in r.fp.bytes() {
			if !byte.is_hex_digit() { return error('fp must contain 16 hexadecimal digits') }
		}
	}
	return r
}
