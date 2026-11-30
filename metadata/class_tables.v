// fd-classes/tables.rs and build.rs table grouping / construction-table rules.
module metadata

import discover
import image

struct ClassBeside {
	primary int = -1
	offset  i64
}

struct ClassSeen {
mut:
	referenced bool
	at_zero    bool
	beside     []ClassBeside
}

struct ClassGroup implements IClone {
mut:
	type_info   u64
	key         u64
	tables      []ClassProtoTable
	has_primary bool
	referenced  bool
	symbol      bool
	address     u64
}

struct ClassVttEntry {
	slot  u64
	table int
}

fn class_unique_addresses(values &[]u64) []u64 {
	mut sorted := values.clone()
	sorted.sort()
	mut out := []u64{cap: sorted.len}
	for v in sorted { if out.len == 0 || out[out.len - 1] != v { out << v } }
	return out
}

fn class_candidate_entries(model &Index, referenced &[]u64, address u64) []u64 {
	mut out := []u64{}
	for t in model.vtables {
		if t.address > address && t.address - address <= 16 {
			out = []u64{len: int((t.address - address) / 8)}
			out << class_candidate_entries(model, referenced, t.address)
			return out
		}
		end := t.address + u64(t.methods.len) * 8
		if address < t.address || address >= end { continue }
		mut stop := end
		for k in 0 .. referenced.len {
			r := (*referenced)[k]
			if r > address {
				if r < stop { stop = r }
				break
			}
		}
		out << t.methods[int((address - t.address) / 8)..int((stop - t.address) / 8)]
		break
	}
	return out
}

fn class_add_code_tables(img &image.Image, program &discover.Program, mut model Index) {
	mut candidates := map[u64]bool{}
	mut addresses := []u64{}
	for t in model.vtables {
		if t.source != 'pointer_run' {
			addresses << t.address
			if t.source == 'msvc_rtti' {
				for s in 1 .. t.methods.len {
					a := t.address + u64(s) * 8
					addresses << a
					candidates[a] = true
				}
			}
			continue
		}
		for s in 0 .. t.methods.len {
			a := t.address + u64(s) * 8
			candidates[a] = true
			addresses << a
		}
		for s in 1 .. 3 {
			if t.address < u64(s) * 8 { break }
			a := t.address - u64(s) * 8
			if (img.read_u64(a) or { u64(1) }) != 0 { break }
			candidates[a] = true
			addresses << a
		}
	}
	if candidates.len == 0 { return }
	aps := class_unique_addresses(&addresses)
	hits := class_prescan(img, program, &aps)
	mut ids := []int{}
	for h in hits { if aps[h.table] in candidates { ids << h.function } }
	facts := class_walk(img, program, &aps, &ids)
	mut seen := []ClassSeen{len: aps.len}
	for f in facts.functions {
		for i in f.first .. f.first + f.len {
			e := facts.events[i]
			if e.kind == .ref { seen[e.table].referenced = true }
			if e.kind != .store { continue }
			seen[e.table].referenced = true
			if e.offset == 0 {
				seen[e.table].at_zero = true
				continue
			}
			if e.base == .other { continue }
			mut primary := -1
			for k := f.first + f.len - 1; k >= f.first; k-- {
				p := facts.events[k]
				if p.kind == .store && p.offset == 0 && p.base == e.base && (e.base != .new_ || p.call == e.call) {
					primary = p.table
					break
				}
			}
			seen[e.table].beside << ClassBeside{primary, e.offset}
		}
	}
	mut referenced := []u64{}
	for i, s in seen { if s.referenced { referenced << aps[i] } }
	mut code := map[u64]ClassBeside{}
	for k, s in seen {
		if !s.referenced || aps[k] !in candidates { continue }
		if s.at_zero {
			code[aps[k]] = ClassBeside{}
			continue
		}
		if s.beside.len == 0 || s.beside[0].primary < 0 || s.beside[0].offset <= 0 { continue }
		first := s.beside[0]
		mut agrees := true
		for b in s.beside {
			if b != first {
				agrees = false
				break
			}
		}
		if !agrees { continue }
		entries := class_candidate_entries(&model, &referenced, aps[k])
		for fn_address in entries {
			if thunk := class_this_thunk(img, program, fn_address) {
				if thunk.adjust == -first.offset {
					code[aps[k]] = first
					break
				}
			}
		}
	}
	mut rebuilt := []VTable{}
	mut emitted := map[u64]bool{}
	mut previous_end := u64(0)
	for table in model.vtables {
		if table.source !in ['pointer_run', 'msvc_rtti'] {
			rebuilt << table.clone()
			emitted[table.address] = true
			previous_end = table.address + u64(table.methods.len) * 8
			continue
		}
		mut starts := [table.address]
		mut low := if table.address >= 16 { table.address - 16 } else { u64(0) }
		if previous_end > low { low = previous_end }
		for r in referenced {
			if r >= low && r < table.address + u64(table.methods.len) * 8 && r !in starts && (r >= table.address || (table.source == 'pointer_run' && r in code)) {
				starts << r
			}
		}
		starts.sort()
		for a in starts {
			if a in emitted { continue }
			methods := class_candidate_entries(&model, &referenced, a)
			if methods.len == 0 { continue }
			if a == table.address && table.source == 'msvc_rtti' {
				mut original := table.clone()
				original.methods = methods.clone()
				rebuilt << original
				emitted[a] = true
				continue
			}
			use := code[a] or { ClassBeside{ primary: -2 } }
			installed := use.primary != -2
			primary := if use.primary >= 0 { aps[use.primary] } else { u64(0) }
			rebuilt << VTable{
				address:   a
				methods:   methods
				source:    if installed {
					'code'
				} else {
					'pointer_run'
				}
				status:    'likely'
				from_code: installed
				primary:   primary
				offset:    use.offset
			}
			emitted[a] = true
		}
		previous_end = table.address + u64(table.methods.len) * 8
	}
	rebuilt.sort(a.address < b.address)
	model.vtables = rebuilt
}

