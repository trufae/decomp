// Copyright (c) 2026 Dimitri Fourny and V decomp contributors. MIT license.
// fd-pipeline/classtypes.rs: immutable C names shared by declarations/presentation.
module pipeline

import discover
import metadata
import project

pub struct ClassOverlay implements IClone {
pub:
	offset   u32
	class_id int
	name     string
}

pub struct ClassVptr implements IClone {
pub:
	offset   u32
	member   string
	class_id int
	slots    int
}

pub struct ClassUserField implements IClone {
pub:
	class_id   int
	offset     u32
	bits       int
	name       string
	float_name string
	path       string
}

pub struct ClassType implements IClone {
pub mut:
	tag             string
	vtbl            string
	primary         int = -1
	polymorphic     bool
	slots           []string
	slot_base       int = -1
	inherited_slots int
	overlays        []ClassOverlay
	vptrs           []ClassVptr
}

pub struct ClassTypes implements IClone {
pub mut:
	classes     []ClassType
	itanium     bool = true
	type_infos  map[u64]int
	user_fields []ClassUserField
}

pub struct ClassLayoutStats {
pub mut:
	classes        u64
	fields         u64
	moved          u64
	copied         u64
	beyond_size    u64
	pointer_fields u64
}

pub struct TypeDeclarationStats {
pub mut:
	structures        u64
	fields            u64
	aliases           u64
	identical_layouts u64
	project_records   u64
}

pub struct TypeDeclarations implements IClone {
pub mut:
	text         string
	class_stats  ClassLayoutStats
	struct_stats TypeDeclarationStats
	warnings     []string
}

pub fn build_class_types(model &metadata.Index, program &discover.Program, user_types &project.TypeLibrary) ClassTypes {
	mut result := ClassTypes{}
	fill_class_types(model, program, user_types, mut result)
	return result
}

fn fill_class_types(model &metadata.Index, program &discover.Program, user_types &project.TypeLibrary, mut result ClassTypes) {
	n := model.classes.len
	result.classes = []ClassType{len: n}
	mut used := map[string]bool{}
	for record in user_types.records { used[record.name.replace('::', '__')] = true }
	for c, class in model.classes {
		if class.raw.starts_with('.?A') { result.itanium = false }
		mut name := class.ident.clone()
		if name.len == 0 { name = 'class_${c}' }
		if name in used || name.starts_with('s_') { name += '_class' }
		if name in used { name += '_${c}' }
		used[name.clone()] = true
		result.classes[c].tag = name.clone()
		result.classes[c].vtbl = '${name}_vtbl'
		for base in class.bases {
			if base.class >= 0 && base.class < n && !base.is_virtual && base.offset_known && base.offset == 0 {
				result.classes[c].primary = base.class
				break
			}
		}
		for table in model.class_tables {
			if table.class == c {
				result.classes[c].polymorphic = true
				break
			}
		}
		if class.type_info != 0 && class.type_info !in result.type_infos {
			result.type_infos[class.type_info] = c
		}
	}
	for c in 0 .. n {
		base := result.classes[c].primary
		if base >= 0 { result.classes[base].polymorphic = true }
	}
	mut slots_done := []bool{len: n}
	mut overlays_done := []bool{len: n}
	for c in 0 .. n { class_name_slots(model, program, c, 0, mut slots_done, mut result) }
	for c in 0 .. n { class_find_overlays(model, c, 0, mut overlays_done, mut result) }
	for c in 0 .. n {
		mut vptrs := []ClassVptr{}
		if result.classes[c].polymorphic {
			vptrs << ClassVptr{ offset: 0, member: 'vt', class_id: c, slots: result.classes[c].slots.len }
		}
		class_nested_vptrs(&result, c, 0, '', 0, mut vptrs)
		result.classes[c].vptrs = vptrs
	}
	class_user_fields(model, user_types, mut result)
}

