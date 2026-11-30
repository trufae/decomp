// fd-classes/infer.rs: evidence votes, conservative hierarchy and shape refinement.
module metadata

import discover

struct ClassVote {
mut:
	derived  int
	base     int
	offset   i64
	votes    u32
	evidence u8
}

struct ClassStored {
	table   int
	block   int
	dom_end int
	at      int
}

struct ClassStoreGroup {
mut:
	base   ClassStoreBase
	call   u16
	offset i64
	stores []ClassStored
}

struct ClassHolder {
mut:
	slot    int
	classes []int
}

struct ClassShape {
mut:
	holders map[u64]ClassHolder
}

struct ClassSharedSet {
	class int
	slots []int
}

fn class_vote(mut votes []ClassVote, wanted &[]bool, derived int, base int, offset i64, evidence u8) {
	if derived < 0 || base < 0 || derived == base || offset < 0 || derived >= wanted.len || !(*wanted)[derived] {
		return
	}
	for i in 0 .. votes.len {
		if votes[i].derived == derived && votes[i].base == base && votes[i].offset == offset {
			votes[i].votes++
			votes[i].evidence |= evidence
			return
		}
	}
	votes << ClassVote{derived, base, offset, 1, evidence}
}

fn class_owner(ctx &ClassContext, t int) ?ClassTableOwner {
	if t < 0 || t >= ctx.table_classes.len { return none }
	c := ctx.table_classes[t]
	if c.class < 0 || c.class >= ctx.protos.len { return none }
	return c
}

fn class_events(ctx &ClassContext, address u64) ClassFunctionEvents {
	i := ctx.facts.index(address) or { return ClassFunctionEvents{} }
	return ctx.facts.functions[i]
}

fn class_installed_class(ctx &ClassContext, address u64, dtor bool) ?int {
	f := class_events(ctx, address)
	mut table := -1
	for i in f.first .. f.first + f.len {
		e := ctx.facts.events[i]
		if e.kind == .store && e.base == .this_ && e.offset == 0 {
			table = e.table
			if dtor { break }
		}
	}
	c := class_owner(ctx, table)?
	if c.offset != 0 { return none }
	return c.class
}

fn class_last_installed(ctx &ClassContext, address u64, depth int) ?int {
	f := class_events(ctx, address)
	for i := f.first + f.len - 1; i >= f.first; i-- {
		e := ctx.facts.events[i]
		if e.kind == .store && e.base == .this_ && e.offset == 0 { return e.table }
		if depth > 0 && e.kind == .call && e.target.kind == .function && e.target.address != address && e.arg0.kind == .this_ && e.arg0.offset == 0 {
			if t := class_last_installed(ctx, e.target.address, depth - 1) { return t }
		}
	}
	return none
}

fn class_destructor_like(ctx &ClassContext) map[u64]bool {
	mut out := map[u64]bool{}
	mut slots := map[u64]bool{}
	for p in ctx.protos {
		for t in p.tables {
			info := ctx.infos[t.table]
			for i in info.first .. info.first + info.len {
				if ctx.entries[i] != 0 { slots[ctx.entries[i]] = true }
			}
		}
	}
	for i, f in ctx.facts.functions {
		is_slot := f.address in slots
		flags := ctx.flags[i]
		if (is_slot && flags & class_installs != 0) || flags & class_frees != 0 {
			out[f.address] = true
			if is_slot {
				for k in f.first .. f.first + f.len {
					e := ctx.facts.events[k]
					if e.kind == .call && e.target.kind == .function && e.arg0.kind == .this_ && e.arg0.offset == 0 {
						out[e.target.address] = true
					}
				}
			}
		}
	}
	return out
}

