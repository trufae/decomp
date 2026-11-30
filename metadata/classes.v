// RTTI/vtable indexing translated from fd-classes. These facts only supply
// presentation names; they never change instruction semantics or call effects.
module metadata

import image

pub struct Base implements IClone {
pub:
	class        int = -1
	evidence     u8
	type_info    u64
	name         string
	offset       i64
	offset_known bool
	is_virtual   bool
	public       bool
	status       string
}

pub struct Class implements IClone {
pub mut:
	name        string
	ident       string
	raw         string
	type_info   u64
	size        u64
	bases       []Base
	vtables     []u64
	source      string
	status      string
	hierarchy   string
	is_abstract bool
	derived     []int
}

pub struct VTable implements IClone {
pub mut:
	address    u64
	type_info  u64
	class_name string
	offset     i64
	methods    []u64
	source     string
	status     string
	locator    u64
	primary    u64
	from_code  bool
}

pub struct FunctionName implements IClone {
pub:
	address u64
	raw     string
	name    string
	full    string
	source  string
	status  string
}

pub struct Index implements IClone {
pub mut:
	classes          []Class
	vtables          []VTable
	names            []FunctionName
	warnings         []string
	class_tables     []ClassTable
	slots            []ClassSlot
	structors        []Structor
	roles            []ClassRole
	table_references []TableReference
	allocators       []u64
	class_stats      ClassStats
}

struct Locator {
	address   u64
	offset    u32
	type_info u64
	hierarchy u64
}

struct RttiPending {
	address   u64
	hierarchy u64
	msvc      bool
}