fn class_name_slots(model &metadata.Index, program &discover.Program, c int, depth int, mut done []bool, mut types ClassTypes) {
	if c < 0 || c >= done.len || done[c] || depth > 64 { return }
	done[c] = true
	table_index := model.class_table(c, 0) or { return }
	table := &model.class_tables[table_index]
	mut names := []string{}
	base := types.classes[c].primary
	if base >= 0 {
		class_name_slots(model, program, base, depth + 1, mut done, mut types)
		count := types.classes[base].slots.len
		if count > 0 && count <= table.len {
			types.classes[c].slot_base = base
			types.classes[c].inherited_slots = count
			names << types.classes[base].slots.clone()
		}
	}
	for k in names.len .. table.len {
		at := table.first_slot + k
		if at < 0 || at >= model.slots.len { break }
		slot := &model.slots[at]
		mut name := 'vf${k}'
		if slot.kind == .destructor {
			name += '_dtor'
		} else if slot.kind == .deleting_destructor {
			name += '_deleting_dtor'
		} else if slot.kind != .pure {
			address := if slot.kind == .thunk { slot.target } else { slot.function }
			if function_index := program.function_at(address) {
				function := &program.functions[function_index]
				if function.source !in ['vtable', 'class'] && !function.source.starts_with('class:') && function.short_name.len > 0 {
					last := class_last_component(&function.short_name)
					if last.len > 0 { name += '_' + class_member_identifier(&last) }
				}
			}
		}
		names << name
	}
	types.classes[c].slots = names
}

fn class_find_overlays(model &metadata.Index, c int, depth int, mut done []bool, mut types ClassTypes) {
	if c < 0 || c >= done.len || done[c] || depth > 64 { return }
	done[c] = true
	mut overlays := []ClassOverlay{}
	primary := types.classes[c].primary
	if primary >= 0 {
		class_find_overlays(model, primary, depth + 1, mut done, mut types)
		overlays << types.classes[primary].overlays.clone()
	}
	for base in model.classes[c].bases {
		if base.class < 0 || base.class >= model.classes.len || base.is_virtual || !base.offset_known || base.offset <= 0 || u64(base.offset) > 0xffffffff {
			continue
		}
		mut exists := false
		for overlay in overlays { if overlay.offset == u32(base.offset) { exists = true } }
		if !exists { overlays << ClassOverlay{ offset: u32(base.offset), class_id: base.class } }
	}
	overlays.sort(a.offset < b.offset)
	mut named := []ClassOverlay{}
	for overlay in overlays {
		mut count := 0
		for other in overlays { if other.class_id == overlay.class_id { count++ } }
		tag := types.classes[overlay.class_id].tag.clone()
		name := '${tag}_base' + if count > 1 { '_${overlay.offset:x}' } else { '' }
		named << ClassOverlay{ offset: overlay.offset, class_id: overlay.class_id, name: name }
	}
	types.classes[c].overlays = named
}

fn class_nested_vptrs(types &ClassTypes, c int, base u32, path string, depth int, mut out []ClassVptr) {
	if depth > 4 || c < 0 || c >= types.classes.len { return }
	for overlay in types.classes[c].overlays {
		if overlay.offset > 0xffffffff - base { continue }
		offset := base + overlay.offset
		member := path + overlay.name + '.'
		if types.is_polymorphic(overlay.class_id) {
			out << ClassVptr{ offset: offset, member: member + 'vt', class_id: overlay.class_id, slots: types.slot_count(overlay.class_id) }
		}
		class_nested_vptrs(types, overlay.class_id, offset, member, depth + 1, mut out)
	}
}

fn class_last_component(name &string) string {
	mut depth := 0
	mut start := 0
	for i in 0 .. name.len {
		b := (*name)[i]
		if b in [`<`, `(`] {
			depth++
		} else if b in [`>`, `)`] {
			depth--
		} else if b == `:` && depth == 0 && i + 1 < name.len && (*name)[i + 1] == `:` {
			start = i + 2
		}
	}
	tail := name[start..]
	return tail.all_before('<')
}

fn class_member_identifier(name &string) string {
	if name.starts_with('~') { return 'dtor' }
	mut bytes := []u8{}
	if name.starts_with('operator') {
		bytes << 'operator'.bytes()
		if name.len > 8 { bytes << `_` }
		for i in 8 .. name.len {
			b := (*name)[i]
			bytes << if b.is_alnum() { b } else { u8(`_`) }
		}
	} else {
		for b in *name { bytes << if b.is_alnum() || b == `_` { b } else { u8(`_`) } }
	}
	return bytes.bytestr()
}

