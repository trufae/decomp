// Copyright (c) 2026 fast-decomp contributors and V decomp contributors. MIT license.
// Append-only presentation facts. No assertion is used to change machine semantics.
module project

import crypto.sha256
import json2
import os
import strconv
import toml

pub struct Annotation implements IClone {
pub:
	func    string
	line    string
	global  string
	name    string
	sig     string
	comment string
	typ     string @[json: 'type']
	delete  bool
	by      string
	note    string
mut:
	present u8
}

pub struct Project {
pub:
	path     string
	binary   string
	sha256   string
	size     u64
	types    string
	verified bool
pub mut:
	records     []Annotation
	diagnostics []string
mut:
	record_lines []int
	next_line    int = 1
}

pub struct Provenance implements IClone {
pub:
	line int
	by   string
	note string
}

pub struct Facts implements IClone {
pub mut:
	name           string
	sig            string
	comment        string
	typ            string
	name_source    Provenance
	sig_source     Provenance
	comment_source Provenance
	type_source    Provenance
}

pub fn parse_address(text &string) !u64 {
	if text.len == 0 || text.starts_with('-') { return error('invalid address ${*text}') }
	return strconv.parse_uint(*text, 0, 64)
}

fn metadata(binary &string, bytes &[]u8) string {
	hash := sha256.sum(*bytes).hex()
	base := os.file_name(*binary)
	return 'format = 1\nbinary = ${json2.encode(base)}\nsize = ${bytes.len}\nsha256 = "${hash}"\ncreated_by = "decomp 0.1.0 (V)"\n'
}

pub fn init(binary &string, path &string, bytes &[]u8) ! {
	if os.exists(*path) { return error('project already exists: ${*path}') }
	os.mkdir_all(*path)!
	os.write_file(os.join_path(*path, 'project.toml'), metadata(binary, bytes))!
	os.write_file(os.join_path(*path, 'annotations.jsonl'), '')!
	os.write_file(os.join_path(*path, 'types.h'), '// User-declared types are presentation assertions.\n')!
	os.write_file(os.join_path(*path, 'AGENTS.md'), '# Binary analysis project\n\nUse `decomp functions BINARY`, `decomp decompile BINARY --address 0xADDRESS`, and `decomp xrefs BINARY --address 0xADDRESS`.\n\nRecord names and comments with `decomp annotate BINARY func 0xADDRESS --name NAME --comment TEXT`. Records are appended to annotations.jsonl; the last property wins. Assertions only change presentation, never the instruction semantics. A `delete` record retracts named properties, or all properties when none are named.\n\nThe project is bound to the SHA-256 of the binary. Do not apply it to another image without explicitly choosing --force.\n')!
}

pub fn load(path &string, bytes &[]u8, force bool) !Project {
	text := read_bounded(os.join_path(*path, 'project.toml'), 1024 * 1024, false)!
	doc := toml.parse_text(text)!
	if doc.value('format').int() != 1 { return error('unsupported project format') }
	expected := doc.value('sha256').string()
	expected_size := doc.value('size').u64()
	verified := expected_size == u64(bytes.len) && expected == sha256.sum(*bytes).hex()
	if !verified && !force {
		return error('project belongs to another binary (use --force to apply unverified assertions)')
	}
	mut p := Project{ path: path.clone(), binary: doc.value('binary').string(), sha256: expected, size: expected_size, verified: verified, types: read_bounded(os.join_path(*path, 'types.h'), 4 * 1024 * 1024, true)! }
	p.read_annotations()!
	return p
}

