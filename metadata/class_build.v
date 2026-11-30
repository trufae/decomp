// fd-classes/build.rs: whole-program class construction, allocation and size evidence.
module metadata

import discover
import image

const class_dealloc_names = ['_ZdlPv', '_ZdlPvm', '_ZdlPvj', '_ZdlPvy', '_ZdlPvSt11align_val_t',
	'_ZdlPvmSt11align_val_t', '_ZdaPv', '_ZdaPvm', 'free', '??3@YAXPEAX@Z', '??3@YAXPEAX_K@Z',
	'??_V@YAXPEAX@Z', '??_V@YAXPEAX_K@Z']
const class_sized_names = ['_ZdlPvm', '_ZdlPvj', '_ZdlPvy', '_ZdlPvmSt11align_val_t', '??3@YAXPEAX_K@Z']
const class_alloc_names = ['_Znwm', '_Znwj', '_Znwy', '_Znam', '_Znay', '_ZnwmRKSt9nothrow_t',
	'_ZnwmSt11align_val_t', 'malloc', '??2@YAPEAX_K@Z', '??_U@YAPEAX_K@Z']
const class_pure_names = ['__cxa_pure_virtual', '__cxa_deleted_virtual', '_purecall']

struct ClassAllocationVote {
	function u64
	size     i64
}

struct ClassAllocationCall {
	call     u16
	function u64
	size     i64
}

struct ClassAllocationPass {
mut:
	function u64
	before   bool
}

struct ClassAllocation {
mut:
	call   u16
	size   u32
	passed []ClassAllocationPass
	table  int = -1
}

enum ClassAllocUseKind {
	passed
	passed_before
	installed
}

struct ClassAllocUse {
	kind     ClassAllocUseKind
	size     u32
	function u64
	table    int
}

struct ClassSizeVotes {
mut:
	deleting   []u32
	allocating []u32
}

struct ClassAt {
	class  int
	offset i64
}

// analyze_program retains symbol/RTTI names and augments them with code-derived
// class evidence. The result owns all its arenas; consumers borrow &Index.
pub fn analyze_program(img &image.Image, program &discover.Program, options &ClassOptions) Index {
	mut model := analyze(img)
	class_build_program(img, program, options, mut model)
	return model
}