pub fn analyze(img &image.Image) Index {
	mut index := Index{}
	mut known_names := map[u64]bool{}
	mut table_symbols := map[u64]string{}
	mut runtime_vptrs := map[u64]int{}
	mut runtime_slots := map[u64]int{}
	for symbol in img.symbols {
		if symbol.kind == .function && symbol.name.len > 0 && symbol.address !in known_names {
			name := demangle_for(&symbol.name, img.format)
			index.names << FunctionName{ address: symbol.address, raw: symbol.name.clone(), name: name.ident.clone(), full: name.full.clone(), source: 'symbol', status: 'symbol' }
			known_names[symbol.address] = true
		}
		if symbol.name.starts_with('_ZTV') && symbol.name.len > 4 {
			raw := symbol.name[4..].clone()
			if class := rtti_name(&raw) { table_symbols[symbol.address + 16] = class }
		}
		kind := runtime_kind(&symbol.name)
		if kind != 0 { runtime_vptrs[symbol.address + 16] = kind }
	}
	for imp in img.imports {
		kind := runtime_kind(&imp.name)
		if kind != 0 { runtime_slots[imp.slot] = kind }
		if imp.stub != 0 && imp.stub !in known_names {
			name := demangle_for(&imp.name, img.format)
			index.names << FunctionName{ address: imp.stub, raw: imp.name.clone(), name: name.ident.clone(), full: name.full.clone(), source: 'import', status: 'symbol' }
			known_names[imp.stub] = true
		}
	}
	mut roots := []RttiPending{}
	mut found_tables := map[u64]bool{}
	// A class requires RTTI or an explicit vtable symbol. Unexplained pointer
	// runs are retained separately with "likely" status, never made classes.
	for mapping in img.mappings {
		if !mapping.readable || mapping.executable || mapping.writable || mapping.file_size < 8 {
			continue
		}
		limit := min64(mapping.file_size, u64(img.data.len))
		mut delta := (u64(0) - mapping.va) & 7
		for delta < limit && limit - delta >= 8 {
			address := mapping.va + delta
			if address in found_tables {
				delta += 8
				continue
			}
			first := img.read_pointer(address) or {
				delta += 8
				continue
			}
			if !img.is_executable(first) {
				delta += 8
				continue
			}
			mut type_info := u64(0)
			mut class_name := ''
			mut source := 'pointer_run'
			mut status := 'likely'
			mut offset := i64(0)
			mut locator_va := u64(0)
			if address >= 8 {
				if col := img.read_pointer(address - 8) {
					if locator := msvc_locator(img, col) {
						if name := msvc_type_name(img, locator.type_info) {
							type_info = locator.type_info
							class_name = name
							source = 'msvc_rtti'
							status = 'rtti'
							offset = i64(locator.offset)
							locator_va = col
							roots << RttiPending{ address: type_info, hierarchy: locator.hierarchy, msvc: true }
						}
					}
				}
			}
			if type_info == 0 && address >= 16 {
				top := i64(img.read_u64(address - 16) or { ~u64(0) })
				ti := img.read_pointer(address - 8) or { 0 }
				if top <= 0 && top >= -0x100000000 && ti != 0 {
					if name := itanium_type_name(img, ti) {
						type_info = ti
						class_name = name
						source = 'itanium_rtti'
						status = 'rtti'
						offset = -top
						roots << RttiPending{ address: ti }
					}
				}
			}
			if class_name.len == 0 && address in table_symbols {
				class_name = table_symbols[address].clone()
				source = 'symbol'
				status = 'symbol'
			}
			methods := vtable_methods(img, address, limit - delta, status != 'likely')
			if methods.len == 0 || (status == 'likely' && methods.len < 2) {
				delta += 8
				continue
			}
			found_tables[address] = true
			length := methods.len
			index.vtables << VTable{ address: address, type_info: type_info, class_name: class_name, offset: offset, methods: methods, source: source, status: status, locator: locator_va }
			delta += u64(length) * 8
		}
	}
	index.vtables.sort(a.address < b.address)
	mut visited := map[u64]bool{}
	mut root_index := 0
	for root_index < roots.len && visited.len < 1048576 {
		root := roots[root_index]
		root_index++
		if root.address in visited { continue }
		visited[root.address] = true
		mut bases := []Base{}
		mut raw := ''
		mut name := ''
		mut hierarchy := 'unknown'
		if root.msvc {
			raw = img.string_at(root.address + 16, 4096) or { continue }
			name = rtti_name(&raw) or { continue }
			if parsed := msvc_bases(img, root.address, root.hierarchy) {
				bases = parsed.clone()
				hierarchy = 'rtti'
			}
		} else {
			np := img.read_pointer(root.address + 8) or { continue }
			raw = img.string_at(np, 16384) or { continue }
			name = rtti_name(&raw) or { continue }
			kind := if root.address in runtime_slots {
				runtime_slots[root.address]
			} else {
				vptr := img.read_pointer(root.address) or { 0 }
				runtime_vptrs[vptr]
			}
			if parsed := itanium_bases(img, root.address, kind) {
				bases = parsed.clone()
				hierarchy = 'rtti'
			}
		}
		for base in bases {
			if base.type_info != root.address {
				roots << RttiPending{ address: base.type_info, msvc: root.msvc }
			}
		}
		mut tables := []u64{}
		for table in index.vtables {
			if table.type_info == root.address { tables << table.address }
		}
		index.classes << Class{
			name:      name.clone()
			ident:     identifier(&name)
			raw:       raw
			type_info: root.address
			bases:     bases
			vtables:   tables
			source:    if root.msvc {
				'msvc_rtti'
			} else {
				'itanium_rtti'
			}
			status:    'rtti'
			hierarchy: hierarchy
		}
	}
	// Explicit _ZTV symbols can still name a class built without RTTI.
	for table in index.vtables {
		if table.type_info == 0 && table.source == 'symbol' {
			index.classes << Class{ name: table.class_name.clone(), ident: identifier(&table.class_name), vtables: [table.address], source: 'symbol', status: 'symbol', hierarchy: 'unknown' }
		}
	}
	// A slot name is useful only when every table containing that method agrees
	// on its class and position. Folded/inherited ambiguities keep sub_<address>.
	mut candidates := map[u64]string{}
	mut ambiguous := map[u64]bool{}
	for table in index.vtables {
		if table.class_name.len == 0 { continue }
		for slot, method in table.methods {
			if method == 0 || method in known_names { continue }
			name := '${table.class_name}::vf${slot}'
			if method in candidates && candidates[method] != name {
				ambiguous[method] = true
			} else {
				candidates[method] = name
			}
		}
	}
	for address, name in candidates {
		if address in ambiguous { continue }
		index.names << FunctionName{ address: address, name: identifier(&name), full: name.clone(), source: 'vtable', status: 'likely' }
	}
	index.names.sort(a.address < b.address)
	index.classes.sort(a.type_info < b.type_info)
	return index
}

fn min64(a u64, b u64) u64 { return if a < b { a } else { b } }

fn runtime_kind(name &string) int {
	if name.contains('__vmi_class_type_info') { return 3 }
	if name.contains('__si_class_type_info') { return 2 }
	if name.contains('__class_type_info') { return 1 }
	return 0
}

fn read_only(img &image.Image, address u64) bool {
	m := img.mapping_at(address) or { return false }
	return m.readable && !m.writable
}

fn itanium_type_name(img &image.Image, ti u64) ?string {
	if ti > ~u64(0) - 16 || !read_only(img, ti) { return none }
	name_pointer := img.read_pointer(ti + 8)?
	if !read_only(img, name_pointer) { return none }
	raw := img.string_at(name_pointer, 16384)?
	if raw.len == 0 { return none }
	return rtti_name(&raw)
}

