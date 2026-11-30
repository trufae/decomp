// Copyright (c) 2026 fast-decomp contributors and V decomp contributors. MIT license.
module pipeline

import strings

fn (s &Session) name_evidence(index int, mut out strings.Builder) {
	function := &s.program.functions[index]
	if s.has_recognition {
		if named := s.recognition.name(index) {
			out.writeln(' * library name (likely): ${named.name.replace('*/', '* /')}; ${named.library.replace('*/', '* /')}; ${signature_evidence_text(named.evidence, named.round)}')
		}
		candidates := s.recognition.shown_candidates(index)
		for candidate in candidates {
			out.writeln(' * library candidate: ${candidate.replace('*/', '* /')}')
		}
	}
	if source := s.source_names.facts_index(index) {
		fact := &s.source_names.functions[source]
		for file in fact.files {
			path := s.source_names.text(file.file)
			out.writeln(' * source (likely): ${path.replace('*/', '* /')}:${file.first}..${file.last}; ${file.sites} reporter sites')
		}
		for name in fact.names {
			candidate := s.source_names.text(name.text)
			out.writeln(' * source name evidence: ${candidate.replace('*/', '* /')}; ${name.sites} sites, ${name.users} functions')
		}
	}
	if registered := s.source_names.registered_name(function.address) {
		out.writeln(' * registered name (likely): ${registered.replace('*/', '* /')}')
	}
	mut shown := map[u64]bool{}
	for reference in function.references {
		if reference.target in shown { continue }
		shown[reference.target] = true
		if name := s.debug.data_at(reference.target) {
			out.writeln(' * debug global 0x${reference.target:x}: ${name.replace('*/', '* /')}')
		}
	}
}
