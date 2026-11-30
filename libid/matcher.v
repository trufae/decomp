// Conservative library identity, including look-alikes and iterative call contexts.
module libid

import discover
import image

pub struct Rules {
pub:
	min_info           u32 = 16
	min_info_pure      u32 = 48
	min_info_unchecked u32 = 64
	max_rounds         u32 = 8
	templates_by_code  bool
}

pub enum Evidence {
	code
	calls
	unchecked
}

pub struct Named {
pub:
	function int
	file     int
	entry    u32
	evidence Evidence
	round    u8
}

pub struct CandidateName implements IClone {
pub:
	file int
	name u32
	text string
}

pub struct CandidateList implements IClone {
pub:
	names []CandidateName
	own   bool
}

pub struct Ambiguous {
pub:
	function int
	list     int
}

pub struct Matches {
pub mut:
	named     []Named
	ambiguous []Ambiguous
	lists     []CandidateList
}

pub fn (m &Matches) named_function(function int) ?Named {
	mut lo := 0
	mut hi := m.named.len
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if m.named[mid].function < function { lo = mid + 1 } else { hi = mid }
	}
	if lo < m.named.len && m.named[lo].function == function { return m.named[lo] }
	return none
}

pub fn (m &Matches) candidate_list_index(function int) ?int {
	mut lo := 0
	mut hi := m.ambiguous.len
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if m.ambiguous[mid].function < function { lo = mid + 1 } else { hi = mid }
	}
	if lo < m.ambiguous.len && m.ambiguous[lo].function == function { return m.ambiguous[lo].list }
	return none
}

struct Candidate {
	file  int
	entry u32
	e     Entry
}

struct Group {
	sig        Signature
	members    []int
	candidates []Candidate
	single     int = -1
}

struct FunctionKey {
	code     u64
	len      u32
	data     u64
	function int
}

fn key_compare(a &FunctionKey, b &FunctionKey) int {
	if a.code != b.code { return if a.code < b.code { -1 } else { 1 } }
	if a.len != b.len { return if a.len < b.len { -1 } else { 1 } }
	if a.data != b.data { return if a.data < b.data { -1 } else { 1 } }
	return if a.function < b.function {
		-1
	} else if a.function > b.function {
		1
	} else {
		0
	}
}

pub fn is_template_instance(name &string) bool {
	return if name.starts_with('?') { name.contains('?$') } else { name.contains('<') }
}

// Files are borrowed once; decisions retain only indices into their checked entry/name arrays.
pub fn match_signatures(files &[]SigFile, selected &Selection, program &discover.Program, sigs &ProgramSigs, known &[]string, rules Rules) Matches {
	mut out := Matches{}
	match_into(files, selected, program, sigs, known, rules, mut out)
	return out
}

fn candidate_name(files &[]SigFile, candidate &Candidate) string {
	return (*files)[candidate.file].name(candidate.e.name)
}

fn single_candidate(files &[]SigFile, candidates &[]Candidate) int {
	if candidates.len == 0 { return -1 }
	first_name := candidate_name(files, &(*candidates)[0])
	mut single := 0
	for candidate in candidates {
		if candidate.e.flags & own != 0 || candidate_name(files, candidate) != first_name {
			single = -1
			break
		}
	}
	return single
}

fn build_groups(files &[]SigFile, selected &Selection, program &discover.Program, sigs &ProgramSigs, mut groups []Group) {
	mut keyed := []FunctionKey{}
	for i in 0 .. program.functions.len {
		function := &program.functions[i]
		if i >= sigs.sigs.len || sigs.sigs[i].len == 0 || sigs.sigs[i].funclet || function.import_thunk || is_funclet_name(&function.name) {
			continue
		}
		sig := sigs.sigs[i]
		keyed << FunctionKey{ code: sig.code, len: sig.len, data: sig.data, function: i }
	}
	keyed.sort_with_compare(key_compare)
	mut at := 0
	for at < keyed.len {
		first := keyed[at]
		mut end := at + 1
		for end < keyed.len && keyed[end].code == first.code && keyed[end].len == first.len && keyed[end].data == first.data {
			end++
		}
		mut candidates := []Candidate{}
		for selection in selected.files {
			if selection.file < 0 || selection.file >= files.len { continue }
			file := &(*files)[selection.file]
			range := file.lookup(first.code)
			for i in range.start .. range.end {
				e := file.entries[i]
				if e.len == first.len && e.data == first.data {
					candidates << Candidate{ file: selection.file, entry: u32(i), e: e }
				}
			}
		}
		if candidates.len > 0 {
			mut members := []int{cap: end - at}
			for i in at .. end { members << keyed[i].function }
			single := single_candidate(files, &candidates)
			groups << Group{ sig: sigs.sigs[first.function], members: members, candidates: candidates, single: single }
		}
		at = end
	}
}