fn itanium_bases(img &image.Image, ti u64, kind int) ?[]Base {
	if kind == 1 { return []Base{} }
	if kind == 2 {
		ti_base := img.read_pointer(ti + 16)?
		name := itanium_type_name(img, ti_base)?
		if ti_base == ti { return none }
		return [Base{ type_info: ti_base, name: name, offset_known: true, public: true, status: 'rtti' }]
	}
	if kind != 3 { return none }
	flags := img.read_u32(ti + 16)?
	count := img.read_u32(ti + 20)?
	if flags > 0x13 || count == 0 || count > 4096 || ti > ~u64(0) - 24 - u64(count) * 16 {
		return none
	}
	mut bases := []Base{}
	for i in u32(0) .. count {
		p := ti + 24 + u64(i) * 16
		ti_base := img.read_pointer(p)?
		offset_flags := i64(img.read_u64(p + 8)?)
		if offset_flags & 0xfc != 0 || ti_base == ti { return none }
		name := itanium_type_name(img, ti_base)?
		virtual := offset_flags & 1 != 0
		bases << Base{ type_info: ti_base, name: name, offset: offset_flags >> 8, offset_known: !virtual, is_virtual: virtual, public: offset_flags & 2 != 0, status: 'rtti' }
	}
	return bases
}

fn msvc_rva(img &image.Image, address u64) ?u64 {
	rva := u64(img.read_u32(address)?)
	if rva == 0 || rva > ~u64(0) - img.image_base { return none }
	return img.image_base + rva
}

fn msvc_type_name(img &image.Image, ti u64) ?string {
	if ti > ~u64(0) - 16 { return none }
	raw := img.string_at(ti + 16, 4096)?
	if !raw.starts_with('.?AV') && !raw.starts_with('.?AU') { return none }
	if raw.bytes().any(it < 33 || it > 126) { return none }
	return rtti_name(&raw)
}

fn msvc_locator(img &image.Image, address u64) ?Locator {
	if address > ~u64(0) - 24 || img.read_u32(address)? != 1 { return none }
	if msvc_rva(img, address + 20)? != address { return none }
	ti := msvc_rva(img, address + 12)?
	_ = msvc_type_name(img, ti)?
	return Locator{ address: address, offset: img.read_u32(address + 4)?, type_info: ti, hierarchy: msvc_rva(img, address + 16)? }
}

fn msvc_bases(img &image.Image, ti u64, hierarchy u64) ?[]Base {
	if hierarchy == 0 || hierarchy > ~u64(0) - 16 || img.read_u32(hierarchy)? != 0 { return none }
	count := img.read_u32(hierarchy + 8)?
	if count == 0 || count > 4096 { return none }
	array := msvc_rva(img, hierarchy + 12)?
	if array > ~u64(0) - u64(count) * 4 { return none }
	own := msvc_rva(img, array)?
	if own > ~u64(0) - 24 || msvc_rva(img, own)? != ti || img.read_u32(own + 4)? != count - 1 {
		return none
	}
	mut bases := []Base{}
	mut i := u32(1)
	for i < count {
		entry := msvc_rva(img, array + u64(i) * 4)?
		if entry > ~u64(0) - 28 { return none }
		base := msvc_rva(img, entry)?
		if base == ti { return none }
		contained := img.read_u32(entry + 4)?
		if contained >= count - i { return none }
		mdisp := i32(img.read_u32(entry + 8)?)
		pdisp := i32(img.read_u32(entry + 12)?)
		attributes := img.read_u32(entry + 20)?
		name := msvc_type_name(img, base)?
		bases << Base{ type_info: base, name: name, offset: i64(mdisp), offset_known: pdisp < 0, is_virtual: pdisp >= 0, public: attributes & 4 == 0, status: 'rtti' }
		i += 1 + contained
	}
	return bases
}

fn vtable_methods(img &image.Image, address u64, available u64, allow_null bool) []u64 {
	mut methods := []u64{}
	limit := min64(available / 8, 4096)
	mut nulls := 0
	for i in u64(0) .. limit {
		slot := address + i * 8
		value := img.read_pointer(slot) or {
			mut pure := false
			for imp in img.imports {
				if imp.slot == slot && imp.name in ['__cxa_pure_virtual', '_purecall'] {
					pure = true
					break
				}
			}
			if pure {
				methods << 0
				continue
			}
			break
		}
		if img.is_executable(value) {
			methods << value
			nulls = 0
			continue
		}
		if value == 0 && allow_null && nulls < 2 {
			methods << 0
			nulls++
			continue
		}
		break
	}
	for methods.len > 0 && methods[methods.len - 1] == 0 { _ = methods.pop() }
	return methods
}
