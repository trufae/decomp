// fd-classes/build.rs slot ownership, destructor pairs, thunks and folded bodies.
module metadata

import discover
import image

struct ClassIntList {
mut:
	items []int
}

struct ClassPhantomEntry {
	class    int
	slot     int
	function u64
}

struct ClassDtor {
	kind   MethodKind
	likely bool
}

struct ClassDtorScore {
	slot  int
	score u32
}

struct ClassOccurrence {
mut:
	count   int
	slot    int
	differs bool
}

fn class_slot_key(class int, slot int) u64 { return (u64(u32(class)) << 32) | u64(u32(slot)) }

fn class_chain(ctx &ClassContext, edges &[]ClassEdges, class int, offset i64) []int {
	mut chain := []int{}
	mut at := if offset == 0 {
		class_primary_base(ctx, edges, class) or { -1 }
	} else {
		class_subobject(ctx, edges, class, offset) or { -1 }
	}
	for at >= 0 && at != class && at !in chain && chain.len < 64 {
		chain << at
		at = class_primary_base(ctx, edges, at) or { -1 }
	}
	return chain
}

fn class_phantom_compare(a &ClassPhantomEntry, b &ClassPhantomEntry) int {
	if a.class != b.class { return if a.class < b.class { -1 } else { 1 } }
	if a.slot != b.slot { return if a.slot < b.slot { -1 } else { 1 } }
	return if a.function < b.function {
		-1
	} else if a.function > b.function {
		1
	} else {
		0
	}
}

fn class_phantom(ctx &ClassContext, edges &[]ClassEdges) map[u64]u64 {
	mut children := []ClassIntList{len: ctx.protos.len}
	for c in 0 .. ctx.protos.len {
		b := class_primary_base(ctx, edges, c) or { continue }
		if _ := ctx.primary(b) { continue }
		if _ := ctx.primary(c) { children[b].items << c }
	}
	mut all := []ClassPhantomEntry{}
	for b, kids in children {
		if kids.items.len < 2 { continue }
		for c in kids.items {
			p := ctx.primary(c) or { continue }
			t := ctx.infos[p]
			for s in 0 .. t.len {
				f := ctx.entries[t.first + s]
				if f != 0 { all << ClassPhantomEntry{b, s, f} }
			}
		}
	}
	all.sort_with_compare(class_phantom_compare)
	mut phantom := map[u64]u64{}
	mut i := 0
	for i < all.len {
		mut end := i + 1
		for end < all.len && all[end] == all[i] { end++ }
		if end - i >= 2 {
			key := class_slot_key(all[i].class, all[i].slot)
			if key !in phantom { phantom[key] = all[i].function }
		}
		i = end
	}
	return phantom
}

fn class_chain_entry(ctx &ClassContext, phantom &map[u64]u64, class int, slot int) ?u64 {
	if p := ctx.primary(class) { return ctx.entry(p, slot) }
	return (*phantom)[class_slot_key(class, slot)] or { return none }
}

fn class_chain_has(ctx &ClassContext, phantom &map[u64]u64, class int, slot int) bool {
	if p := ctx.primary(class) { return ctx.infos[p].len > slot }
	return class_slot_key(class, slot) in phantom
}

fn class_intro(ctx &ClassContext, chain &[]int, slot int) int {
	for i := chain.len - 1; i >= 0; i-- {
		c := (*chain)[i]
		if p := ctx.primary(c) {
			if ctx.infos[p].len > slot { return c }
		}
	}
	return (*chain)[0]
}

fn class_symbol_dtor(name &string) ?MethodKind {
	if name.starts_with('??_G') || name.starts_with('??_E') { return .deleting_destructor }
	if name.starts_with('??1') { return .destructor }
	if !name.starts_with('_Z') { return none }
	mut end := name.len
	for i in 0 .. name.len {
		if (*name)[i] in [`@`, `.`] {
			end = i
			break
		}
	}
	mut kind := MethodKind.unknown
	if end >= 4 && (*name)[end - 4] == `D` && (*name)[end - 2] == `E` && (*name)[end - 1] == `v` {
		if (*name)[end - 3] == `0` { kind = .deleting_destructor }
		if (*name)[end - 3] in [`1`, `2`] { kind = .destructor }
	}
	if kind != .unknown { return kind }
	return none
}

fn class_calls_this(ctx &ClassContext, address u64, target u64) bool {
	if ctx.function_flags(address) & class_calls_this == 0 { return false }
	f := class_events(ctx, address)
	for i in f.first .. f.first + f.len {
		e := ctx.facts.events[i]
		if e.kind == .call && e.target.kind == .function && e.target.address == target && e.arg0.kind == .this_ && e.arg0.offset == 0 {
			return true
		}
	}
	return false
}