fn class_user_fields(model &metadata.Index, user_types &project.TypeLibrary, mut types ClassTypes) {
	mut own := []ClassUserField{}
	mut has_own := []bool{len: model.classes.len}
	for c, class in model.classes {
		for record_id, record in user_types.records {
			if record.name != class.name && record.name != class.ident && record.name != types.classes[c].tag && record.name.replace('::', '__') != class.ident {
				continue
			}
			has_own[c] = true
			leaves := user_types.leaves(record_id)
			mut names := map[string]bool{}
			for leaf in leaves { names[class_member_identifier(&leaf.path)] = true }
			mut used := map[string]bool{}
			mut keys := map[u64]bool{}
			for leaf in leaves {
				if leaf.offset > 0xffffffff || leaf.path.len >= 512 || leaf.bits !in [
					8,
					16,
					32,
					64,
					128,
				] {
					continue
				}
				key := (leaf.offset << 16) | u64(leaf.bits)
				if key in keys { continue }
				keys[key] = true
				mut name := class_member_identifier(&leaf.path)
				if name.len == 0 || name in used { name += '_${leaf.offset:x}_${leaf.bits}' }
				used[name.clone()] = true
				is_float := leaf.kind == .floating && leaf.bits in [32, 64]
				mut integer := name.clone()
				if is_float {
					integer += '_bits'
					if integer in names || integer in used {
						integer += '_${leaf.offset:x}_${leaf.bits}'
					}
					used[integer.clone()] = true
				}
				own << ClassUserField{
					class_id:   c
					offset:     u32(leaf.offset)
					bits:       leaf.bits
					name:       integer
					float_name: if is_float {
						name.clone()
					} else {
						''
					}
					path:       leaf.path.clone()
				}
			}
			break
		}
	}
	mut derived := []ClassUserField{}
	for field in own {
		mut base := types.classes[field.class_id].primary
		for _ in 0 .. 64 {
			if base < 0 || base >= has_own.len || has_own[base] { break }
			derived << ClassUserField{ class_id: base, offset: field.offset, bits: field.bits, name: field.name.clone(), float_name: field.float_name.clone(), path: field.path.clone() }
			base = types.classes[base].primary
		}
	}
	derived.sort_with_compare(class_user_field_compare)
	mut at := 0
	for at < derived.len {
		mut end := at + 1
		mut agrees := true
		for end < derived.len && derived[at].class_id == derived[end].class_id && derived[at].offset == derived[end].offset && derived[at].bits == derived[end].bits {
			if derived[end].name != derived[at].name || derived[end].float_name != derived[at].float_name {
				agrees = false
			}
			end++
		}
		if agrees { own << derived[at].clone() }
		at = end
	}
	own.sort_with_compare(class_user_field_compare)
	types.user_fields = own
}

fn class_user_field_compare(a &ClassUserField, b &ClassUserField) int {
	if a.class_id != b.class_id { return if a.class_id < b.class_id { -1 } else { 1 } }
	if a.offset != b.offset { return if a.offset < b.offset { -1 } else { 1 } }
	return if a.bits < b.bits {
		-1
	} else if a.bits > b.bits {
		1
	} else {
		0
	}
}

pub fn (types &ClassTypes) tag(c int) string {
	return if c >= 0 && c < types.classes.len { types.classes[c].tag.clone() } else { '' }
}

pub fn (types &ClassTypes) vtbl(c int) string {
	return if c >= 0 && c < types.classes.len { types.classes[c].vtbl.clone() } else { '' }
}

pub fn (types &ClassTypes) slot_name(c int, slot int) ?string {
	if c < 0 || c >= types.classes.len || slot < 0 || slot >= types.classes[c].slots.len {
		return none
	}
	return types.classes[c].slots[slot].clone()
}

pub fn (types &ClassTypes) slot_count(c int) int {
	return if c >= 0 && c < types.classes.len { types.classes[c].slots.len } else { 0 }
}

