// Native V translation of fast-decomp's seeded recursive CFG recovery.
module discover

import image
import x86

struct Seed {
mut:
	address u64
	name    string
	source  string
}

fn decode_at(img &image.Image, address u64) !x86.Instruction {
	if !img.is_executable(address) { return error('non-executable address 0x${address:x}') }
	span := img.file_span(address) or { return error('unbacked address 0x${address:x}') }
	end := span.offset + if span.size < 15 { span.size } else { 15 }
	return x86.decode(&img.data[span.offset..end], address)
}

fn add_seed(img &image.Image, mut seeds []Seed, mut known map[u64]bool, address u64, name string, source string) {
	if address == 0 || address in known || !img.is_executable(address) { return }
	known[address] = true
	seeds << Seed{ address: address, name: name, source: source }
}

pub fn discover(img &image.Image, options &Options) !Program {
	if img.arch != .x86_64 {
		return error('function discovery supports x86-64; image architecture is ${img.arch}')
	}
	mut seeds := []Seed{}
	mut known := map[u64]bool{}
	if options.use_hints {
		for h in img.functions {
			add_seed(img, mut seeds, mut known, h.address, h.name.clone(), h.source.clone())
		}
	}
	for e in img.exports {
		add_seed(img, mut seeds, mut known, e.address, e.name.clone(), 'export')
	}
	for s in img.symbols {
		if s.kind == .function {
			add_seed(img, mut seeds, mut known, s.address, s.name.clone(), 'symbol')
		}
	}
	for imp in img.imports {
		add_seed(img, mut seeds, mut known, imp.stub, imp.name.clone(), 'import')
	}
	for e in img.entries { add_seed(img, mut seeds, mut known, e.address, '', 'entry') }
	add_seed(img, mut seeds, mut known, img.entry, '', 'entry')
	for a in options.extra_entries { add_seed(img, mut seeds, mut known, a, '', 'explicit') }
	if options.pointer_scan {
		for pointer in img.pointers {
			add_seed(img, mut seeds, mut known, pointer.target, '', 'pointer (likely)')
		}
	}
	seeds.sort(a.address < b.address)
	mut p := Program{}
	mut covered := map[u64]bool{}
	mut index := 0
	for index < seeds.len {
		address := seeds[index].address
		name := seeds[index].name.clone()
		source := seeds[index].source.clone()
		mut f := explore(img, address, &name, &source, &known, options)
		for ins in f.instructions { covered[ins.address] = true }
		mut targets := []u64{}
		for c in f.calls { if c.target != 0 && !c.indirect { targets << c.target } }
		p.functions << f
		for target in targets { add_seed(img, mut seeds, mut known, target, '', 'call') }
		index++
	}
	if options.gap_scan {
		// A gap is seeded only at a conventional aligned prologue; its confidence stays visible.
		for section in img.sections {
			if !section.executable || section.file_size == 0 { continue }
			mut address := section.address
			for address - section.address < section.file_size {
				if address !in covered && address !in known && address & 15 == 0 && prologue_at(img, address) {
					add_seed(img, mut seeds, mut known, address, '', 'prologue (likely)')
				}
				address += 16
			}
		}
		for index < seeds.len {
			address := seeds[index].address
			name := seeds[index].name.clone()
			source := seeds[index].source.clone()
			if address !in covered {
				mut f := explore(img, address, &name, &source, &known, options)
				for ins in f.instructions { covered[ins.address] = true }
				mut targets := []u64{}
				for c in f.calls { if c.target != 0 && !c.indirect { targets << c.target } }
				p.functions << f
				for target in targets { add_seed(img, mut seeds, mut known, target, '', 'call') }
			}
			index++
		}
	}
	p.functions.sort(a.address < b.address)
	return p
}

fn prologue_at(img &image.Image, address u64) bool {
	b0 := img.read_u8(address) or { return false }
	b1 := img.read_u8(address + 1) or { return false }
	b2 := img.read_u8(address + 2) or { return false }
	b3 := img.read_u8(address + 3) or { return false }
	return (b0 == 0x55 && b1 == 0x48 && b2 == 0x89 && b3 == 0xe5) || (b0 == 0xf3 && b1 == 0x0f && b2 == 0x1e && b3 == 0xfa)
}

fn import_name(img &image.Image, target u64, slot u64) string {
	for imp in img.imports {
		if (target != 0 && imp.stub == target) || (slot != 0 && imp.slot == slot) {
			return imp.name.clone()
		}
	}
	for s in img.symbols { if s.address == target && s.kind == .function { return s.name.clone() } }
	return ''
}

fn explore(img &image.Image, entry u64, name &string, source &string, known &map[u64]bool, options &Options) Function {
	mut f := Function{
		address: entry
		name:    if name.len > 0 {
			(*name).clone()
		} else {
			'sub_${entry:x}'
		}
		source:  (*source).clone()
	}
	explore_into(img, entry, known, options, mut f)
	return f
}

