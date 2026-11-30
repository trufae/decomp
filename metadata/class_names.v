// fd-classes model queries and derived names, preserving ambiguity and provenance.
module metadata

import discover

pub struct ClassImplementation {
pub:
	class    int
	function u64
}

struct ClassDerivedCandidate {
	class  int = -1
	kind   StructorKind
	number u32
	offset i64
	slot   int
}

fn class_build_names(ctx &ClassContext, edges &[]ClassEdges, wanted &[]bool, mut index Index) {
	mut classes := []Class{}
	mut taken := map[string]u32{}
	for p in ctx.protos {
		mut old_index := -1
		if p.type_info != 0 {
			for i, c in index.classes {
				if c.type_info == p.type_info {
					old_index = i
					break
				}
			}
		}
		mut name := ''
		mut raw := ''
		mut source := 'address'
		mut status := 'likely'
		if old_index >= 0 {
			old := &index.classes[old_index]
			name = old.name.clone()
			raw = old.raw.clone()
			source = old.source.clone()
			status = old.status.clone()
		} else if p.tables.len > 0 {
			t := &index.vtables[ctx.infos[p.tables[0].table].vtable]
			if t.class_name.len > 0 {
				name = t.class_name.clone()
				source = t.source.clone()
				status = t.status.clone()
			}
		}
		address := if p.tables.len > 0 { ctx.infos[p.tables[0].table].address } else { p.type_info }
		if name.len == 0 {
			name = 'class_${address:x}'
			source = 'address'
		}
		base_ident := identifier(&name)
		mut ident := base_ident.clone()
		mut suffix := taken[base_ident] or { u32(0) }
		if suffix > 0 {
			for {
				suffix++
				ident = '${base_ident}_${suffix}'
				if ident !in taken { break }
			}
		}
		taken[base_ident] = if suffix > 0 { suffix } else { u32(1) }
		taken[ident] = 1
		mut tables := []u64{}
		for t in p.tables { tables << ctx.infos[t.table].address }
		classes << Class{ name: name, ident: ident, raw: raw, type_info: p.type_info, vtables: tables, source: source, status: status, hierarchy: 'unknown' }
	}
	for c in 0 .. classes.len {
		classes[c].hierarchy = if !(*wanted)[c] {
			'rtti'
		} else if (*edges)[c].items.len > 0 {
			'likely'
		} else {
			'unknown'
		}
		for b in (*edges)[c].items {
			classes[c].bases << Base{
				class:        b.class
				type_info:    classes[b.class].type_info
				name:         classes[b.class].name.clone()
				offset:       b.offset
				offset_known: b.known
				is_virtual:   b.virtual
				public:       b.public
				status:       if b.likely {
					'likely'
				} else {
					'rtti'
				}
				evidence:     b.evidence
			}
			if c !in classes[b.class].derived { classes[b.class].derived << c }
		}
	}
	index.classes = classes
}

fn class_build_roles(ctx &ClassContext, refs &[]ClassCodeReference, program &discover.Program, mut index Index) {
	for i, t in index.class_tables {
		for s in 0 .. t.len {
			slot := index.slots[t.first_slot + s]
			if slot.kind == .pure { index.classes[t.class].is_abstract = true }
			if slot.function != 0 {
				index.roles << ClassRole{ function: slot.function, kind: .slot, class: t.class, table: i, slot: s }
			}
		}
		index.vtables[t.vtable].class_name = index.classes[t.class].name.clone()
	}
	for i, s in index.structors {
		index.roles << ClassRole{ function: s.function, kind: .structor, class: s.class, structor: i }
	}
	index.roles.sort(a.function < b.function)
	// The prescan and ctx.infos share one address-point numbering after joins.
	mut seen := map[string]bool{}
	for ref in refs {
		if ref.function < 0 || ref.function >= program.functions.len { continue }
		f := &program.functions[ref.function]
		if ref.table < 0 || ref.table >= ctx.infos.len { continue }
		address := ctx.infos[ref.table].address
		for t, table in index.class_tables {
			if table.address != address { continue }
			key := '${t}:${f.address}'
			if key !in seen {
				seen[key] = true
				index.table_references << TableReference{t, f.address}
			}
		}
	}
	index.table_references.sort_with_compare(class_reference_compare)
}

fn class_reference_compare(a &TableReference, b &TableReference) int {
	if a.table != b.table { return if a.table < b.table { -1 } else { 1 } }
	return if a.function < b.function {
		-1
	} else if a.function > b.function {
		1
	} else {
		0
	}
}

