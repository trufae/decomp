// Copyright (c) 2026 Dimitri Fourny and V decomp contributors. MIT license.
// fd-pipeline/facts.rs and classtypes.rs: owned emitter class facts.
module pipeline

import analysis
import ir

// Loader-final immutable slot bytes are required before naming one exact
// virtual target. Static class knowledge alone only names the dispatch member.
fn (s &Session) virtual_target(v &analysis.VirtualCall) u64 {
	if v.exact == 0 || u64(v.slot) > (~u64(0) - v.exact) / 8 { return 0 }
	for table in s.metadata.class_tables {
		if table.address != v.exact || int(v.slot) >= table.len { continue }
		at := table.first_slot + int(v.slot)
		if at < 0 || at >= s.metadata.slots.len { return 0 }
		slot := &s.metadata.slots[at]
		if slot.function == 0 { return 0 }
		actual := s.img.read_constant(v.exact + u64(v.slot) * 8, 64) or { return 0 }
		return if actual == slot.function { actual } else { u64(0) }
	}
	return 0
}

fn (s &Session) virtual_name(address u64) string {
	if address == 0 { return '' }
	if at := s.program.find_address(address) {
		if s.program.functions[at].c_name.len > 0 { return s.program.functions[at].c_name.clone() }
	}
	return 'sub_${address:x}'
}

fn virtual_vptrs(classes &ClassTypes, c int) []ir.PresentedVptr {
	mut result := []ir.PresentedVptr{}
	if c < 0 || c >= classes.classes.len { return result }
	for vptr in classes.classes[c].vptrs {
		if vptr.class_id < 0 || vptr.class_id >= classes.classes.len { continue }
		result << ir.PresentedVptr{ offset: vptr.offset, member: vptr.member.clone(), table: classes.classes[vptr.class_id].vtbl.clone(), slots: classes.classes[vptr.class_id].slots.clone() }
	}
	return result
}

fn (s &Session) fill_virtual_presentation(f &ir.Function, facts &analysis.Facts, prepared &Prepared, mut shown ir.Presentation) {
	classes := s.class_types()
	mut structures := []ir.PresentedStruct{cap: shown.structures.len}
	for index, record in shown.structures {
		mut class_id := -1
		if index < facts.types.views.len {
			tag := facts.types.views[index].tag
			group := prepared.type_table.group(tag)
			class_id = analysis.tag_class(if group != 0 { group } else { tag })
		}
		structures << ir.PresentedStruct{ name: record.name.clone(), size: record.size, fields: record.fields.clone(), external: record.external, vptrs: virtual_vptrs(&classes, class_id) }
	}
	shown.structures = structures
	for call in facts.interface.calls {
		if call.target == 0 { continue }
		c := classes.this_class(&s.metadata, call.target) or { continue }
		key := if call.tail { -1 - call.block } else { call.call }
		shown.vcalls[key] = ir.PresentedVcall{ this_type: classes.tag(c) }
	}
	for v in facts.types.virtual_calls {
		key := if v.call < 0 { -1 - v.block } else { v.call }
		if key >= 0 && (key >= f.insts.len || f.insts[key].op != .call) { continue }
		if key < 0 && (-1 - key < 0 || -1 - key >= f.blocks.len || f.blocks[-1 - key].term.kind != .tail_call) {
			continue
		}
		mut fact := ir.PresentedVcall{ virtual_: true, slot: v.slot, object: v.object, vptr_offset: v.offset }
		s.fill_virtual_fact(&v, &classes, mut fact)
		if previous := shown.vcalls[key] { fact.this_type = previous.this_type.clone() }
		shown.vcalls[key] = fact
	}
}

fn (s &Session) fill_virtual_fact(v &analysis.VirtualCall, classes &ClassTypes, mut fact ir.PresentedVcall) {
	fact.resolved = s.virtual_target(v)
	fact.resolved_name = s.virtual_name(fact.resolved)
	if v.class_id < 0 || v.class_id >= classes.classes.len { return }
	fact.object_type = classes.tag(v.class_id)
	for vptr in classes.classes[v.class_id].vptrs {
		if v.offset == i64(vptr.offset) {
			fact.vptr_member = vptr.member.clone()
			break
		}
	}
	c := classes.table_class(&s.metadata, v.class_id, v.offset) or { return }
	if v.slot >= u32(classes.slot_count(c)) { return }
	fact.table = classes.vtbl(c)
	fact.slot_name = classes.slot_name(c, int(v.slot)) or { '' }
}