pub fn parse_record(line &string) !Annotation {
	if line.len > 1024 * 1024 { return error('annotation record exceeds 1 MiB') }
	object := json2.decode[map[string]json2.Any](*line, strict: true)!
	if annotation_member_count(line) != object.len { return error('duplicate annotation keys') }
	allowed := ['func', 'line', 'global', 'name', 'sig', 'comment', 'type', 'delete', 'by', 'note']
	mut texts := map[string]string{}
	mut deleted := false
	mut present := u8(0)
	for key, value in object {
		if key !in allowed { return error('unsupported annotation key ${key}') }
		if key == 'delete' {
			if value is bool { deleted = value } else { return error('delete must be a boolean') }
		} else {
			if value is string {
				texts[key.clone()] = value.clone()
			} else {
				return error('${key} must be a string')
			}
		}
		present |= property_bit(&key)
	}
	r := Annotation{ func: texts['func'].clone(), line: texts['line'].clone(), global: texts['global'].clone(), name: texts['name'].clone(), sig: texts['sig'].clone(), comment: texts['comment'].clone(), typ: texts['type'].clone(), delete: deleted, by: texts['by'].clone(), note: texts['note'].clone(), present: present }
	mut count := 0
	for key in ['func', 'line', 'global'] {
		if key in texts { count++ }
	}
	if count != 1 { return error('record needs exactly one func, line, or global subject') }
	address := if 'func' in texts {
		r.func.clone()
	} else if 'line' in texts {
		r.line.clone()
	} else {
		r.global.clone()
	}
	_ := annotation_address(&address)!
	if r.line.len > 0 && present & 11 != 0 { return error('line records only accept comments') }
	if present & 2 != 0 && r.func.len == 0 { return error('signatures require a function') }
	if present & 8 != 0 && r.global.len == 0 { return error('type annotations require a global') }
	if present == 0 && !r.delete { return error('record has no properties') }
	if !r.delete {
		for key in ['name', 'sig', 'comment', 'type'] {
			if key in texts && texts[key].trim_space().len == 0 {
				return error('${key} is empty; use delete to retract it')
			}
		}
	}
	for length in [r.name.len, r.sig.len, r.comment.len, r.typ.len, r.by.len, r.note.len] {
		if length > 65536 { return error('property exceeds 64 KiB') }
	}
	if !r.delete && r.name.len > 0 && !valid_annotation_name(&r.name, r.func.len > 0) {
		return error('invalid C or qualified C++ name')
	}
	return r
}

pub fn (p &Project) facts(kind &string, address u64) Facts {
	mut facts := Facts{}
	for i, r in p.records {
		subject := match *kind {
			'func' { r.func.clone() }
			'line' { r.line.clone() }
			'global' { r.global.clone() }
			else { '' }
		}
		if subject.len == 0 || (parse_address(&subject) or { continue }) != address { continue }
		apply_annotation(mut facts, &r, p.record_line(i))
	}
	return facts
}

pub fn append(path &string, record &Annotation) ! {
	line := encode_record(record)
	_ := parse_record(&line)!
	append_line(os.join_path(*path, 'annotations.jsonl'), &line)!
}

pub fn append_types(path &string, declaration &string) ! {
	append_types_for_abi(path, declaration, false)!
}

pub fn (p &Project) compact(force bool) ! {
	if p.diagnostics.len > 0 && !force {
		return error('project has invalid records; correct them or use --force')
	}
	state := p.effective()
	mut keys := state.keys()
	keys.sort()
	mut lines := []string{}
	for key in keys {
		kind := key.all_before(':')
		address := key.all_after(':')
		a := parse_address(&address)!
		facts := state[key].clone()
		if facts.name.len == 0 && facts.sig.len == 0 && facts.comment.len == 0 && facts.typ.len == 0 {
			continue
		}
		for group in compact_groups(&facts) {
			r := Annotation{
				func:    if kind == 'func' { '0x${a:x}' } else { '' }
				line:    if kind == 'line' {
					'0x${a:x}'
				} else {
					''
				}
				global:  if kind == 'global' { '0x${a:x}' } else { '' }
				name:    group.name.clone()
				sig:     group.sig.clone()
				comment: group.comment.clone()
				typ:     group.typ.clone()
				by:      group.by.clone()
				note:    group.note.clone()
			}
			lines << encode_record(&r)
		}
	}
	file := os.join_path(p.path, 'annotations.jsonl')
	tmp := '${file}.${os.getpid()}.tmp'
	os.write_file(tmp, if lines.len > 0 { lines.join('\n') + '\n' } else { '' })!
	os.rename(tmp, file)!
}