fn class_build_program(img &image.Image, program &discover.Program, options &ClassOptions, mut model Index) {
	class_find_program_tables(img, program, mut model)
	class_recover_itanium(img, mut model)
	class_recover_msvc(img, mut model)
	class_add_code_tables(img, program, mut model)
	mut ctx := ClassContext{ msvc: class_msvc(img, &model) }
	ctx.infos = class_table_infos(img, &model, ctx.msvc)
	if !ctx.msvc {
		construction := class_construction_tables(img, &ctx.infos)
		model.class_stats.construction_tables = u64(construction.len)
		mut kept := []ClassTableInfo{}
		for t in ctx.infos { if t.address !in construction { kept << t } }
		ctx.infos = kept
	}
	mut aps := []u64{}
	for t in ctx.infos { aps << t.address }
	before := class_prescan(img, program, &aps)
	for ref in before { ctx.infos[ref.table].referenced = true }
	class_join_null_slots(img, &model, mut ctx)
	aps.clear()
	for t in ctx.infos { aps << t.address }
	refs := class_prescan(img, program, &aps)
	model.class_stats.duplicate_tables = u64(class_group(&model, options, mut ctx))
	mut walk_set := []int{}
	mut installers := map[u64]bool{}
	for ref in refs {
		walk_set << ref.function
		installers[program.functions[ref.function].address] = true
	}
	mut slots := map[u64]bool{}
	for p in ctx.protos {
		for t in p.tables {
			info := ctx.infos[t.table]
			for j in info.first .. info.first + info.len {
				if ctx.entries[j] != 0 { slots[ctx.entries[j]] = true }
			}
		}
	}
	for i, f in program.functions {
		if f.address in slots && f.instructions.len <= 48 { walk_set << i }
		if f.instructions.len <= 1024 {
			for call in f.calls {
				if call.target in installers {
					walk_set << i
					break
				}
			}
		}
	}
	ctx.facts = class_walk(img, program, &aps, &walk_set)
	model.class_stats.walked = u64(ctx.facts.functions.len)
	model.class_stats.walk_skipped = u64(ctx.facts.skipped)
	class_known_functions(img, program, mut ctx.funcs)
	class_infer_deallocators(&ctx.facts, &slots, ctx.msvc, mut ctx.funcs)
	class_infer_allocators(&ctx.facts, &installers, mut ctx.funcs)
	for f in ctx.facts.functions { ctx.flags << class_flags(&ctx.funcs, &ctx.facts, f) }
	mut edges := []ClassEdges{len: ctx.protos.len}
	mut wanted := []bool{len: ctx.protos.len, init: true}
	mut by_ti := map[u64]int{}
	for c, p in ctx.protos { if p.type_info != 0 { by_ti[p.type_info] = c } }
	if options.use_rtti {
		for old in model.classes {
			if old.type_info == 0 || old.hierarchy != 'rtti' { continue }
			c := by_ti[old.type_info] or { continue }
			wanted[c] = false
			for base in old.bases {
				b := by_ti[base.type_info] or { continue }
				mut offset := base.offset
				mut known := base.offset_known
				if base.is_virtual && !ctx.msvc {
					if primary := ctx.primary(c) {
						address := ClassValue{ kind: .address, address: ctx.infos[primary].address }.plus(base.offset)
						if address.kind == .address {
							if value := img.read_u64(address.address) {
								if value < 1 << 24 {
									offset = i64(value)
									known = true
								}
							}
						}
					}
				}
				edges[c].items << ClassEdge{ class: b, offset: offset, known: known, virtual: base.is_virtual, public: base.public }
			}
		}
	}
	inferred := class_infer(&ctx, program, &wanted)
	for c in 0 .. wanted.len { if wanted[c] { edges[c] = inferred[c].clone() } }
	model.class_stats.cycles_broken = u64(class_break_cycles(mut edges))
	class_build_names(&ctx, &edges, &wanted, mut model)
	class_slot_model(img, program, &ctx, &edges, mut model)
	class_build_structors(&ctx, mut model)
	sizes := class_sizes(&ctx, &model.structors, &edges)
	for c in 0 .. model.classes.len { model.classes[c].size = u64(sizes[c]) }
	class_build_roles(&ctx, &refs, program, mut model)
	class_derived_names(mut model)
	model.allocators = ctx.funcs.alloc.keys()
	model.allocators.sort()
	class_counts(mut model)
}

fn class_known_functions(img &image.Image, program &discover.Program, mut funcs ClassFuncs) {
	for i, imp in img.imports {
		if imp.name in class_alloc_names { funcs.alloc_imports[i] = true }
		if imp.name in class_dealloc_names { funcs.dealloc_imports[i] = true }
		if imp.name in class_sized_names { funcs.sized_imports[i] = true }
	}
	for f in program.functions {
		name := if f.name.starts_with('?') { f.name.clone() } else { f.name.all_before('@') }
		if name in class_alloc_names { funcs.alloc[f.address] = true }
		if name in class_dealloc_names { funcs.dealloc[f.address] = true }
		if name in class_sized_names { funcs.sized_dealloc[f.address] = true }
	}
}

fn class_flags(funcs &ClassFuncs, facts &ClassCodeFacts, f ClassFunctionEvents) u8 {
	mut flags := u8(0)
	for i in f.first .. f.first + f.len {
		e := facts.events[i]
		if e.kind == .store && e.base == .this_ { flags |= class_installs }
		if e.kind == .return_ && e.returns_this { flags |= class_returns_this }
		if e.kind == .call && e.arg0.kind == .this_ && e.arg0.offset == 0 {
			if funcs.is_dealloc(e.target) { flags |= class_frees }
			if e.target.kind == .function { flags |= class_calls_this }
		}
	}
	return flags
}