fn class_destructor_slots(ctx &ClassContext, program &discover.Program, by_address &map[u64]int, edges &[]ClassEdges) map[u64]ClassDtor {
	mut named := map[u64]MethodKind{}
	mut scores := map[u64]u32{}
	mut chains := []ClassIntList{len: ctx.protos.len}
	for c in 0 .. ctx.protos.len {
		mut chain := [c]
		chain << class_chain(ctx, edges, c, 0)
		chains[c].items = chain.clone()
		p := ctx.primary(c) or { continue }
		t := ctx.infos[p]
		for s in 0 .. t.len {
			f := ctx.entries[t.first + s]
			if f == 0 { continue }
			intro := class_intro(ctx, &chain, s)
			key := class_slot_key(intro, s)
			if fi := (*by_address)[f] {
				if kind := class_symbol_dtor(&program.functions[fi].name) {
					named[key] = kind
					continue
				}
			}
			mut score := u32(0)
			if !ctx.msvc {
				if s + 1 >= t.len || class_intro(ctx, &chain, s + 1) != intro { continue }
				g := ctx.entries[t.first + s + 1]
				if g == 0 || g == f { continue }
				fi := ctx.function_flags(f) & class_installs != 0
				gi := ctx.function_flags(g) & class_installs != 0
				calls := class_calls_this(ctx, g, f)
				frees := ctx.function_flags(g) & class_frees != 0
				if !(calls || (frees && (fi || gi)) || (fi && gi)) { continue }
				score = 3 * u32(calls) + 2 * u32(frees) + u32(fi) + u32(gi)
			} else {
				if ctx.function_flags(f) & class_frees == 0 { continue }
				mut body := ctx.function_flags(f) & class_installs != 0
				if !body {
					events := class_events(ctx, f)
					for i in events.first .. events.first + events.len {
						e := ctx.facts.events[i]
						if e.kind == .call && e.target.kind == .function && e.arg0.kind == .this_ && e.arg0.offset == 0 && ctx.function_flags(e.target.address) & class_installs != 0 {
							body = true
							break
						}
					}
				}
				if !body { continue }
				score = 1
			}
			scores[key] = (scores[key] or { 0 }) + score
		}
	}
	mut at_intro := map[u64]ClassDtor{}
	mut has_named := map[int]bool{}
	for key, kind in named {
		at_intro[key] = ClassDtor{ kind: kind }
		has_named[int(key >> 32)] = true
	}
	mut best := map[int]ClassDtorScore{}
	for key, score in scores {
		intro := int(key >> 32)
		slot := int(u32(key))
		if intro in has_named { continue }
		old := best[intro] or { ClassDtorScore{ slot: 0x7fffffff } }
		if score > old.score || (score == old.score && slot < old.slot) {
			best[intro] = ClassDtorScore{slot, score}
		}
	}
	for intro, pick in best {
		if ctx.msvc {
			at_intro[class_slot_key(intro, pick.slot)] = ClassDtor{.deleting_destructor, true}
		} else {
			at_intro[class_slot_key(intro, pick.slot)] = ClassDtor{.destructor, true}
			at_intro[class_slot_key(intro, pick.slot + 1)] = ClassDtor{.deleting_destructor, true}
		}
	}
	mut out := map[u64]ClassDtor{}
	for c in 0 .. ctx.protos.len {
		for t in ctx.protos[c].tables {
			base := if t.offset == 0 {
				c
			} else {
				class_subobject(ctx, edges, c, t.offset) or { continue }
			}
			chain := &chains[base].items
			for s in 0 .. ctx.infos[t.table].len {
				intro := class_intro(ctx, chain, s)
				if dtor := at_intro[class_slot_key(intro, s)] {
					out[class_slot_key(t.table, s)] = dtor
				}
			}
		}
	}
	return out
}

fn class_symbol_thunk(program &discover.Program, by_address &map[u64]int, by_name &map[string]u64, address u64) ?ClassThunk {
	fi := (*by_address)[address] or { return none }
	name := &program.functions[fi].name
	if !name.starts_with('_ZThn') { return none }
	mut at := 5
	mut adjust := i64(0)
	for at < name.len && (*name)[at] >= `0` && (*name)[at] <= `9` {
		digit := i64((*name)[at] - `0`)
		if adjust > (i64(0x7fffffffffffffff) - digit) / 10 { return none }
		adjust = adjust * 10 + digit
		at++
	}
	if at == 5 || at >= name.len || (*name)[at] != `_` { return none }
	target := '_Z${(*name)[at + 1..]}'
	entry := (*by_name)[target] or { return none }
	return ClassThunk{entry, -adjust}
}