fn class_derived_names(mut index Index) {
	mut names := []FunctionName{}
	mut existing := map[u64]bool{}
	for name in index.names {
		if name.source != 'vtable' {
			names << name.clone()
			existing[name.address] = true
		}
	}
	mut i := 0
	for i < index.roles.len {
		address := index.roles[i].function
		mut end := i + 1
		for end < index.roles.len && index.roles[end].function == address { end++ }
		start := i
		i = end
		if address in existing { continue }
		mut structor := ClassDerivedCandidate{}
		mut ambiguous := false
		for k in start .. end {
			r := index.roles[k]
			mut candidate := ClassDerivedCandidate{}
			if r.kind == .structor {
				s := index.structors[r.structor]
				candidate = ClassDerivedCandidate{ class: s.class, kind: s.kind, number: s.number }
			} else {
				t := index.class_tables[r.table]
				s := index.slots[t.first_slot + r.slot]
				if s.kind in [.destructor, .deleting_destructor] {
					candidate = ClassDerivedCandidate{
						class:  if s.owner >= 0 {
							s.owner
						} else {
							r.class
						}
						kind:   if s.kind == .deleting_destructor {
							.deleting_destructor
						} else {
							.destructor
						}
						number: 1
					}
				}
			}
			if candidate.class < 0 { continue }
			if structor.class < 0 {
				structor = candidate
			} else if structor.class == candidate.class && structor.kind == candidate.kind {
				if candidate.number > structor.number { structor = candidate }
			} else {
				ambiguous = true
			}
		}
		if structor.class >= 0 && !ambiguous {
			c := &index.classes[structor.class]
			short := c.name.all_after_last('::')
			label := match structor.kind {
				.constructor { '${c.name}::${short} (constructor candidate)' }
				.destructor { '${c.name}::~${short}' }
				.deleting_destructor { '${c.name}::~${short} (deleting)' }
			}
			full := if structor.number > 1 { '${label} #${structor.number}' } else { label.clone() }
			names << FunctionName{ address: address, name: identifier(&full), full: full, source: 'class', status: 'likely' }
			continue
		}
		mut method := ClassDerivedCandidate{}
		mut thunk := ClassThunk{}
		mut several := false
		for k in start .. end {
			r := index.roles[k]
			if r.kind != .slot { continue }
			t := index.class_tables[r.table]
			s := index.slots[t.first_slot + r.slot]
			if s.kind == .thunk {
				thunk = ClassThunk{s.target, s.adjust}
				continue
			}
			if s.kind == .pure || s.folded {
				several = true
				continue
			}
			if s.owner < 0 { continue }
			candidate := ClassDerivedCandidate{
				class:  s.owner
				offset: if s.owner == r.class {
					t.offset
				} else {
					i64(0)
				}
				slot:   r.slot
			}
			if method.class < 0 {
				method = candidate
			} else if method != candidate {
				if method.class == candidate.class && (method.offset == 0) != (candidate.offset == 0) {
					if candidate.offset == 0 { method = candidate }
				} else {
					several = true
				}
			}
		}
		if several { continue }
		mut full := ''
		if method.class >= 0 {
			c := &index.classes[method.class]
			full = if method.offset == 0 {
				'${c.name}::vf${method.slot}'
			} else {
				'${c.name}::vf${method.offset}_${method.slot}'
			}
		} else if thunk.target != 0 {
			full = 'thunk_${thunk.target:x}_adjust_${thunk.adjust}'
		}
		if full.len > 0 {
			names << FunctionName{ address: address, name: identifier(&full), full: full, source: 'class', status: 'likely' }
		}
	}
	names.sort(a.address < b.address)
	index.names = names
}

fn class_counts(mut index Index) {
	index.class_stats.classes = u64(index.classes.len)
	index.class_stats.tables = u64(index.class_tables.len)
	for c in index.classes {
		if c.type_info != 0 { index.class_stats.with_rtti++ }
		if c.vtables.len == 0 { index.class_stats.rtti_only++ }
		if c.size > 0 { index.class_stats.sizes++ }
		for b in c.bases {
			if b.status == 'rtti' {
				index.class_stats.edges_rtti++
			} else {
				index.class_stats.edges_likely++
			}
		}
	}
	for s in index.slots {
		index.class_stats.methods[int(s.kind)]++
		if s.folded { index.class_stats.folded_slots++ }
	}
	for s in index.structors {
		if s.kind == .constructor {
			index.class_stats.constructors++
		} else {
			index.class_stats.destructors++
		}
	}
}

pub fn (index &Index) class_table_at(address u64) ?int {
	for i, t in index.class_tables { if t.address == address { return i } }
	return none
}

pub fn (index &Index) class_table(class int, offset i64) ?int {
	for i, t in index.class_tables { if t.class == class && t.offset == offset { return i } }
	return none
}

pub fn (index &Index) class_subtree(class int) []int {
	mut out := []int{}
	if class < 0 || class >= index.classes.len { return out }
	out << class
	mut seen := []bool{len: index.classes.len}
	seen[class] = true
	mut i := 0
	for i < out.len {
		for d in index.classes[out[i]].derived {
			if d >= 0 && d < seen.len && !seen[d] {
				seen[d] = true
				out << d
			}
		}
		i++
	}
	return out
}

pub fn (index &Index) class_base_offset(class int, base int) ?i64 {
	if class < 0 || base < 0 || class >= index.classes.len || base >= index.classes.len {
		return none
	}
	if class == base { return 0 }
	mut work := [ClassAt{class, 0}]
	mut seen := []bool{len: index.classes.len}
	for work.len > 0 {
		at := work.pop()
		if seen[at.class] { continue }
		seen[at.class] = true
		for b in index.classes[at.class].bases {
			if !b.offset_known || b.class < 0 || b.class >= index.classes.len { continue }
			here := ClassValue{ kind: .constant, offset: at.offset }.plus(b.offset)
			if here.kind == .unknown { return none }
			if b.class == base { return here.offset }
			work << ClassAt{b.class, here.offset}
		}
	}
	return none
}

pub fn (index &Index) class_implementations(class int, offset i64, slot int) []ClassImplementation {
	mut out := []ClassImplementation{}
	subtree := index.class_subtree(class)
	for c in subtree {
		base := index.class_base_offset(c, class) or { continue }
		at := ClassValue{ kind: .constant, offset: base }.plus(offset)
		if at.kind == .unknown { continue }
		i := index.class_table(c, at.offset) or { continue }
		t := index.class_tables[i]
		if slot < 0 || slot >= t.len { continue }
		s := index.slots[t.first_slot + slot]
		f := if s.kind == .thunk { s.target } else { s.function }
		mut seen := false
		for other in out {
			if other.function == f {
				seen = true
				break
			}
		}
		if !seen { out << ClassImplementation{c, f} }
	}
	return out
}