fn class_infer(ctx &ClassContext, program &discover.Program, wanted &[]bool) []ClassEdges {
	mut votes := []ClassVote{}
	dtors := class_destructor_like(ctx)
	for f in ctx.facts.functions {
		mut relevant := false
		for i in f.first .. f.first + f.len {
			e := ctx.facts.events[i]
			if e.kind == .store {
				if c := class_owner(ctx, e.table) {
					if (*wanted)[c.class] {
						relevant = true
						break
					}
				}
			}
		}
		if !relevant { continue }
		is_dtor := f.address in dtors
		mut groups := []ClassStoreGroup{}
		for i in f.first .. f.first + f.len {
			e := ctx.facts.events[i]
			if e.kind != .store || e.base == .other { continue }
			stored := ClassStored{e.table, e.block, e.dom_end, i}
			mut at := -1
			for k, g in groups {
				if g.base == e.base && g.offset == e.offset && (e.base != .new_ || g.call == e.call) {
					at = k
					break
				}
			}
			if at < 0 {
				groups << ClassStoreGroup{ base: e.base, call: e.call, offset: e.offset, stores: [stored] }
			} else {
				groups[at].stores << stored
			}
		}
		for group in groups {
			reverse := is_dtor && group.base == .this_
			for k, later in group.stores {
				mut earlier := -1
				for j := k - 1; j >= 0; j-- {
					s := group.stores[j]
					if s.block >= 0 && s.block <= later.block && later.block <= s.dom_end {
						earlier = j
						break
					}
				}
				if earlier < 0 { continue }
				base_t := if reverse { later.table } else { group.stores[earlier].table }
				derived_t := if reverse { group.stores[earlier].table } else { later.table }
				b := class_owner(ctx, base_t) or { continue }
				d := class_owner(ctx, derived_t) or { continue }
				class_vote(mut votes, wanted, d.class, b.class, d.offset - b.offset, class_edge_store_order)
			}
		}
		for i in f.first .. f.first + f.len {
			e := ctx.facts.events[i]
			if e.kind != .call || e.target.kind != .function || e.arg0.kind !in [
				.this_,
				.new_,
			] {
				continue
			}
			for group in groups {
				if group.offset != e.arg0.offset || (e.arg0.kind == .this_ && group.base != .this_) || (e.arg0.kind == .new_ && (group.base != .new_ || group.call != e.arg0.call)) {
					continue
				}
				mut selected := group.stores.len - 1
				if group.base == .this_ && is_dtor { selected = 0 }
				if group.base == .new_ && group.stores[selected].at <= i { continue }
				own := class_owner(ctx, group.stores[selected].table) or { continue }
				base := class_installed_class(ctx, e.target.address, e.target.address in dtors) or { continue }
				class_vote(mut votes, wanted, own.class, base, own.offset, class_edge_structor_call)
			}
		}
	}
	for c in 0 .. ctx.protos.len {
		if !(*wanted)[c] { continue }
		p := ctx.primary(c) or { continue }
		t := ctx.infos[p]
		for i in t.first .. t.first + t.len {
			f := ctx.entries[i]
			flags := ctx.function_flags(f)
			if f == 0 || flags & class_frees == 0 || (!ctx.msvc && flags & class_returns_this != 0) {
				continue
			}
			last := class_last_installed(ctx, f, 2) or { continue }
			x := class_owner(ctx, last) or { continue }
			if x.offset == 0 { class_vote(mut votes, wanted, c, x.class, 0, class_edge_destructor) }
		}
	}
	mut edges := class_resolve_votes(ctx.protos.len, &votes)
	shape := class_shape(ctx, program)
	class_descend(ctx, &shape, mut edges)
	for c in 0 .. ctx.protos.len {
		if !(*wanted)[c] { continue }
		for t in ctx.protos[c].tables {
			if t.offset == 0 { continue }
			mut existing := false
			for edge in edges[c].items {
				if edge.known && edge.offset == t.offset {
					existing = true
					break
				}
			}
			if existing { continue }
			if b := class_shape_best(ctx, &shape, c, t.table, true) {
				edges[c].items << ClassEdge{ class: b, offset: t.offset, known: true, public: true, likely: true, evidence: class_edge_subobject }
			}
		}
		edges[c].items.sort(a.offset < b.offset)
	}
	return edges
}