fn class_infer_deallocators(facts &ClassCodeFacts, slots &map[u64]bool, msvc bool, mut funcs ClassFuncs) {
	mut votes := []ClassAllocationVote{}
	for f in facts.functions {
		if f.address !in slots { continue }
		mut returns_this := false
		mut last := -1
		for i in f.first .. f.first + f.len {
			e := facts.events[i]
			if e.kind == .call { last = i }
			if e.kind == .return_ && e.returns_this { returns_this = true }
		}
		if last < 0 || (!msvc && returns_this) { continue }
		e := facts.events[last]
		if e.target.kind == .function && e.arg0.kind == .this_ && e.arg0.offset == 0 && e.target.address !in slots {
			votes << ClassAllocationVote{e.target.address, if e.arg1.kind == .constant {
				e.arg1.offset
			} else {
				i64(-1)
			}}
		}
	}
	votes.sort(a.function < b.function)
	mut i := 0
	for i < votes.len {
		mut end := i + 1
		for end < votes.len && votes[end].function == votes[i].function { end++ }
		if end - i >= 8 {
			address := votes[i].function
			mut installs := false
			if fi := facts.index(address) {
				f := facts.functions[fi]
				for k in f.first .. f.first + f.len {
					e := facts.events[k]
					if e.kind == .store && e.base == .this_ {
						installs = true
						break
					}
				}
			}
			if !installs {
				funcs.dealloc[address] = true
				mut constant := true
				mut sizes := map[i64]bool{}
				for k in i .. end {
					if votes[k].size < 8 { constant = false }
					sizes[votes[k].size] = true
				}
				if constant && sizes.len >= 3 { funcs.sized_dealloc[address] = true }
			}
		}
		i = end
	}
}

fn class_infer_allocators(facts &ClassCodeFacts, installers &map[u64]bool, mut funcs ClassFuncs) {
	mut votes := []ClassAllocationVote{}
	for f in facts.functions {
		mut calls := []ClassAllocationCall{}
		for i in f.first .. f.first + f.len {
			e := facts.events[i]
			mut used := -1
			if e.kind == .call && e.target.kind == .function {
				if e.arg0.kind == .new_ && e.arg0.offset == 0 && e.target.address in installers {
					used = int(e.arg0.call)
				}
				if e.arg0.kind == .constant && e.arg0.offset >= 8 && e.arg0.offset < 1 << 28 {
					calls << ClassAllocationCall{e.call, e.target.address, e.arg0.offset}
				}
			} else if e.kind == .store && e.base == .new_ && e.offset == 0 {
				used = int(e.call)
			}
			if used >= 0 {
				for call in calls {
					if int(call.call) == used {
						votes << ClassAllocationVote{call.function, call.size}
						break
					}
				}
			}
		}
	}
	votes.sort(a.function < b.function)
	mut i := 0
	for i < votes.len {
		mut end := i + 1
		for end < votes.len && votes[end].function == votes[i].function { end++ }
		if end - i >= 8 && votes[i].function !in installers {
			mut distinct := map[i64]bool{}
			for k in i .. end { distinct[votes[k].size] = true }
			if distinct.len >= 3 { funcs.alloc[votes[i].function] = true }
		}
		i = end
	}
}

fn class_break_cycles(mut edges []ClassEdges) int {
	mut color := []u8{len: edges.len}
	mut dropped := 0
	for root in 0 .. edges.len {
		if color[root] != 0 { continue }
		mut stack := [ClassStackFrame{ block: root }]
		color[root] = 1
		for stack.len > 0 {
			last := stack.len - 1
			c := stack[last].block
			k := stack[last].next
			if k >= edges[c].items.len {
				color[c] = 2
				_ = stack.pop()
				continue
			}
			b := edges[c].items[k].class
			if b < 0 || b >= edges.len || color[b] == 1 {
				edges[c].items.delete(k)
				dropped++
				continue
			}
			stack[last].next++
			if color[b] == 0 {
				color[b] = 1
				stack << ClassStackFrame{ block: b }
			}
		}
	}
	return dropped
}

fn class_primary_base(ctx &ClassContext, edges &[]ClassEdges, class int) ?int {
	mut fallback := -1
	for b in (*edges)[class].items {
		if b.virtual || !b.known || b.offset != 0 { continue }
		if fallback < 0 { fallback = b.class }
		if _ := ctx.primary(b.class) { return b.class }
	}
	if fallback >= 0 { return fallback }
	return none
}

