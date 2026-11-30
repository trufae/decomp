// Copyright (c) 2026 Dimitri Fourny and V decomp contributors. MIT license.
// fd-data/scan.rs and fd-pipeline/data.rs provenance and derived-address rules.
module dataindex

import image
import ir
import x86

pub struct Evidence implements IClone {
pub mut:
	addresses     map[u64][]u64
	displacements map[u64][]u64
}

pub fn evidence(img &image.Image, instructions &[]x86.Instruction) Evidence {
	mut result := Evidence{}
	relocatable := img.format != .elf || (img.data.len > 17 && img.data[16] == 3)
	for ins in *instructions {
		mut absolute := !relocatable
		for pointer in img.pointers {
			if pointer.slot >= ins.address && pointer.slot < ins.next_address() {
				absolute = true
				break
			}
		}
		mut addresses := []u64{}
		mut displacements := []u64{}
		for op in ins.operands {
			if !op.visible { continue }
			if op.kind == .memory {
				if op.mem.base in [.rip, .eip] && op.mem.has_absolute {
					addresses << op.mem.absolute
					for pointer in img.pointers {
						if pointer.slot == op.mem.absolute && !pointer.ifunc {
							addresses << pointer.target
							break
						}
					}
				} else {
					if absolute { addresses << u64(op.mem.displacement) }
					if op.mem.displacement != 0 { displacements << u64(op.mem.displacement) }
				}
			} else if op.kind == .imm {
				if absolute && op.width >= 32 { addresses << op.immediate }
				if op.immediate != 0 && (op.width <= 32 || op.is_signed) {
					displacements << op.immediate
				}
			}
		}
		if addresses.len > 0 { result.addresses[ins.address] = addresses.clone() }
		if displacements.len > 0 { result.displacements[ins.address] = displacements.clone() }
	}
	return result
}

fn constant(f &ir.Function, id int) ?u64 {
	if id < 0 || id >= f.insts.len { return none }
	inst := f.insts[id]
	if inst.op != .constant || inst.bits != 64 { return none }
	return inst.imm
}

fn known_data(uses &[]Use, at u64) bool {
	mut lo := 0
	mut hi := uses.len
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if uses[mid].va < at { lo = mid + 1 } else { hi = mid }
	}
	return lo < uses.len && uses[lo].va == at && uses[lo].kinds & ~(call | tail) != 0
}

fn address_value(img &image.Image, f &ir.Function, proof &Evidence, known &[]Use, second bool, id int) ?u64 {
	value := constant(f, id)?
	if value == 0 || !in_image(img, value) { return none }
	provenance := f.insts[id].address
	if !second {
		if value in proof.addresses[provenance] { return value }
		return none
	}
	mut lo := 0
	mut hi := known.len
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if known[mid].va < value { lo = mid + 1 } else { hi = mid }
	}
	for at in [lo - 1, lo] {
		if at < 0 || at >= known.len { continue }
		k := known[at]
		delta := if k.va > value { k.va - value } else { value - k.va }
		if delta <= 64 && k.kinds & ~(call | tail) != 0 { return value }
	}
	for displacement in proof.displacements[provenance] {
		if known_data(known, value - displacement) { return value }
	}
	return none
}

fn scaled(f &ir.Function, id int) bool {
	if id < 0 || id >= f.insts.len { return false }
	mut value := id
	if f.insts[value].op in [.zext, .sext] { value = f.insts[value].a }
	inst := f.insts[value]
	if inst.op == .shl {
		return f.insts[inst.b].op == .constant && f.insts[inst.b].imm >= 1 && f.insts[inst.a].op != .constant
	}
	if inst.op == .mul {
		return (f.insts[inst.b].op == .constant && f.insts[inst.b].imm >= 2 && f.insts[inst.a].op != .constant) || (f.insts[inst.a].op == .constant && f.insts[inst.a].imm >= 2 && f.insts[inst.b].op != .constant)
	}
	return false
}

fn access(img &image.Image, f &ir.Function, id int, kind u8, bits int, mut uses []Use) {
	if value := constant(f, id) {
		if in_image(img, value) { uses << Use{value, kind, width_bit(bits)} }
		return
	}
	if id < 0 || id >= f.insts.len || f.insts[id].op != .add { return }
	inst := f.insts[id]
	for pair in [[inst.a, inst.b]!, [inst.b, inst.a]!] {
		if f.insts[pair[1]].op == .constant { continue }
		if value := constant(f, pair[0]) {
			if value != 0 && in_image(img, value) {
				uses << Use{value, kind | indexed, width_bit(bits)}
				return
			}
		}
	}
}

fn value_use(img &image.Image, f &ir.Function, proof &Evidence, known &[]Use, second bool, id int, kind u8, mut uses []Use) {
	if value := address_value(img, f, proof, known, second, id) { uses << Use{value, kind, 0} }
}

fn call_uses(img &image.Image, f &ir.Function, proof &Evidence, known &[]Use, second bool, site &ir.CallSite, kind u8, mut uses []Use) {
	target := if site.indirect < 0 { site.target } else { constant(f, site.indirect) or { u64(0) } }
	if !second && target != 0 && in_image(img, target) { uses << Use{target, kind, 0} }
	for arg in site.args { value_use(img, f, proof, known, second, arg, argument, mut uses) }
}

pub fn scan_function(img &image.Image, f &ir.Function, proof &Evidence) []Use {
	mut uses := []Use{}
	mut known := []Use{}
	for pass in 0 .. 2 {
		second := pass == 1
		if second {
			known = uses.clone()
			if known.len == 0 { break }
		}
		for block in f.blocks {
			for id in block.instructions {
				inst := f.insts[id]
				match inst.op {
					.nop, .constant {}
					.load {
						if !second { access(img, f, inst.a, read, inst.bits, mut uses) }
					}
					.store {
						if !second { access(img, f, inst.a, write, inst.bits, mut uses) }
						value_use(img, f, proof, &known, second, inst.b, stored, mut uses)
					}
					.call {
						call_uses(img, f, proof, &known, second, &f.calls[int(inst.imm)], call, mut uses)
					}
					.add {
						for pair in [[inst.a, inst.b]!, [inst.b, inst.a]!] {
							kind := if !second && scaled(f, pair[1]) {
								address | indexed
							} else {
								address
							}
							value_use(img, f, proof, &known, second, pair[0], kind, mut uses)
						}
					}
					else {
						for arg in f.value_operands(id) {
							value_use(img, f, proof, &known, second, arg, address, mut uses)
						}
					}
				}
			}
			if block.term.kind == .tail_call && block.term.site >= 0 && block.term.site < f.calls.len {
				call_uses(img, f, proof, &known, second, &f.calls[block.term.site], tail, mut uses)
			} else if block.term.value >= 0 {
				value_use(img, f, proof, &known, second, block.term.value, address, mut uses)
			}
		}
		merge_uses(mut uses)
	}
	return uses
}