fn class_msvc(img &image.Image, model &Index) bool {
	for t in model.vtables { if t.source == 'msvc_rtti' { return true } }
	if img.format != .pe { return false }
	for h in img.exception_handlers { if h.kind in [.cxx_fh3, .cxx_fh4] { return true } }
	for i in img.imports {
		if i.name.starts_with('??') || i.name in ['_purecall', '__CxxFrameHandler3',
			'__CxxFrameHandler4', '_CxxThrowException'] {
			return true
		}
	}
	for e in img.exports { if e.name.starts_with('??') { return true } }
	return img.toolchain.compiler == .msvc
}

fn class_table_infos(img &image.Image, model &Index, msvc bool) []ClassTableInfo {
	mut infos := []ClassTableInfo{}
	cpp := class_has_cpp(img, model)
	for i, t in model.vtables {
		if t.methods.len == 0 { continue }
		mut eligible := t.source != 'pointer_run'
		mut layout := false
		mut offset := t.offset
		if !eligible && !msvc && cpp && t.address >= 16 && !class_other_object(img, t.address - 16) && !class_other_object(img, t.address) {
			top := i64(img.read_u64(t.address - 16) or { u64(1) })
			ti := img.read_u64(t.address - 8) or { u64(1) }
			if top <= 0 && top >= -0x1000000 && ti == 0 {
				eligible = true
				layout = true
				offset = -top
			}
		}
		if !eligible { continue }
		infos << ClassTableInfo{ vtable: i, address: t.address, offset: offset, type_info: t.type_info, symbol: t.source == 'symbol', layout_only: layout, primary: t.primary, from_code: t.from_code, len: t.methods.len }
	}
	return infos
}