fn class_has_vote(votes &[]ClassVote, derived int, base int) bool {
	for v in votes { if v.derived == derived && v.base == base { return true } }
	return false
}

fn class_vote_compare(a &ClassVote, b &ClassVote) int {
	if a.derived != b.derived { return if a.derived < b.derived { -1 } else { 1 } }
	if a.offset != b.offset { return if a.offset < b.offset { -1 } else { 1 } }
	return if a.base < b.base {
		-1
	} else if a.base > b.base {
		1
	} else {
		0
	}
}

fn class_resolve_votes(count int, votes &[]ClassVote) []ClassEdges {
	mut kept := []ClassVote{}
	for v in votes { if !class_has_vote(votes, v.base, v.derived) { kept << v } }
	kept.sort_with_compare(class_vote_compare)
	mut edges := []ClassEdges{len: count}
	mut i := 0
	for i < kept.len {
		mut end := i + 1
		for end < kept.len && kept[end].derived == kept[i].derived && kept[end].offset == kept[i].offset {
			end++
		}
		mut rest := []ClassVote{}
		for j in i .. end {
			mut ancestor := false
			for k in i .. end {
				if j != k && class_has_vote(&kept, kept[k].base, kept[j].base) {
					ancestor = true
					break
				}
			}
			if !ancestor { rest << kept[j] }
		}
		rest.sort(a.votes > b.votes)
		if rest.len == 1 || (rest.len > 1 && u64(rest[0].votes) >= 2 * u64(rest[1].votes)) {
			v := rest[0]
			if v.derived >= 0 && v.derived < count && v.base >= 0 && v.base < count {
				edges[v.derived].items << ClassEdge{ class: v.base, offset: v.offset, known: true, public: true, likely: true, evidence: v.evidence }
			}
		}
		i = end
	}
	return edges
}

fn class_shape(ctx &ClassContext, program &discover.Program) ClassShape {
	mut shape := ClassShape{}
	class_fill_shape(ctx, program, mut shape)
	return shape
}

fn class_fill_shape(ctx &ClassContext, program &discover.Program, mut shape ClassShape) {
	mut slots := map[u64]int{}
	mut eligible := map[u64]bool{}
	for f in program.functions {
		mut size := u64(0)
		for b in f.blocks { if b.end_address >= b.address { size += b.end_address - b.address } }
		if size >= 16 && !f.noreturn { eligible[f.address] = true }
	}
	for c, p in ctx.protos {
		for t in p.tables {
			info := ctx.infos[t.table]
			for s in 0 .. info.len {
				f := ctx.entries[info.first + s]
				if f == 0 || f !in eligible { continue }
				if previous := slots[f] {
					if previous != s { slots[f] = -1 }
				} else {
					slots[f] = s
				}
				if t.offset == 0 {
					if f !in shape.holders { shape.holders[f] = ClassHolder{ slot: s } }
					shape.holders[f].classes << c
				}
			}
		}
	}
	keys := shape.holders.keys()
	for f in keys { if (slots[f] or { -1 }) < 0 { shape.holders.delete(f) } }
}

