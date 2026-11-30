module metadata

import math

struct SourceSaid {
	function       int
	file           int
	implementation bool
	line           u32
	name           int = -1
}

struct SourceOccurrence {
	file     int
	text     int
	first    u32
	last     u32
	function int
	name     int
}

fn source_facts(reporters &[]Reporter, sites &[]SourceSite, mut texts SourceTexts, min_calls u32) []FunctionFacts {
	mut out := []FunctionFacts{}
	fill_source_facts(reporters, sites, mut texts, min_calls, mut out)
	return out
}

fn fill_source_facts(reporters &[]Reporter, sites &[]SourceSite, mut texts SourceTexts, min_calls u32, mut out []FunctionFacts) {
	mut by_callee := map[u64]int{}
	for i, reporter in reporters { by_callee[source_callee_key(reporter.callee)] = i }
	mut said := []SourceSaid{}
	for site in sites {
		ri := by_callee[source_callee_key(site.callee)] or { continue }
		r := reporters[ri]
		path_id := texts.path_id(site.args[r.file]) or { continue }
		path_text := texts.texts[path_id].clone()
		path := source_path(&path_text) or { continue }
		arg_line := if r.line >= 0 { source_line_of(site.args[r.line]) } else { u32(0) }
		line := if arg_line > 0 { arg_line } else { path.line }
		mut name := -1
		if r.function >= 0 {
			if id := texts.text_id(site.args[r.function]) {
				if texts.kinds[id].function { name = id }
			}
		}
		file := texts.intern(&path.path)
		said << SourceSaid{ function: site.function, file: file, implementation: path.implementation, line: line, name: name }
	}
	said.sort_with_compare(source_said_compare)
	sorted := said
	mut start := 0
	for start < sorted.len {
		function := sorted[start].function
		mut end := start + 1
		for end < sorted.len && sorted[end].function == function { end++ }
		out << source_function_facts(function, &sorted[start..end])
		start = end
	}
	source_count_users(mut out)
	for fi in 0 .. out.len {
		mut unique := -1
		for k in 0 .. out[fi].names.len {
			n := out[fi].names[k]
			if n.users != 1 || !n.implementation { continue }
			text := &texts.texts[n.text]
			if text.contains('<lambda') || text.contains('{lambda') || text.contains('(anonymous class)::operator()') || text.contains('(lambda)::operator()') {
				continue
			}
			if unique >= 0 {
				unique = -1
				break
			}
			unique = k
		}
		if unique < 0 { continue }
		if out[fi].names.len == 1 {
			if out[fi].names[unique].sites < min_calls { continue }
			out[fi].rule = .unique
		} else {
			out[fi].rule = .unique_among
		}
		out[fi].chosen = unique
	}
}

fn source_said_compare(a &SourceSaid, b &SourceSaid) int {
	if a.function != b.function { return if a.function < b.function { -1 } else { 1 } }
	if a.file != b.file { return if a.file < b.file { -1 } else { 1 } }
	if a.name != b.name { return if a.name < b.name { -1 } else { 1 } }
	return if a.line < b.line {
		-1
	} else if a.line > b.line {
		1
	} else {
		0
	}
}

fn source_function_facts(function int, said &[]SourceSaid) FunctionFacts {
	mut result := FunctionFacts{ function: function, sites: u32(said.len) }
	fill_source_function_facts(said, mut result)
	return result
}

fn fill_source_function_facts(said &[]SourceSaid, mut result FunctionFacts) {
	for s in said {
		fi := result.files.len - 1
		if fi >= 0 && result.files[fi].file == s.file {
			result.files[fi].sites++
			if s.line != 0 {
				if result.files[fi].first == 0 || s.line < result.files[fi].first {
					result.files[fi].first = s.line
				}
				result.files[fi].last = math.max(result.files[fi].last, s.line)
			}
		} else {
			result.files << FileLines{ file: s.file, first: s.line, last: s.line, sites: 1, implementation: s.implementation }
		}
		if s.name < 0 { continue }
		ni := result.names.len - 1
		if ni >= 0 && result.names[ni].file == s.file && result.names[ni].text == s.name {
			result.names[ni].sites++
			if s.line != 0 {
				if result.names[ni].first == 0 || s.line < result.names[ni].first {
					result.names[ni].first = s.line
				}
				result.names[ni].last = math.max(result.names[ni].last, s.line)
			}
		} else {
			result.names << NameEvidence{ text: s.name, file: s.file, first: s.line, last: s.line, sites: 1, users: 1, implementation: s.implementation }
		}
	}
	result.files.sort_with_compare(source_file_lines_compare)
}

fn source_file_lines_compare(a &FileLines, b &FileLines) int {
	if a.implementation != b.implementation { return if a.implementation { -1 } else { 1 } }
	if a.sites != b.sites { return if a.sites > b.sites { -1 } else { 1 } }
	return if a.file < b.file {
		-1
	} else if a.file > b.file {
		1
	} else {
		0
	}
}

fn source_occurrence_compare(a &SourceOccurrence, b &SourceOccurrence) int {
	if a.file != b.file { return if a.file < b.file { -1 } else { 1 } }
	if a.text != b.text { return if a.text < b.text { -1 } else { 1 } }
	if a.first != b.first { return if a.first < b.first { -1 } else { 1 } }
	if a.last != b.last { return if a.last < b.last { -1 } else { 1 } }
	if a.function != b.function { return if a.function < b.function { -1 } else { 1 } }
	return if a.name < b.name {
		-1
	} else if a.name > b.name {
		1
	} else {
		0
	}
}

fn source_count_users(mut out []FunctionFacts) {
	mut occurrences := []SourceOccurrence{}
	for fi in 0 .. out.len {
		for ni in 0 .. out[fi].names.len {
			n := out[fi].names[ni]
			occurrences << SourceOccurrence{n.file, n.text, n.first, n.last, fi, ni}
		}
	}
	occurrences.sort_with_compare(source_occurrence_compare)
	mut start := 0
	for start < occurrences.len {
		mut end := start + 1
		for end < occurrences.len && occurrences[end].file == occurrences[start].file && occurrences[end].text == occurrences[start].text {
			end++
		}
		if occurrences[start].first == 0 {
			for i in start .. end {
				m := occurrences[i]
				out[m.function].names[m.name].users = u32(end - start)
			}
		} else {
			mut left := start
			for left < end {
				mut right := left + 1
				mut hull := occurrences[left].last
				for right < end && occurrences[right].first <= hull {
					hull = math.max(hull, occurrences[right].last)
					right++
				}
				for i in left .. right {
					m := occurrences[i]
					out[m.function].names[m.name].users = u32(right - left)
				}
				left = right
			}
		}
		start = end
	}
}
