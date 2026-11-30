// fd-classes/rtti.rs: unnamed Itanium runtime clusters and recursive MSVC CHDs.
module metadata

import image

struct ClassRttiVptr {
	kind  int
	value u64
}

struct ClassRttiCluster {
mut:
	count    int
	single   int
	multiple int
}

struct ClassMsvcBaseDescriptor {
	type_info u64
	contained u32
	offset    i32
	virtual   bool
	public    bool
	hierarchy u64
}

struct ClassMsvcHierarchy {
	bases []Base
	more  []RttiPending
}

fn class_rtti_vptr(img &image.Image, address u64) ?ClassRttiVptr {
	for imp in img.imports {
		if imp.slot == address { return ClassRttiVptr{ kind: runtime_kind(&imp.name) } }
	}
	value := img.read_pointer(address)?
	if value < 16 { return none }
	for sym in img.symbols {
		if sym.address == value - 16 || (sym.address < value - 16 && value - 16 - sym.address < sym.size) {
			if sym.name.starts_with('_ZTV') {
				return ClassRttiVptr{ kind: runtime_kind(&sym.name) }
			}
		}
	}
	if !read_only(img, value) { return none }
	return ClassRttiVptr{ value: value }
}

fn class_looks_like_type(img &image.Image, address u64, vptrs &map[u64]bool) bool {
	ptr := class_rtti_vptr(img, address) or { return false }
	if ptr.kind == 0 && (ptr.value == 0 || ptr.value !in vptrs) { return false }
	if _ := itanium_type_name(img, address) { return true }
	return false
}

fn class_itanium_bases(img &image.Image, address u64, kind int, vptrs &map[u64]bool) ?[]Base {
	bases := itanium_bases(img, address, kind)?
	for b in bases { if !class_looks_like_type(img, b.type_info, vptrs) { return none } }
	return bases
}

fn class_recover_itanium(img &image.Image, mut index Index) {
	mut pending := []u64{}
	mut vptrs := map[u64]bool{}
	for table in index.vtables {
		if table.type_info == 0 || table.source == 'msvc_rtti' { continue }
		pending << table.type_info
		if ptr := class_rtti_vptr(img, table.type_info) {
			if ptr.value != 0 { vptrs[ptr.value] = true }
		}
	}
	mut all := []u64{}
	mut seen := map[u64]bool{}
	for pending.len > 0 && all.len < 1048576 {
		address := pending.pop()
		if address in seen { continue }
		seen[address] = true
		all << address
		for kind in [2, 3] {
			if bases := class_itanium_bases(img, address, kind, &vptrs) {
				for b in bases { if b.type_info !in seen { pending << b.type_info } }
			}
		}
	}
	all.sort()
	mut clusters := map[u64]ClassRttiCluster{}
	for address in all {
		ptr := class_rtti_vptr(img, address) or { continue }
		if ptr.value == 0 { continue }
		if ptr.value !in clusters { clusters[ptr.value] = ClassRttiCluster{} }
		clusters[ptr.value].count++
		if _ := class_itanium_bases(img, address, 2, &vptrs) { clusters[ptr.value].single++ }
		if _ := class_itanium_bases(img, address, 3, &vptrs) { clusters[ptr.value].multiple++ }
	}
	mut by_type := map[u64]int{}
	for c, ty in index.classes { if ty.type_info != 0 { by_type[ty.type_info] = c } }
	for address in all {
		name_pointer := img.read_pointer(address + 8) or {
			index.class_stats.rtti_rejected++
			continue
		}
		raw := img.string_at(name_pointer, 16384) or {
			index.class_stats.rtti_rejected++
			continue
		}
		name := rtti_name(&raw) or {
			index.class_stats.rtti_rejected++
			continue
		}
		mut kind := 0
		if ptr := class_rtti_vptr(img, address) {
			kind = ptr.kind
			if ptr.value != 0 {
				cluster := clusters[ptr.value]
				kind = if 2 * cluster.single > cluster.count && cluster.single >= cluster.multiple {
					2
				} else if 2 * cluster.multiple > cluster.count {
					3
				} else if cluster.single == 0 && cluster.multiple == 0 {
					1
				} else {
					0
				}
			}
		}
		mut bases := []Base{}
		mut hierarchy := 'unknown'
		if parsed := class_itanium_bases(img, address, kind, &vptrs) {
			bases = parsed.clone()
			hierarchy = 'rtti'
		} else {
			index.class_stats.rtti_rejected++
		}
		if c := by_type[address] {
			index.classes[c].bases = bases
			index.classes[c].hierarchy = hierarchy
		} else {
			by_type[address] = index.classes.len
			index.classes << Class{ name: name.clone(), ident: identifier(&name), raw: raw.clone(), type_info: address, bases: bases, source: 'itanium_rtti', status: 'rtti', hierarchy: hierarchy }
		}
	}
}