fn class_shape_best(ctx &ClassContext, shape &ClassShape, class int, table int, exact bool) ?int {
	t := ctx.infos[table]
	mut candidates := []int{}
	for s := t.len - 1; s >= 0; s-- {
		f := ctx.entries[t.first + s]
		if f !in shape.holders { continue }
		for c in shape.holders[f].classes {
			if c == class { continue }
			p := ctx.primary(c) or { continue }
			len := ctx.infos[p].len
			if (exact && len == t.len) || (!exact && len < t.len) {
				candidates << c
				if candidates.len >= 512 { break }
			}
		}
		if candidates.len > 0 { break }
	}
	mut sets := []ClassSharedSet{}
	mut best := -1
	mut best_len := 0
	mut tie := false
	for c in candidates {
		mut shared := []int{}
		for s in 0 .. t.len {
			f := ctx.entries[t.first + s]
			if f in shape.holders && c in shape.holders[f].classes { shared << s }
		}
		if shared.len > best_len {
			best = c
			best_len = shared.len
			tie = false
		} else if shared.len == best_len {
			tie = true
		}
		sets << ClassSharedSet{c, shared}
	}
	if best < 0 || best_len == 0 || tie { return none }
	mut winner := []int{}
	for s in sets {
		if s.class == best {
			winner = s.slots.clone()
			break
		}
	}
	for s in sets {
		for slot in s.slots { if slot !in winner { return none } }
	}
	return best
}

fn class_snapshot_descendant(edges &[]ClassEdges, class int, ancestor int) bool {
	mut at := class
	for _ in 0 .. 64 {
		if at == ancestor { return true }
		mut next := -1
		for edge in (*edges)[at].items {
			if edge.known && edge.offset == 0 {
				next = edge.class
				break
			}
		}
		if next < 0 { return false }
		at = next
	}
	return false
}

fn class_descend(ctx &ClassContext, shape &ClassShape, mut edges []ClassEdges) {
	snapshot := edges.clone()
	for d in 0 .. edges.len {
		dt := ctx.primary(d) or { continue }
		dlen := ctx.infos[dt].len
		mut k := -1
		for i, e in edges[d].items {
			if e.known && e.offset == 0 && e.likely && e.evidence != class_edge_destructor {
				k = i
				break
			}
		}
		if k < 0 { continue }
		mut a := edges[d].items[k].class
		for _ in 0 .. 16 {
			at := ctx.primary(a) or { break }
			alen := ctx.infos[at].len
			mut candidates := map[int]bool{}
			for s in 0 .. dlen {
				f := ctx.entry(dt, s) or { 0 }
				if f !in shape.holders || (ctx.entry(at, s) or { 0 }) == f { continue }
				for j, c in shape.holders[f].classes {
					if j >= 256 { break }
					candidates[c] = true
				}
			}
			mut ids := candidates.keys()
			ids.sort()
			mut best := -1
			mut best_shared := 0
			mut tie := false
			for b in ids {
				bt := ctx.primary(b) or { continue }
				blen := ctx.infos[bt].len
				if b == d || b == a || blen < alen || blen > dlen || class_snapshot_descendant(&snapshot, b, d) {
					continue
				}
				mut fits := true
				mut bdiff := 0
				mut ddiff := 0
				mut inherits := false
				mut own := 0
				mut shared := 0
				for s in 0 .. dlen {
					af := ctx.entry(at, s) or { 0 }
					df := ctx.entry(dt, s) or { 0 }
					if s >= alen || df != af { ddiff++ }
					if s >= blen { continue }
					bf := ctx.entry(bt, s) or { 0 }
					if s >= alen || bf != af {
						bdiff++
						if s < alen && df == af { fits = false }
						if bf in shape.holders {
							own++
							if bf == df { shared++ }
						}
					}
					if s < alen && af in shape.holders && af == bf { inherits = true }
				}
				if !fits || !inherits || shared == 0 || 2 * shared < own { continue }
				if blen == dlen {
					mut by_code := false
					for e in snapshot[b].items {
						if e.known && e.offset == 0 && e.class == a && e.evidence & (class_edge_store_order | class_edge_structor_call) != 0 {
							by_code = true
						}
					}
					if !by_code || ddiff <= bdiff { continue }
				}
				if shared > best_shared {
					best = b
					best_shared = shared
					tie = false
				} else if shared == best_shared {
					tie = true
				}
			}
			if best < 0 || tie { break }
			a = best
		}
		if a != edges[d].items[k].class {
			edges[d].items[k].class = a
			edges[d].items[k].evidence |= class_edge_shape
		}
	}
}
