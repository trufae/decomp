// SPDX-License-Identifier: MIT
// fd-project/json.rs: bounded JSON with exact integer tokens and duplicate keys.
// Nodes live in one owned arena; child and sibling links are scalar indices.
module project

import json2
import encoding.utf8

enum ProjectJsonKind {
	null_
	boolean
	number
	text
	array
	object
}

struct ProjectJsonNode {
	kind  ProjectJsonKind
	key   string
	text  string
	start int
mut:
	end   int
	first int = -1
	next  int = -1
}

struct ProjectJson {
	nodes []ProjectJsonNode
}

struct ProjectJsonParser {
	text string
mut:
	pos   int
	nodes []ProjectJsonNode
}

fn (doc &ProjectJson) member(object int, key string) ?int {
	if object < 0 || object >= doc.nodes.len || doc.nodes[object].kind != .object { return none }
	mut child := doc.nodes[object].first
	for child >= 0 {
		if doc.nodes[child].key == key { return child }
		child = doc.nodes[child].next
	}
	return none
}

fn (mut p ProjectJsonParser) space() {
	for p.pos < p.text.len && p.text[p.pos] in [` `, `\t`, `\n`, `\r`] { p.pos++ }
}

fn (p &ProjectJsonParser) problem(message string) IError {
	return error('JSON column ${p.pos + 1}: ${message}')
}

fn (mut p ProjectJsonParser) string_() !string {
	if p.pos >= p.text.len || p.text[p.pos] != `"` { return p.problem('expected a string') }
	start := p.pos
	p.pos++
	for p.pos < p.text.len {
		byte := p.text[p.pos]
		p.pos++
		if byte == `"` {
			token := p.text[start..p.pos].clone()
			return json2.decode[string](token, strict: true)
		}
		if byte < 32 { return p.problem('unescaped control character') }
		if byte == `\\` {
			if p.pos >= p.text.len { return p.problem('unterminated escape') }
			p.pos++
		}
	}
	return p.problem('unterminated string')
}

fn (mut p ProjectJsonParser) number() !string {
	start := p.pos
	if p.text[p.pos] == `-` { p.pos++ }
	if p.pos >= p.text.len { return p.problem('number needs a digit') }
	if p.text[p.pos] == `0` {
		p.pos++
		if p.pos < p.text.len && p.text[p.pos].is_digit() {
			return p.problem('leading zero in number')
		}
	} else {
		if !p.text[p.pos].is_digit() { return p.problem('number needs a digit') }
		for p.pos < p.text.len && p.text[p.pos].is_digit() { p.pos++ }
	}
	if p.pos < p.text.len && p.text[p.pos] == `.` {
		p.pos++
		if p.pos >= p.text.len || !p.text[p.pos].is_digit() {
			return p.problem('fraction needs a digit')
		}
		for p.pos < p.text.len && p.text[p.pos].is_digit() { p.pos++ }
	}
	if p.pos < p.text.len && p.text[p.pos] in [`e`, `E`] {
		p.pos++
		if p.pos < p.text.len && p.text[p.pos] in [`+`, `-`] { p.pos++ }
		if p.pos >= p.text.len || !p.text[p.pos].is_digit() {
			return p.problem('exponent needs a digit')
		}
		for p.pos < p.text.len && p.text[p.pos].is_digit() { p.pos++ }
	}
	return p.text[start..p.pos].clone()
}

fn (mut p ProjectJsonParser) value(key string, depth int) !int {
	if depth > 64 { return p.problem('nesting exceeds 64 levels') }
	p.space()
	if p.pos >= p.text.len { return p.problem('expected a value') }
	id := p.nodes.len
	start := p.pos
	byte := p.text[p.pos]
	if byte in [`{`, `[`] {
		object := byte == `{`
		p.nodes << ProjectJsonNode{
			kind:  if object {
				ProjectJsonKind.object
			} else {
				ProjectJsonKind.array
			}
			key:   key
			start: start
		}
		p.pos++
		close := if object { `}` } else { `]` }
		p.space()
		if p.pos < p.text.len && p.text[p.pos] == close {
			p.pos++
			p.nodes[id].end = p.pos
			return id
		}
		mut last := -1
		mut seen := map[string]bool{}
		for {
			p.space()
			mut child_key := ''
			if object {
				child_key = p.string_()!
				if child_key in seen { return p.problem('duplicate key ${child_key}') }
				seen[child_key.clone()] = true
				p.space()
				if p.pos >= p.text.len || p.text[p.pos] != `:` {
					return p.problem('expected colon')
				}
				p.pos++
			}
			child := p.value(child_key, depth + 1)!
			if last < 0 { p.nodes[id].first = child } else { p.nodes[last].next = child }
			last = child
			p.space()
			if p.pos >= p.text.len { return p.problem('unterminated container') }
			if p.text[p.pos] == close {
				p.pos++
				p.nodes[id].end = p.pos
				break
			}
			if p.text[p.pos] != `,` { return p.problem('expected comma or closing delimiter') }
			p.pos++
		}
		return id
	}
	if byte == `"` {
		value := p.string_()!
		p.nodes << ProjectJsonNode{ kind: .text, key: key, text: value, start: start, end: p.pos }
		return id
	}
	if byte == `-` || byte.is_digit() {
		value := p.number()!
		p.nodes << ProjectJsonNode{ kind: .number, key: key, text: value, start: start, end: p.pos }
		return id
	}
	for literal in ['true', 'false', 'null'] {
		if p.text[p.pos..].starts_with(literal) {
			p.pos += literal.len
			p.nodes << ProjectJsonNode{
				kind:  if literal == 'null' {
					ProjectJsonKind.null_
				} else {
					ProjectJsonKind.boolean
				}
				key:   key
				text:  literal.clone()
				start: start
				end:   p.pos
			}
			return id
		}
	}
	return p.problem('unexpected value')
}

fn project_json(text &string) !ProjectJson {
	if !utf8.validate_str(text.clone()) { return error('JSON is not valid UTF-8') }
	mut parser := ProjectJsonParser{ text: text.clone() }
	root := parser.value('', 0)!
	parser.space()
	if root != 0 || parser.pos != parser.text.len { return parser.problem('text after value') }
	return ProjectJson{ nodes: parser.nodes }
}

// json_property preserves the original numeric tokens when a service envelope
// carries annotations; decoding through a floating-point Any would lose them.
pub fn json_property(text &string, key string) !string {
	doc := project_json(text)!
	id := doc.member(0, key) or { return error('missing JSON property') }
	return text[doc.nodes[id].start..doc.nodes[id].end].clone()
}

pub fn parse_records(text &string) ![]Annotation {
	doc := project_json(text)!
	if doc.nodes[0].kind != .array { return error('records must be an array') }
	mut records := []Annotation{}
	mut child := doc.nodes[0].first
	for child >= 0 {
		if records.len >= 1024 { return error('at most 1024 annotations per batch') }
		line := text[doc.nodes[child].start..doc.nodes[child].end].clone()
		records << parse_record(&line)!
		child = doc.nodes[child].next
	}
	return records
}