pub fn (types &ClassTypes) primary_base(c int) ?int {
	if c < 0 || c >= types.classes.len || types.classes[c].primary < 0 { return none }
	return types.classes[c].primary
}

pub fn (types &ClassTypes) is_polymorphic(c int) bool {
	return c >= 0 && c < types.classes.len && types.classes[c].polymorphic
}

pub fn (types &ClassTypes) vptrs(c int) []ClassVptr {
	return if c >= 0 && c < types.classes.len {
		types.classes[c].vptrs.clone()
	} else {
		[]ClassVptr{}
	}
}

pub fn (types &ClassTypes) overlays(c int) []ClassOverlay {
	return if c >= 0 && c < types.classes.len {
		types.classes[c].overlays.clone()
	} else {
		[]ClassOverlay{}
	}
}

pub fn (types &ClassTypes) overlaps_vptr(c int, offset u32, bits int) bool {
	if c < 0 || c >= types.classes.len { return false }
	end := u64(offset) + u64(bits / 8)
	for vptr in types.classes[c].vptrs {
		if u64(vptr.offset) < end && u64(offset) < u64(vptr.offset) + 8 { return true }
	}
	return false
}

pub fn (types &ClassTypes) is_primary_ancestor(base int, derived int) bool {
	mut at := derived
	for _ in 0 .. 64 {
		if at == base { return true }
		if at < 0 || at >= types.classes.len { return false }
		at = types.classes[at].primary
	}
	return false
}

pub fn (types &ClassTypes) user_field(c int, offset u32, bits int) ?ClassUserField {
	mut at := c
	for _ in 0 .. 64 {
		if at < 0 || at >= types.classes.len { return none }
		for field in types.user_fields {
			if field.class_id == at && field.offset == offset && field.bits == bits {
				return field.clone()
			}
		}
		at = types.classes[at].primary
	}
	return none
}

pub fn class_subobject(model &metadata.Index, c int, offset i64) ?int {
	mut at := c
	mut rest := offset
	for _ in 0 .. 64 {
		if at < 0 || at >= model.classes.len { return none }
		if rest == 0 {
			if at != c { return at }
			return none
		}
		mut next := -1
		mut best := i64(-1)
		for base in model.classes[at].bases {
			if base.class >= 0 && !base.is_virtual && base.offset_known && base.offset >= 0 && base.offset <= rest && base.offset > best {
				next = base.class
				best = base.offset
			}
		}
		if next < 0 { return none }
		at = next
		rest -= best
	}
	return none
}

pub fn (types &ClassTypes) table_class(model &metadata.Index, c int, offset i64) ?int {
	if c < 0 || c >= types.classes.len { return none }
	if offset == 0 { return c }
	return class_subobject(model, c, offset)
}

pub fn (types &ClassTypes) this_class(model &metadata.Index, address u64) ?int {
	mut candidates := []int{cap: 8}
	for role in model.roles {
		if role.function != address { continue }
		mut c := role.class
		if role.kind == .structor {
			if role.structor < 0 || role.structor >= model.structors.len { return none }
			c = model.structors[role.structor].class
		} else {
			if role.table < 0 || role.table >= model.class_tables.len { return none }
			table := &model.class_tables[role.table]
			at := table.first_slot + role.slot
			if role.slot < 0 || role.slot >= table.len || at < 0 || at >= model.slots.len {
				return none
			}
			slot := &model.slots[at]
			if table.offset == 0 {
				if slot.kind == .pure { continue }
				c = if slot.owner >= 0 { slot.owner } else { role.class }
			} else {
				c = class_subobject(model, role.class, table.offset) or { return none }
			}
		}
		if c !in candidates {
			if candidates.len == 8 { return none }
			candidates << c
		}
	}
	for base in candidates {
		mut agrees := true
		for c in candidates { if !types.is_primary_ancestor(base, c) { agrees = false } }
		if agrees { return base }
	}
	return none
}

pub fn (types &ClassTypes) is_structor(model &metadata.Index, address u64) bool {
	for role in model.roles {
		if role.function == address && role.kind == .structor { return true }
	}
	return false
}

pub fn (s &Session) class_types() ClassTypes {
	return build_class_types(&s.metadata, &s.program, &s.types)
}