fn class_construction_tables(img &image.Image, infos &[]ClassTableInfo) map[u64]bool {
	mut out := map[u64]bool{}
	for t in infos {
		if t.address < 16 { continue }
		header := t.address - 16
		for sym in img.symbols {
			if sym.name.starts_with('_ZTC') && header >= sym.address && (header == sym.address || header - sym.address < sym.size) {
				out[t.address] = true
				break
			}
		}
	}
	mut candidates := []ClassVttEntry{}
	if img.pointers.len > 0 {
		for p in img.pointers {
			if p.slot % 8 == 0 {
				if k := class_table_with_null_prefix(img, infos, p.target) {
					candidates << ClassVttEntry{p.slot, k}
				}
			}
		}
	} else {
		for t in infos {
			for n in 1 .. 513 {
				a := t.address + u64(n) * 8
				value := img.read_u64(a) or { break }
				if k := class_table_with_null_prefix(img, infos, value) {
					candidates << ClassVttEntry{a, k}
				}
			}
		}
	}
	candidates.sort(a.slot < b.slot)
	mut unique := []ClassVttEntry{}
	for c in candidates { if unique.len == 0 || unique[unique.len - 1] != c { unique << c } }
	mut k := 0
	for k < unique.len {
		mut end := k + 1
		for end < unique.len && unique[end].slot == unique[end - 1].slot + 8 { end++ }
		if end - k >= 2 {
			owner := unique[k].table
			mut own_end := owner + 1
			for own_end < infos.len && (*infos)[own_end].offset != 0 && (*infos)[own_end].type_info == (*infos)[owner].type_info {
				own_end++
			}
			mut is_vtt := false
			if (*infos)[owner].offset == 0 {
				for j in k + 1 .. end {
					if unique[j].table > owner && unique[j].table < own_end { is_vtt = true }
				}
			}
			if is_vtt {
				for j in k + 1 .. end {
					i := unique[j].table
					if i >= owner && i < own_end { continue }
					out[(*infos)[i].address] = true
					mut p := i + 1
					for p < infos.len && (*infos)[p].offset != 0 && (*infos)[p].type_info == (*infos)[i].type_info {
						out[(*infos)[p].address] = true
						p++
					}
				}
			}
		}
		k = end
	}
	return out
}

fn class_table_with_null_prefix(img &image.Image, infos &[]ClassTableInfo, address u64) ?int {
	mut lo := 0
	mut hi := infos.len
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if (*infos)[mid].address < address { lo = mid + 1 } else { hi = mid }
	}
	if lo >= infos.len { return none }
	gap := (*infos)[lo].address - address
	if gap > 32 || gap % 8 != 0 { return none }
	for k in u64(0) .. gap / 8 {
		if (img.read_u64(address + k * 8) or { u64(1) }) != 0 { return none }
	}
	return lo
}

fn class_join_null_slots(img &image.Image, model &Index, mut ctx ClassContext) {
	mut have_rtti := false
	for t in ctx.infos {
		if t.type_info != 0 {
			have_rtti = true
			break
		}
	}
	mut out := []ClassTableInfo{}
	mut k := 0
	for k < ctx.infos.len {
		mut t := ctx.infos[k]
		t.first = ctx.entries.len
		ctx.entries << model.vtables[t.vtable].methods
		k++
		if have_rtti || t.symbol || t.from_code {
			mut at := t.address + u64(t.len) * 8
			mut pending := []u64{}
			for _ in 0 .. 4096 {
				if k < ctx.infos.len {
					n := ctx.infos[k]
					absorbable := n.layout_only && !n.referenced && !n.symbol
					if n.address == at {
						if !absorbable { break }
						ctx.entries << pending
						pending.clear()
						ctx.entries << model.vtables[n.vtable].methods
						at = n.address + u64(n.len) * 8
						k++
						continue
					}
					header := if ctx.msvc { u64(8) } else { u64(16) }
					if n.address >= header && n.address - header == at && !absorbable { break }
				}
				mut boundary := false
				if t.from_code || ctx.msvc {
					for j in 1 .. model.vtables.len {
						if model.vtables[j].address == at && model.vtables[j - 1].address + u64(model.vtables[j - 1].methods.len) * 8 == at {
							boundary = true
							break
						}
					}
				}
				if boundary { break }
				mut word := u64(0)
				value := img.read_pointer(at) or { ~u64(0) }
				if value == 0 && !ctx.msvc && !t.from_code {
				} else if value != ~u64(0) && img.is_executable(value) {
					word = value
				} else {
					mut pure := false
					for imp in img.imports {
						if imp.slot == at && imp.name in ['__cxa_pure_virtual', '__cxa_deleted_virtual',
							'_purecall'] {
							pure = true
							break
						}
					}
					if !pure { break }
				}
				pending << word
				if at > ~u64(0) - 8 { break }
				at += 8
			}
			for pending.len > 0 && pending[pending.len - 1] == 0 { _ = pending.pop() }
			ctx.entries << pending
		}
		t.len = ctx.entries.len - t.first
		out << t
	}
	ctx.infos = out
}