fn class_edge_likely(edges &[]ClassEdges, class int, base int) bool {
	mut at := class
	mut likely := false
	for _ in 0 .. 64 {
		mut next := -1
		for e in (*edges)[at].items {
			if e.known && e.offset == 0 && !e.virtual {
				next = e.class
				likely = likely || e.likely
				break
			}
		}
		if next < 0 { return false }
		if next == base { return likely }
		at = next
	}
	return false
}

fn class_slot_model(img &image.Image, program &discover.Program, ctx &ClassContext, edges &[]ClassEdges, mut index Index) {
	mut by_address := map[u64]int{}
	mut by_name := map[string]u64{}
	for i, f in program.functions {
		by_address[f.address] = i
		if f.name.len > 0 { by_name[f.name.clone()] = f.address }
	}
	mut occurrences := map[u64]ClassOccurrence{}
	for p in ctx.protos {
		for t in p.tables {
			info := ctx.infos[t.table]
			for s in 0 .. info.len {
				f := ctx.entries[info.first + s]
				if f !in occurrences { occurrences[f] = ClassOccurrence{ slot: s } }
				occurrences[f].count++
				if occurrences[f].slot != s { occurrences[f].differs = true }
			}
		}
	}
	dtors := class_destructor_slots(ctx, program, &by_address, edges)
	phantom := class_phantom(ctx, edges)
	for c, p in ctx.protos {
		for t in p.tables {
			info := ctx.infos[t.table]
			chain := class_chain(ctx, edges, c, t.offset)
			first := index.slots.len
			for s in 0 .. info.len {
				f := ctx.entries[info.first + s]
				mut slot := ClassSlot{ function: f }
				mut pure := f == 0
				if fi := by_address[f] {
					function := &program.functions[fi]
					name := if function.name.starts_with('?') {
						function.name.clone()
					} else {
						function.name.all_before('@')
					}
					if name in class_pure_names {
						pure = true
					} else {
						occ := occurrences[f]
						if function.noreturn && occ.count >= 3 && occ.differs {
							pure = true
							slot.likely = true
						}
					}
				}
				if pure {
					slot.kind = .pure
					index.slots << slot
					continue
				}
				if t.offset != 0 {
					thunk := class_this_thunk(img, program, f) or { class_symbol_thunk(program, &by_address, &by_name, f) or { ClassThunk{} } }
					if thunk.target != 0 {
						slot.kind = .thunk
						slot.target = thunk.target
						slot.adjust = thunk.adjust
						index.slots << slot
						continue
					}
				}
				mut owner := if t.offset == 0 { c } else { -1 }
				for b in chain {
					if g := class_chain_entry(ctx, &phantom, b, s) {
						if g == f { owner = b } else { break }
					} else {
						if _ := ctx.primary(b) { break }
					}
				}
				if owner < 0 {
					if ctx.msvc {
						owner = c
					} else if chain.len > 0 {
						if _ := ctx.primary(chain[0]) { owner = chain[0] }
					}
				}
				slot.owner = owner
				if owner < 0 {
					slot.kind = .unknown
					slot.likely = true
					index.slots << slot
					continue
				}
				base_has := t.offset != 0 || (chain.len > 0 && class_chain_has(ctx, &phantom, chain[0], s))
				slot.kind = if owner != c {
					.inherited
				} else if base_has {
					.override_
				} else {
					.introduced
				}
				mut unknown_base := false
				if chain.len > 0 {
					if _ := ctx.primary(chain[0]) {} else { unknown_base = true }
				}
				if (t.offset != 0 && chain.len == 0) || (unknown_base && owner == c) {
					slot.likely = true
				}
				if dtor := dtors[class_slot_key(t.table, s)] {
					slot.kind = dtor.kind
					slot.likely = slot.likely || dtor.likely
				}
				if slot.kind != .introduced {
					for b in chain {
						if class_edge_likely(edges, c, b) {
							slot.likely = true
							break
						}
					}
				}
				index.slots << slot
			}
			index.class_tables << ClassTable{ class: c, address: info.address, offset: t.offset, vtable: info.vtable, first_slot: first, len: index.slots.len - first }
		}
	}
	mut owners := map[u64]int{}
	mut folded := map[u64]bool{}
	for slot in index.slots {
		if slot.owner < 0 { continue }
		if owner := owners[slot.function] {
			if owner != slot.owner { folded[slot.function] = true }
		} else {
			owners[slot.function] = slot.owner
		}
	}
	for i in 0 .. index.slots.len {
		if index.slots[i].function in folded { index.slots[i].folded = true }
	}
}