fn has_twin(files &[]SigFile, sig &Signature, candidate &Candidate) bool {
	name := candidate_name(files, candidate)
	family := &(*files)[candidate.file].meta.family
	mut found := false
	for file in files {
		if file.meta.family != *family { continue }
		range := file.lookup(sig.code)
		for i in range.start .. range.end {
			e := file.entries[i]
			if e.len == sig.len && (e.flags & own != 0 || file.name(e.name) != name) {
				found = true
				break
			}
		}
		if found { break }
	}
	return found
}

fn candidate_needs_context(files &[]SigFile, group &Group, candidate &Candidate, rules Rules) bool {
	name := candidate_name(files, candidate)
	return (!rules.templates_by_code && is_template_instance(&name)) || has_twin(files, &group.sig, candidate)
}

fn info_bytes(sig &Signature) u32 {
	return if sig.len > sig.masked { sig.len - sig.masked } else { u32(0) }
}

pub fn calls_hash_of(sigs &ProgramSigs, function int, names &[]u64) ?u64 {
	span := sigs.call_range(function)
	mut h := new_hasher(4)
	for i in span.start .. span.start + span.len {
		callee := sigs.callees[i]
		if u64(callee) >= u64(names.len) || (*names)[int(callee)] == 0 { return none }
		h.u64((*names)[int(callee)])
	}
	return h.finish()
}

fn learn(files &[]SigFile, decided &[]Named, mut names []u64) {
	for item in decided {
		if item.function < 0 || item.function >= names.len || names[item.function] != 0 { continue }
		file := &(*files)[item.file]
		e := file.entry(item.entry) or { continue }
		name := file.name(e.name)
		names[item.function] = name_hash(&name)
	}
}

