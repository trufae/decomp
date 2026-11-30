// Copyright (c) 2026 Dimitri Fourny and V decomp contributors. MIT license.
// fd-libdata/library.rs records and ctype.rs recursive ABI layouts.
module libdata

pub struct Layout {
pub:
	size  u64
	align u32
}

pub struct RecordField implements IClone {
pub:
	name   string
	offset u32
	typ    DataType
}

pub struct Record implements IClone {
pub:
	name string
	// Zero size/alignment denotes the source's unknown unnamed-record layout.
	size       u32
	align      u32
	is_union   bool
	header     string
	provenance string
	source     string
	line       int
	fields     []RecordField
}

struct RecordAlias implements IClone {
	name   string
	target string
	source string
	line   int
}

pub fn (cat &Catalogue) record_index(name &string) ?int {
	if at := cat.record_names[*name] { return at }
	if name.starts_with('__darwin_') {
		if at := cat.record_names[name[9..]] { return at }
	}
	return none
}

pub fn (cat &Catalogue) record(name &string) ?Record {
	index := cat.record_index(name)?
	return cat.records[index].clone()
}

pub fn (cat &Catalogue) record_index_of(typ &DataType) ?int {
	if typ.kind != .record { return none }
	if at := cat.record_index(&typ.spelling) { return at }
	return cat.record_index(&typ.record_name)
}

pub fn (cat &Catalogue) record_of(typ &DataType) ?Record {
	index := cat.record_index_of(typ)?
	return cat.records[index].clone()
}

pub fn (cat &Catalogue) pointee_record(typ &DataType) ?int {
	if typ.kind != .pointer || typ.function_pointer || typ.children.len != 1 { return none }
	return cat.record_index_of(&typ.children[0])
}

pub fn (cat &Catalogue) layout(typ &DataType) ?Layout { return cat.type_layout(typ, 0) }

fn (cat &Catalogue) type_layout(typ &DataType, depth int) ?Layout {
	if depth > 64 { return none }
	match typ.kind {
		.void_type { return none }
		.record {
			index := cat.record_index_of(typ)?
			record := &cat.records[index]
			if record.size == 0 || record.align == 0 { return none }
			return Layout{ size: record.size, align: record.align }
		}
		.array {
			if typ.count < 0 || typ.children.len != 1 { return none }
			element := cat.type_layout(&typ.children[0], depth + 1)?
			if typ.count > 0 && element.size > ~u64(0) / u64(typ.count) { return none }
			return Layout{ size: element.size * u64(typ.count), align: element.align }
		}
		.pointer { return Layout{ size: 8, align: 8 } }
		.integer, .floating {
			if typ.size == 0 || typ.alignment == 0 || typ.alignment > 0xffffffff { return none }
			return Layout{ size: typ.size, align: u32(typ.alignment) }
		}
	}
}

fn (mut cat Catalogue) finish_metadata() ! {
	mut pending := cat.record_aliases.clone()
	for _ in 0 .. 64 {
		mut next := []RecordAlias{}
		for alias in pending {
			if alias.name in cat.record_names { continue }
			if target := cat.record_names[alias.target] {
				cat.record_names[alias.name.clone()] = target
			} else {
				next << alias.clone()
			}
		}
		if next.len == 0 { break }
		if next.len == pending.len {
			alias := next[0].clone()
			return error('${alias.source}:${alias.line}: unresolved or cyclic record alias ${alias.name} -> ${alias.target}')
		}
		pending = next.clone()
	}
	for alias in cat.record_aliases {
		if alias.name !in cat.record_names {
			return error('${alias.source}:${alias.line}: record alias chain exceeds 64 levels')
		}
	}
	for function, args in cat.constant_arguments {
		for argument in args {
			if argument.set_name !in cat.constant_set_names {
				return error('${argument.source}:${argument.line}: unknown constant set ${argument.set_name} for ${function}')
			}
		}
	}
	cat.validate()!
}

// Retains unknown extents and flattened anonymous-union overlaps. The bounds
// checks use only sizes actually known from the selected ABI's header tables.
pub fn (cat &Catalogue) validate() ! {
	for record in cat.records {
		if record.align != 0 && record.align & (record.align - 1) != 0 {
			return error('${record.source}:${record.line}: record alignment is not a power of two')
		}
		mut names := map[string]bool{}
		for field in record.fields {
			if field.name in names {
				return error('${record.source}:${record.line}: duplicate field ${field.name}')
			}
			names[field.name.clone()] = true
			if record.size == 0 { continue }
			if field.offset > record.size {
				return error('${record.source}:${record.line}: field ${field.name} starts beyond record size')
			}
			if layout := cat.layout(&field.typ) {
				if layout.size > u64(record.size - field.offset) {
					return error('${record.source}:${record.line}: field ${field.name} extends beyond record size')
				}
			}
		}
	}
}