fn class_subobject(ctx &ClassContext, edges &[]ClassEdges, class int, offset i64) ?int {
	mut level := [ClassAt{class, 0}]
	mut seen := map[int]bool{}
	for _ in 0 .. 64 {
		mut next := []ClassAt{}
		mut found := -1
		mut found_primary := false
		for item in level {
			for b in (*edges)[item.class].items {
				if !b.known { continue }
				v := ClassValue{ kind: .constant, offset: item.offset }.plus(b.offset)
				if v.kind == .unknown { continue }
				if v.offset == offset && !found_primary {
					found = b.class
					if _ := ctx.primary(b.class) { found_primary = true }
				}
				if b.class !in seen {
					seen[b.class] = true
					next << ClassAt{b.class, v.offset}
				}
			}
		}
		if found >= 0 { return found }
		if next.len == 0 { break }
		level = next.clone()
	}
	return none
}

fn class_allocation_uses(ctx &ClassContext, f ClassFunctionEvents) []ClassAllocUse {
	mut allocations := []ClassAllocation{}
	for i in f.first .. f.first + f.len {
		e := ctx.facts.events[i]
		if e.kind == .call {
			if e.arg0.kind == .new_ && e.arg0.offset == 0 && e.target.kind == .function {
				for k in 0 .. allocations.len {
					if allocations[k].call == e.arg0.call {
						allocations[k].passed << ClassAllocationPass{ function: e.target.address }
						break
					}
				}
			}
			if e.arg0.kind == .constant && e.arg0.offset > 0 && e.arg0.offset < 1 << 28 && ctx.funcs.is_alloc(e.target) {
				allocations << ClassAllocation{ call: e.call, size: u32(e.arg0.offset) }
			}
		} else if e.kind == .store && e.base == .new_ && e.offset == 0 {
			for k in 0 .. allocations.len {
				if allocations[k].call == e.call {
					allocations[k].table = e.table
					for p in 0 .. allocations[k].passed.len {
						allocations[k].passed[p].before = true
					}
					break
				}
			}
		}
	}
	mut out := []ClassAllocUse{}
	for a in allocations {
		for p in a.passed {
			out << ClassAllocUse{ kind: if p.before { .passed_before } else { .passed }, size: a.size, function: p.function }
		}
		if a.table >= 0 { out << ClassAllocUse{ kind: .installed, size: a.size, table: a.table } }
	}
	return out
}

fn class_build_structors(ctx &ClassContext, mut model Index) {
	mut dtor_slot := map[u64]Structor{}
	mut in_slot := map[u64]bool{}
	for t in model.class_tables {
		for k in t.first_slot .. t.first_slot + t.len {
			s := model.slots[k]
			in_slot[s.function] = true
			if t.offset == 0 && s.kind in [.destructor, .deleting_destructor] && s.function !in dtor_slot {
				dtor_slot[s.function] = Structor{
					function: s.function
					class:    t.class
					kind:     if s.kind == .deleting_destructor {
						.deleting_destructor
					} else {
						.destructor
					}
				}
			}
		}
	}
	mut called_by := map[u64]bool{}
	for address, _ in dtor_slot {
		f := class_events(ctx, address)
		for i in f.first .. f.first + f.len {
			e := ctx.facts.events[i]
			if e.kind == .call && e.target.kind == .function && e.arg0.kind == .this_ && e.arg0.offset == 0 {
				called_by[e.target.address] = true
			}
		}
	}
	mut after_alloc := map[u64]bool{}
	for f in ctx.facts.functions {
		uses := class_allocation_uses(ctx, f)
		for use in uses {
			if use.kind in [.passed, .passed_before] { after_alloc[use.function] = true }
		}
	}
	for k, f in ctx.facts.functions {
		flags := ctx.flags[k]
		if flags & class_installs == 0 { continue }
		mut first := -1
		mut last := -1
		for i in f.first .. f.first + f.len {
			e := ctx.facts.events[i]
			if e.kind == .store && e.base == .this_ && e.offset == 0 {
				if first < 0 { first = e.table }
				last = e.table
			}
		}
		if first < 0 { continue }
		mut evidence := structor_installs
		if flags & class_returns_this != 0 { evidence |= structor_returns_this }
		frees := flags & class_frees != 0
		if frees { evidence |= structor_frees }
		mut kind := StructorKind.constructor
		mut class := -1
		if dtor := dtor_slot[f.address] {
			kind = dtor.kind
			class = dtor.class
			evidence |= structor_slot
		} else if f.address in in_slot {
			continue
		} else if f.address in called_by || frees {
			if f.address in called_by { evidence |= structor_called_by_dtor }
			kind = if frees { .deleting_destructor } else { .destructor }
			if c := class_owner(ctx, first) { class = c.class }
		} else {
			if f.address in after_alloc { evidence |= structor_after_alloc }
			if c := class_owner(ctx, last) { class = c.class }
		}
		if class >= 0 {
			model.structors << Structor{ function: f.address, class: class, kind: kind, evidence: evidence }
		}
	}
	model.structors.sort_with_compare(class_structor_compare)
	mut number := u32(0)
	for i in 0 .. model.structors.len {
		if i == 0 || model.structors[i].class != model.structors[i - 1].class || model.structors[i].kind != model.structors[i - 1].kind {
			number = 0
		}
		number++
		model.structors[i].number = number
	}
}