fn class_msvc_hierarchy(img &image.Image, address u64, type_info u64) ?ClassMsvcHierarchy {
	if address == 0 || address > ~u64(0) - 16 || img.read_u32(address)? != 0 { return none }
	count := img.read_u32(address + 8)?
	if count == 0 || count > 4096 { return none }
	array := msvc_rva(img, address + 12)?
	if array > ~u64(0) - u64(count) * 4 { return none }
	mut descriptors := []ClassMsvcBaseDescriptor{cap: int(count)}
	for i in u32(0) .. count {
		entry := msvc_rva(img, array + u64(i) * 4)?
		if entry > ~u64(0) - 28 { return none }
		type_ := msvc_rva(img, entry)?
		_ = msvc_type_name(img, type_)?
		attributes := img.read_u32(entry + 20)?
		hierarchy := if attributes & 0x40 != 0 {
			msvc_rva(img, entry + 24) or { 0 }
		} else {
			u64(0)
		}
		descriptors << ClassMsvcBaseDescriptor{ type_info: type_, contained: img.read_u32(entry + 4)?, offset: i32(img.read_u32(entry + 8)?), virtual: i32(img.read_u32(entry + 12)?) >= 0, public: attributes & 4 == 0, hierarchy: hierarchy }
	}
	if descriptors[0].type_info != type_info || descriptors[0].contained != count - 1 {
		return none
	}
	mut bases := []Base{}
	mut more := []RttiPending{}
	mut i := 1
	for i < descriptors.len {
		e := descriptors[i]
		if e.type_info == type_info || u64(e.contained) >= u64(descriptors.len - i) { return none }
		name := msvc_type_name(img, e.type_info)?
		bases << Base{ type_info: e.type_info, name: name, offset: i64(e.offset), offset_known: !e.virtual, is_virtual: e.virtual, public: e.public, status: 'rtti' }
		more << RttiPending{ address: e.type_info, hierarchy: e.hierarchy, msvc: true }
		i += 1 + int(e.contained)
	}
	return ClassMsvcHierarchy{bases, more}
}

fn class_recover_msvc(img &image.Image, mut index Index) {
	mut hierarchy_of := map[u64]u64{}
	mut work := []u64{}
	for t in index.vtables {
		if t.locator == 0 { continue }
		if col := msvc_locator(img, t.locator) {
			if col.type_info !in hierarchy_of { hierarchy_of[col.type_info] = col.hierarchy }
			work << col.type_info
		}
	}
	mut done := map[u64]bool{}
	mut pending := map[u64]bool{}
	mut by_type := map[u64]int{}
	for c, ty in index.classes { if ty.type_info != 0 { by_type[ty.type_info] = c } }
	for work.len > 0 && done.len < 1048576 {
		type_ := work.pop()
		if type_ in done { continue }
		if type_ !in hierarchy_of {
			if pending.len < 1048576 { pending[type_] = true }
			continue
		}
		name := msvc_type_name(img, type_) or { continue }
		raw := img.string_at(type_ + 16, 4096) or { continue }
		done[type_] = true
		pending.delete(type_)
		mut bases := []Base{}
		mut status := 'unknown'
		if parsed := class_msvc_hierarchy(img, hierarchy_of[type_], type_) {
			bases = parsed.bases.clone()
			status = 'rtti'
			for next in parsed.more {
				if next.hierarchy != 0 && next.address !in hierarchy_of {
					hierarchy_of[next.address] = next.hierarchy
				}
				work << next.address
			}
			keys := pending.keys()
			for address in keys {
				if address in hierarchy_of {
					work << address
					pending.delete(address)
				}
			}
		} else {
			index.class_stats.rtti_rejected++
		}
		if c := by_type[type_] {
			index.classes[c].bases = bases
			index.classes[c].hierarchy = status
		} else {
			by_type[type_] = index.classes.len
			index.classes << Class{ name: name.clone(), ident: identifier(&name), raw: raw.clone(), type_info: type_, bases: bases, source: 'msvc_rtti', status: 'rtti', hierarchy: status }
		}
	}
	for type_, _ in pending {
		if type_ in by_type { continue }
		name := msvc_type_name(img, type_) or { continue }
		raw := img.string_at(type_ + 16, 4096) or { continue }
		index.classes << Class{ name: name.clone(), ident: identifier(&name), raw: raw.clone(), type_info: type_, source: 'msvc_rtti', status: 'rtti', hierarchy: 'unknown' }
	}
}
