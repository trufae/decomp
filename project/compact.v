// SPDX-License-Identifier: MIT
module project

// A field set is an atomic name/type pair, but retractions select individual
// properties. Replay the original pair and selected retraction when needed.
fn (p &Project) compact_field(subject &Subject, facts &Facts) ![]string {
	missing := if facts.name.len == 0 { u8(1) } else { u8(8) }
	source := if missing == 1 { facts.type_source.clone() } else { facts.name_source.clone() }
	mut name := ''
	mut typ := ''
	key := subject.key()
	for i, record in p.records {
		if p.record_line(i) != source.line { continue }
		current := record.subject() or { continue }
		if current.key() != key { continue }
		name = record.name.clone()
		typ = record.typ.clone()
		break
	}
	if name.len == 0 || typ.len == 0 {
		return error('field provenance has no original name/type pair')
	}
	set := Annotation{ target: subject.clone(), name: name, typ: typ, by: source.by.clone(), note: source.note.clone(), fp: source.fp.clone(), size: source.size, metadata: source.metadata }
	retract := Annotation{ target: subject.clone(), delete: true, present: missing }
	mut lines := [encode_record(&set), encode_record(&retract)]
	if facts.comment.len > 0 {
		comment := Annotation{ target: subject.clone(), comment: facts.comment.clone(), by: facts.comment_source.by.clone(), note: facts.comment_source.note.clone(), fp: facts.comment_source.fp.clone(), size: facts.comment_source.size, metadata: facts.comment_source.metadata }
		lines << encode_record(&comment)
	}
	return lines
}

pub fn (p &Project) compacted() !string {
	state := p.effective()
	mut lines := []string{}
	for subject in p.subjects() {
		facts := state[subject.key()].clone()
		if subject.kind == .field && ((facts.name.len == 0) != (facts.typ.len == 0)) {
			lines << p.compact_field(&subject, &facts)!
			continue
		}
		for group in compact_groups(&facts) {
			r := Annotation{
				target:   subject.clone()
				name:     group.name.clone()
				sig:      group.sig.clone()
				comment:  group.comment.clone()
				typ:      group.typ.clone()
				by:       group.by.clone()
				note:     group.note.clone()
				fp:       group.fp.clone()
				size:     group.size
				metadata: group.metadata
			}
			line := encode_record(&r)
			_ := parse_record(&line)!
			lines << line
		}
	}
	return if lines.len > 0 { lines.join('\n') + '\n' } else { '' }
}