fn class_structor_compare(a &Structor, b &Structor) int {
	if a.class != b.class { return if a.class < b.class { -1 } else { 1 } }
	if a.kind != b.kind { return if int(a.kind) < int(b.kind) { -1 } else { 1 } }
	return if a.function < b.function {
		-1
	} else if a.function > b.function {
		1
	} else {
		0
	}
}

fn class_pick_size(mut values []u32) u32 {
	values.sort()
	mut best := u32(0)
	mut count := 0
	mut i := 0
	for i < values.len {
		mut end := i + 1
		for end < values.len && values[end] == values[i] { end++ }
		if end - i > count {
			count = end - i
			best = values[i]
		}
		i = end
	}
	return best
}

fn class_sizes(ctx &ClassContext, structors &[]Structor, edges &[]ClassEdges) []u32 {
	mut votes := []ClassSizeVotes{len: ctx.protos.len}
	mut ctors := map[u64]int{}
	mut deleting := []ClassAt{}
	for s in structors {
		if s.kind == .constructor {
			ctors[s.function] = s.class
		} else {
			deleting << ClassAt{s.class, i64(s.function)}
		}
	}
	for c in 0 .. ctx.protos.len {
		if p := ctx.primary(c) {
			t := ctx.infos[p]
			for i in t.first .. t.first + t.len {
				f := ctx.entries[i]
				if ctx.function_flags(f) & class_frees != 0 { deleting << ClassAt{c, i64(f)} }
			}
		}
	}
	mut seen := map[string]bool{}
	for d in deleting {
		key := '${d.class}:${u64(d.offset)}'
		if key in seen { continue }
		seen[key] = true
		f := class_events(ctx, u64(d.offset))
		for i in f.first .. f.first + f.len {
			e := ctx.facts.events[i]
			if e.kind == .call && e.arg0.kind == .this_ && e.arg0.offset == 0 && e.arg1.kind == .constant && e.arg1.offset > 0 && e.arg1.offset < 1 << 28 && ctx.funcs.is_sized(e.target) {
				votes[d.class].deleting << u32(e.arg1.offset)
			}
		}
	}
	for f in ctx.facts.functions {
		uses := class_allocation_uses(ctx, f)
		for use in uses {
			if use.kind == .passed {
				if c := ctors[use.function] { votes[c].allocating << use.size }
			} else if use.kind == .installed {
				if c := class_owner(ctx, use.table) {
					if c.offset == 0 { votes[c.class].allocating << use.size }
				}
			}
		}
	}
	mut sizes := []u32{len: ctx.protos.len}
	for c in 0 .. sizes.len {
		sizes[c] = class_pick_size(mut votes[c].deleting)
		if sizes[c] == 0 { sizes[c] = class_pick_size(mut votes[c].allocating) }
	}
	mut drop := []bool{len: sizes.len}
	for c in 0 .. edges.len {
		for b in (*edges)[c].items {
			if b.known && b.offset == 0 && !b.virtual && sizes[c] > 0 && sizes[b.class] > sizes[c] {
				drop[b.class] = true
			}
		}
	}
	for c in 0 .. sizes.len { if drop[c] { sizes[c] = 0 } }
	return sizes
}
