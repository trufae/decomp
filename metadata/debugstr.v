// Native port of fd-names/strnames: evidence from source-location reporters.
// Every inferred source fact is likely, including a selected name.
module metadata

import discover
import image
import time

pub const source_max_args = 10

pub enum SourceArgKind {
	unknown
	integer
	address
}

pub struct SourceArg {
pub:
	kind  SourceArgKind
	value u64
}

pub enum SourceCalleeKind {
	function
	import_
}

pub struct SourceCallee {
pub:
	kind  SourceCalleeKind
	index int
}

pub struct SourceSite {
pub:
	function int
	address  u64
	callee   SourceCallee
	tail     bool
	args     [10]SourceArg
}

pub enum SourceRole {
	other
	file
	line
	function
	message
}

pub struct PositionStats {
pub mut:
	paths     u32
	lines     u32
	strings   u32
	functions u32
	distinct  u32
}

pub struct Reporter {
pub:
	callee   SourceCallee
	calls    u32
	sites    u32
	callers  u32
	file     int
	line     int = -1
	function int = -1
	roles    [10]SourceRole
	stats    [10]PositionStats
}

pub enum SourceNameRule {
	unique
	unique_among
}

pub struct FileLines {
pub mut:
	file           int
	first          u32
	last           u32
	sites          u32
	implementation bool
}

pub struct NameEvidence {
pub mut:
	text           int
	file           int
	first          u32
	last           u32
	sites          u32
	users          u32
	implementation bool
}

pub struct FunctionFacts implements IClone {
pub mut:
	function int
	files    []FileLines
	names    []NameEvidence
	chosen   int = -1
	rule     SourceNameRule
	sites    u32
}

pub struct Registration implements IClone {
pub:
	function u64
	name     string
	table    u64
	entries  u32
}

pub struct StringNameStats {
pub mut:
	path_strings              u32
	candidates                u32
	path_sites                u32
	reporter_sites            u32
	functions_with_file       u32
	functions_named           u32
	functions_with_candidates u32
}

pub struct StringNames implements IClone {
pub mut:
	reporters          []Reporter
	functions          []FunctionFacts
	registrations      []Registration
	texts              []string
	stats              StringNameStats
	scan_milliseconds  i64
	rules_milliseconds i64
}

pub struct SourceName implements IClone {
pub:
	name       string
	text       string
	file       string
	first      u32
	last       u32
	sites      u32
	users      u32
	source     string
	confidence string = 'likely'
}

pub fn (s &StringNames) text(id int) string {
	return if id >= 0 && id < s.texts.len { s.texts[id].clone() } else { '' }
}

pub fn (s &StringNames) facts_index(function int) ?int {
	mut lo := 0
	mut hi := s.functions.len
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if s.functions[mid].function < function { lo = mid + 1 } else { hi = mid }
	}
	if lo < s.functions.len && s.functions[lo].function == function { return lo }
	return none
}

pub fn (s &StringNames) registered_name(entry u64) ?string {
	mut name := ''
	for r in s.registrations {
		if r.function != entry { continue }
		if name.len > 0 && name != r.name { return none }
		name = r.name.clone()
	}
	if name.len == 0 { return none }
	for r in s.registrations { if r.function != entry && r.name == name { return none } }
	return name
}

// choice returns the selected likely reporter name, or an unambiguous registration.
// The caller must preserve stronger debug, symbol, and project names.
pub fn (s &StringNames) choice(function int, entry u64) ?SourceName {
	if i := s.facts_index(function) {
		f := &s.functions[i]
		if f.chosen >= 0 && f.chosen < f.names.len {
			e := &f.names[f.chosen]
			text := s.text(e.text)
			if parsed := function_text(&text) {
				return SourceName{
					name:   parsed.qualified.clone()
					text:   text.clone()
					file:   s.text(e.file)
					first:  e.first
					last:   e.last
					sites:  e.sites
					users:  e.users
					source: if f.rule == .unique {
						'reporter:unique'
					} else {
						'reporter:unique-among'
					}
				}
			}
		}
	}
	if name := s.registered_name(entry) {
		return SourceName{ name: name.clone(), text: name.clone(), source: 'registration' }
	}
	return none
}

// string_names scans executable bytes and read-only data without executing them.
// unique_min_calls is normally 1 for GCC/Clang and 2 for MSVC/LTCG.
pub fn string_names(img &image.Image, program &discover.Program, unique_min_calls u32) StringNames {
	mut result := StringNames{}
	build_string_names(img, program, unique_min_calls, mut result)
	return result
}

fn build_string_names(img &image.Image, program &discover.Program, min_calls u32, mut result StringNames) {
	clock := time.sys_mono_now()
	runs := source_string_runs(img)
	paths := source_path_runs(img, &runs)
	index := source_call_index(img, program)
	candidates := source_candidates(img, program, &paths)
	mut sites := source_walk(img, program, &paths, &index, &candidates)
	result.scan_milliseconds = (time.sys_mono_now() - clock) / 1000000
	rules_clock := time.sys_mono_now()
	sites.sort_with_compare(source_site_compare)
	mut texts := SourceTexts{}
	source_read_all(img, &runs, &sites, mut texts)
	reporters := source_reporters(&sites, &index, &texts)
	facts := source_facts(&reporters, &sites, mut texts, min_calls)
	mut registrations := source_registrations(img, program)
	registrations.sort_with_compare(source_registration_compare)
	result.stats = StringNameStats{ path_strings: u32(paths.len), candidates: u32(candidates.len), path_sites: u32(sites.len), functions_with_file: u32(facts.len) }
	for reporter in reporters { result.stats.reporter_sites += reporter.sites }
	for fact in facts {
		if fact.chosen >= 0 {
			result.stats.functions_named++
		} else if fact.names.len > 0 {
			result.stats.functions_with_candidates++
		}
	}
	result.reporters = reporters
	result.functions = facts
	result.registrations = registrations
	result.texts = texts.texts.clone()
	result.rules_milliseconds = (time.sys_mono_now() - rules_clock) / 1000000
}

fn source_site_compare(a &SourceSite, b &SourceSite) int {
	if a.callee.kind != b.callee.kind {
		return if int(a.callee.kind) < int(b.callee.kind) { -1 } else { 1 }
	}
	if a.callee.index != b.callee.index {
		return if a.callee.index < b.callee.index { -1 } else { 1 }
	}
	if a.function != b.function { return if a.function < b.function { -1 } else { 1 } }
	return if a.address < b.address {
		-1
	} else if a.address > b.address {
		1
	} else {
		0
	}
}

fn source_registration_compare(a &Registration, b &Registration) int {
	if a.function != b.function { return if a.function < b.function { -1 } else { 1 } }
	return if a.table < b.table {
		-1
	} else if a.table > b.table {
		1
	} else {
		0
	}
}