fn class_group_compare(a &ClassGroup, b &ClassGroup) int {
	if a.type_info != b.type_info { return if a.type_info < b.type_info { -1 } else { 1 } }
	if a.key != b.key { return if a.key < b.key { -1 } else { 1 } }
	if a.has_primary != b.has_primary { return if a.has_primary { -1 } else { 1 } }
	if a.referenced != b.referenced { return if a.referenced { -1 } else { 1 } }
	if a.symbol != b.symbol { return if a.symbol { -1 } else { 1 } }
	return if a.address < b.address {
		-1
	} else if a.address > b.address {
		1
	} else {
		0
	}
}

fn class_proto_compare(a &ClassProto, b &ClassProto) int {
	aa := if a.tables.len > 0 { a.tables[0].table } else { 0x7fffffff }
	bb := if b.tables.len > 0 { b.tables[0].table } else { 0x7fffffff }
	if aa != bb { return if aa < bb { -1 } else { 1 } }
	return if a.type_info < b.type_info {
		-1
	} else if a.type_info > b.type_info {
		1
	} else {
		0
	}
}

fn class_group(model &Index, options &ClassOptions, mut ctx ClassContext) int {
	mut groups := []ClassGroup{}
	for i, t in ctx.infos {
		key := if t.type_info != 0 {
			u64(0)
		} else if t.primary != 0 {
			t.primary
		} else {
			t.address
		}
		mut attach := false
		if !ctx.msvc && groups.len > 0 && t.offset != 0 && t.primary == 0 {
			g := groups[groups.len - 1].clone()
			mut same_offset := false
			for old in g.tables { if old.offset == t.offset { same_offset = true } }
			if g.tables[g.tables.len - 1].table + 1 == i && g.type_info == t.type_info && !same_offset {
				attach = true
			}
		}
		if attach {
			groups[groups.len - 1].tables << ClassProtoTable{t.offset, i}
		} else {
			groups << ClassGroup{ type_info: t.type_info, key: key, tables: [ClassProtoTable{t.offset, i}], has_primary: t.offset == 0, referenced: t.referenced, symbol: t.symbol, address: t.address }
		}
	}
	groups.sort_with_compare(class_group_compare)
	mut duplicate := 0
	mut i := 0
	for i < groups.len {
		mut j := i + 1
		for j < groups.len && groups[j].type_info == groups[i].type_info && groups[j].key == groups[i].key {
			j++
		}
		mut proto := ClassProto{ type_info: groups[i].type_info, tables: groups[i].tables.clone() }
		for g in i + 1 .. j {
			if groups[g].has_primary && groups[i].has_primary {
				duplicate += groups[g].tables.len
				continue
			}
			for t in groups[g].tables {
				mut found := false
				for p in proto.tables {
					if p.offset == t.offset {
						found = true
						break
					}
				}
				if found { duplicate++ } else { proto.tables << t }
			}
		}
		proto.tables.sort(a.offset < b.offset)
		ctx.protos << proto
		i = j
	}
	if options.use_rtti {
		for c in model.classes {
			if c.type_info == 0 { continue }
			mut found := false
			for p in ctx.protos {
				if p.type_info == c.type_info {
					found = true
					break
				}
			}
			if !found { ctx.protos << ClassProto{ type_info: c.type_info } }
		}
	}
	ctx.protos.sort_with_compare(class_proto_compare)
	ctx.table_classes = []ClassTableOwner{len: ctx.infos.len}
	for c, p in ctx.protos {
		for t in p.tables { ctx.table_classes[t.table] = ClassTableOwner{c, t.offset} }
	}
	return duplicate
}