fn match_into(files &[]SigFile, selected &Selection, program &discover.Program, sigs &ProgramSigs, known &[]string, rules Rules, mut out Matches) {
	mut groups := []Group{}
	build_groups(files, selected, program, sigs, mut groups)
	mut names := []u64{len: program.functions.len}
	mut exact := map[int]bool{}
	for selection in selected.files { exact[selection.file] = selection.rule.exact() }
	for i in 0 .. program.functions.len {
		if !program.functions[i].import_thunk && i < known.len && (*known)[i].len > 0 {
			names[i] = name_hash(&(*known)[i])
		}
	}
	mut decided := []Named{len: program.functions.len, init: Named{ function: -1 }}
	for group in groups {
		minimum := if group.sig.refs == 0 { rules.min_info_pure } else { rules.min_info }
		if group.members.len != 1 || sigs.call_range(group.members[0]).len > 0 || info_bytes(&group.sig) < minimum || group.single < 0 {
			continue
		}
		candidate := group.candidates[group.single]
		if !candidate_needs_context(files, &group, &candidate, rules) {
			decided[group.members[0]] = Named{ function: group.members[0], file: candidate.file, entry: candidate.entry, evidence: .code }
		}
	}
	learn(files, &decided, mut names)
	mut round := u32(0)
	mut unchecked_done := false
	for round < rules.max_rounds {
		round++
		mut found := []Named{}
		for group in groups {
			if sigs.call_range(group.members[0]).len == 0 { continue }
			mut hashes := []u64{cap: group.members.len}
			mut any_unknown := false
			for member in group.members {
				hash := calls_hash_of(sigs, member, &names) or { u64(0) }
				hashes << hash
				if hash == 0 { any_unknown = true }
			}
			if any_unknown { continue }
			mut multiplicity := map[u64]int{}
			for hash in hashes { multiplicity[hash]++ }
			for i, member in group.members {
				if decided[member].function >= 0 || multiplicity[hashes[i]] != 1 { continue }
				mut chosen := -1
				mut conflicting := false
				for k, candidate in group.candidates {
					if candidate.e.flags & calls == 0 || candidate.e.calls != hashes[i] { continue }
					if candidate.e.flags & own != 0 {
						conflicting = true
						break
					}
					if chosen >= 0 && candidate_name(files, &candidate) != candidate_name(files, &group.candidates[chosen]) {
						conflicting = true
						break
					}
					if chosen < 0 { chosen = k }
				}
				if chosen >= 0 && !conflicting {
					candidate := group.candidates[chosen]
					found << Named{
						function: member
						file:     candidate.file
						entry:    candidate.entry
						evidence: .calls
						round:    u8(if round > 255 {
							u32(255)
						} else {
							round
						})
					}
				}
			}
		}
		if found.len == 0 {
			if unchecked_done { break }
			unchecked_done = true
			for group in groups {
				if group.members.len != 1 || group.single < 0 || info_bytes(&group.sig) < rules.min_info_unchecked {
					continue
				}
				member := group.members[0]
				if decided[member].function >= 0 || sigs.call_range(member).len == 0 { continue }
				if _ := calls_hash_of(sigs, member, &names) { continue }
				mut all_exact := true
				for candidate in group.candidates {
					if !exact[candidate.file] {
						all_exact = false
						break
					}
				}
				candidate := group.candidates[group.single]
				if all_exact && !candidate_needs_context(files, &group, &candidate, rules) {
					found << Named{ function: member, file: candidate.file, entry: candidate.entry, evidence: .unchecked }
				}
			}
			if found.len == 0 { break }
		}
		for named in found { decided[named.function] = named }
		learn(files, &decided, mut names)
	}
	for named in decided { if named.function >= 0 { out.named << named } }
	for group in groups {
		if info_bytes(&group.sig) < rules.min_info { continue }
		mut undecided := []int{}
		for member in group.members { if decided[member].function < 0 { undecided << member } }
		if undecided.len == 0 { continue }
		mut own_code := false
		mut list := []CandidateName{}
		for candidate in group.candidates {
			if candidate.e.flags & own != 0 {
				own_code = true
				continue
			}
			list << CandidateName{ file: candidate.file, name: candidate.e.name, text: candidate_name(files, &candidate) }
		}
		list.sort(a.text < b.text)
		mut unique := []CandidateName{}
		for item in list {
			if unique.len == 0 || unique[unique.len - 1].text != item.text {
				unique << item.clone()
			}
		}
		if unique.len == 0 { continue }
		index := out.lists.len
		out.lists << CandidateList{ names: unique, own: own_code }
		for member in undecided { out.ambiguous << Ambiguous{ function: member, list: index } }
	}
	out.ambiguous.sort(a.function < b.function)
}

pub struct MatchReport {
pub mut:
	toolset    Toolset
	selection  Selection
	signatures ProgramSigs
	matches    Matches
}

// identify selects files for this image, scores fallback components independently,
// and finally runs cross-library call-context rounds with the selected files together.
pub fn identify(img &image.Image, program &discover.Program, files &[]SigFile, known &[]string, rules Rules) MatchReport {
	mut report := MatchReport{ toolset: identify_toolset(img) }
	identify_into(img, program, files, known, rules, mut report)
	return report
}

fn identify_into(img &image.Image, program &discover.Program, files &[]SigFile, known &[]string, rules Rules, mut report MatchReport) {
	selection := select_files(files, &report.toolset)
	mut lengths := []u32{}
	for item in selection.files { lengths << (*files)[item.file].lengths() }
	lengths.sort()
	wanted := unique_u32(&lengths)
	if selection.files.len == 0 { return }
	report.signatures = compute(img, program, &wanted)
	mut best_counts := map[u16]int{}
	mut best_files := map[u16]SelectedFile{}
	for item in selection.files {
		if item.rule != .best {
			report.selection.files << item
			continue
		}
		single := Selection{ files: [item] }
		result := match_signatures(files, &single, program, &report.signatures, known, rules)
		if item.group !in best_files || result.named.len > best_counts[item.group] {
			best_counts[item.group] = result.named.len
			best_files[item.group] = item
		}
	}
	mut groups := best_files.keys()
	groups.sort()
	for group in groups { report.selection.files << best_files[group] }
	report.selection.files.sort(a.file < b.file)
	report.matches = match_signatures(files, &report.selection, program, &report.signatures, known, rules)
}