// The caller owns the graph; discovery borrows its arenas while filling them.
fn explore_into(img &image.Image, entry u64, known &map[u64]bool, options &Options, mut f Function) {
	mut queue := [entry]
	mut queued := {
		entry: true
	}
	mut decoded := map[u64]int{}
	mut before := map[u64]int{}
	mut leaders := {
		entry: true
	}
	mut successors := map[u64][]u64{}
	mut ends := map[u64]End{}
	mut index := 0
	for index < queue.len {
		address := queue[index]
		index++
		if address in decoded { continue }
		if f.instructions.len >= options.max_instructions {
			f.diagnostics << 'instruction limit reached; unresolved flow remains explicit'
			break
		}
		ins := decode_at(img, address) or {
			f.diagnostics << '0x${address:x}: ${err.msg()}'
			continue
		}
		if ins.length <= 0 || ins.next_address() <= address {
			f.diagnostics << '0x${address:x}: decoder made no progress'
			continue
		}
		decoded[address] = f.instructions.len
		mut next := []u64{}
		mut ending := End.fallthrough
		fallthrough := ins.next_address()
		if ins.flow in [.call, .indirect_call] {
			slot := ins.constant_memory_address() or { u64(0) }
			callee_name := import_name(img, ins.target, slot)
			is_noreturn := (ins.target != 0 && ins.target in options.noreturn_addresses) || (slot != 0 && slot in options.noreturn_addresses)
			f.calls << Call{ caller: entry, address: address, target: ins.target, slot: slot, name: callee_name, indirect: ins.flow == .indirect_call }
			if is_noreturn { ending = .noreturn } else { next << fallthrough }
		} else if ins.flow == .conditional_jump {
			ending = .branch
			if ins.has_target {
				next << ins.target
				leaders[ins.target] = true
			}
			next << fallthrough
			leaders[fallthrough] = true
		} else if ins.flow == .jump {
			ending = .jump
			if ins.has_target {
				if ins.target != entry && ins.target in *known {
					ending = .tail_call
					f.calls << Call{ caller: entry, address: address, target: ins.target, name: import_name(img, ins.target, 0), tail: true }
				} else {
					next << ins.target
					leaders[ins.target] = true
				}
			}
		} else if ins.flow == .indirect_jump {
			slot := ins.constant_memory_address() or { u64(0) }
			callee_name := import_name(img, 0, slot)
			if callee_name.len > 0 {
				ending = .tail_call
				if address == entry {
					f.import_thunk = true
					f.name = callee_name.clone()
					f.source = 'import'
				}
				f.calls << Call{ caller: entry, address: address, slot: slot, name: callee_name, indirect: true, tail: true }
			} else {
				ending = .indirect_jump
				candidates := table_targets(img, &f, &before, &ins)
				if candidates.len > 0 {
					f.diagnostics << '0x${address:x}: ${candidates.len} likely jump-table targets; dynamic fallback retained'
					for target in candidates {
						next << target
						leaders[target] = true
					}
				}
			}
		} else if ins.flow == .ret {
			ending = .ret
		} else if ins.flow in [.trap, .stop] {
			ending = .trap
		} else {
			next << fallthrough
		}
		for operand in ins.operands {
			if operand.kind == .memory && operand.mem.has_absolute {
				f.references << Reference{
					function: entry
					address:  address
					target:   operand.mem.absolute
					kind:     if operand.mem.address_only {
						'address'
					} else if operand.write {
						'write'
					} else {
						'read'
					}
					width:    operand.width
				}
			}
		}
		for target in next {
			if target != entry && target in *known {
				if ending == .fallthrough {
					ending = .tail_call
					f.calls << Call{ caller: entry, address: address, target: target, tail: true }
				}
				continue
			}
			if target !in queued && img.is_executable(target) {
				queue << target
				queued[target] = true
			}
		}
		successors[address] = next
		ends[address] = ending
		f.size += u64(ins.length)
		before[ins.next_address()] = f.instructions.len
		f.instructions << ins
	}
	mut heads := leaders.keys()
	heads.sort()
	mut assigned := map[u64]bool{}
	for head in heads {
		if head !in decoded || head in assigned { continue }
		mut members := []int{}
		mut edges := []Edge{}
		mut address := head
		mut end_address := head
		mut ending := End.invalid
		for (address in decoded && address !in assigned) {
			id := decoded[address]
			assigned[address] = true
			members << id
			end_address = f.instructions[id].next_address()
			ending = ends[address]
			next := successors[address].clone()
			if ending == .fallthrough && next.len == 1 && next[0] !in leaders && next[0] in decoded {
				address = next[0]
				continue
			}
			for j, target in next {
				edges << Edge{
					target: target
					kind:   if ending == .branch {
						if j == 0 { 'taken' } else { 'not-taken' }
					} else if ending == .indirect_jump {
						'table (likely)'
					} else {
						'jump'
					}
				}
			}
			if ending == .fallthrough && (next.len == 0 || next[0] !in decoded) {
				ending = .invalid
			}
			break
		}
		f.blocks << Block{ address: head, end_address: end_address, instructions: members, edges: edges, end: ending }
	}
	mut returns := false
	for i in 0 .. f.blocks.len {
		if f.blocks[i].end in [.ret, .tail_call, .indirect_jump, .invalid] { returns = true }
	}
	f.noreturn = !returns && f.blocks.len > 0
}
