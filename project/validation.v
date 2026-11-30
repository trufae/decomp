module project

import os

// validate checks declaration layout and only the effective typed assertions.
// Superseded or retracted signatures do not prevent a project from being repaired.
pub fn (p &Project) validate(windows bool) ! {
	types := parse_types(&p.types, windows)!
	p.validate_with_types(&types)!
}

// Callers that already parsed types.h can reuse their borrowed type library.
pub fn (p &Project) validate_with_types(types &TypeLibrary) ! {
	if p.diagnostics.len > 0 { return error(p.diagnostics.join('\n')) }
	state := p.effective()
	mut keys := state.keys()
	keys.sort()
	for key in keys {
		facts := state[key].clone()
		if facts.sig.len > 0 {
			_ := validate_signature(&facts.sig, types) or { return error('annotations.jsonl:${facts.sig_source.line}: ${key} signature: ${err.msg()}') }
		}
		if facts.typ.len > 0 {
			parsed := parse_type(&facts.typ, types) or { return error('annotations.jsonl:${facts.type_source.line}: ${key} type: ${err.msg()}') }
			_, _ := parsed.types.size_align(parsed.type_id) or { return error('annotations.jsonl:${facts.type_source.line}: ${key} needs a type with a known object size: ${err.msg()}') }
		}
	}
}

pub fn append_types_for_abi(path &string, declaration &string, windows bool) ! {
	if declaration.len > 65536 { return error('declaration exceeds 64 KiB') }
	if !declaration.trim_space().ends_with(';') {
		return error('C declaration must end in a semicolon')
	}
	file := os.join_path(*path, 'types.h')
	previous := read_bounded(file.clone(), 4 * 1024 * 1024, true)!
	combined := previous + '\n' + *declaration + '\n'
	_ := parse_types(&combined, windows)!
	append_line(file, declaration)!
}

pub fn append_checked(path &string, record &Annotation, windows bool) ! {
	line := encode_record(record)
	parsed := parse_record(&line)!
	mut p := Project{ path: path.clone(), types: read_bounded(os.join_path(*path, 'types.h'), 4 * 1024 * 1024, true)! }
	p.read_annotations()!
	p.records << parsed
	p.record_lines << p.next_line
	p.validate(windows)!
	append_line(os.join_path(*path, 'annotations.jsonl'), &line)!
}
