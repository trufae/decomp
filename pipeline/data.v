module pipeline

import strings
import metadata

pub struct StringRow {
pub:
	address string
	length  int
	value   string
	kind    string
}

pub struct XrefRow {
pub:
	function string
	name     string
	address  string
	target   string
	kind     string
	width    int
}

pub struct Vtable {
pub:
	address string
	name    string
	methods []string
	status  string = 'likely'
}

pub fn (s &Session) strings(filter &string) []StringRow {
	mut rows := []StringRow{}
	for mapping in s.img.mappings {
		if !mapping.readable || mapping.executable || mapping.file_size == 0 { continue }
		start := int(mapping.file_offset)
		end := start + int(mapping.file_size)
		if start < 0 || end > s.img.data.len || end < start { continue }
		mut at := start
		for at < end {
			first := at
			for at < end && ((s.img.data[at] >= 32 && s.img.data[at] < 127) || s.img.data[at] in [
				u8(9),
				10,
				13,
			]) {
				at++
			}
			if at - first >= 4 && at < end && s.img.data[at] == 0 {
				value := s.img.data[first..at].bytestr()
				if filter.len == 0 || value.to_lower().contains(filter.to_lower()) {
					rows << StringRow{ address: '0x${mapping.va + u64(first - start):x}', length: at - first, value: value, kind: 'ascii' }
				}
			}
			at++
		}
	}
	return rows
}

pub fn (s &Session) strings_tsv(filter &string) string {
	mut out := strings.new_builder(1024)
	out.writeln('address\tlength\tkind\tvalue')
	for row in s.strings(filter) {
		out.writeln('${row.address}\t${row.length}\t${row.kind}\t${row.value.replace('\t', '\\t').replace('\n', '\\n').replace('\r', '\\r')}')
	}
	return out.str()
}

pub fn (s &Session) xrefs(target u64, has_target bool) []XrefRow {
	mut rows := []XrefRow{}
	for f in s.program.functions {
		for r in f.references {
			if !has_target || r.target == target || f.address == target {
				rows << XrefRow{ function: '0x${f.address:x}', name: f.name.clone(), address: '0x${r.address:x}', target: '0x${r.target:x}', kind: r.kind.clone(), width: r.width }
			}
		}
		for c in f.calls {
			if !has_target || c.target == target || c.slot == target || f.address == target {
				rows << XrefRow{
					function: '0x${f.address:x}'
					name:     f.name.clone()
					address:  '0x${c.address:x}'
					target:   '0x${if c.target != 0 {
						c.target
					} else {
						c.slot
					}:x}'
					kind:     if c.tail {
						'tail-call'
					} else if c.indirect {
						'indirect-call'
					} else {
						'call'
					}
					width:    64
				}
			}
		}
	}
	return rows
}

// Directed call queries do not include data references or the opposite direction.
pub fn (s &Session) call_refs(target u64, incoming bool) []XrefRow {
	mut rows := []XrefRow{}
	for f in s.program.functions {
		if !incoming && f.address != target { continue }
		for c in f.calls {
			if incoming && c.target != target && c.slot != target { continue }
			rows << XrefRow{
				function: '0x${f.address:x}'
				name:     f.name.clone()
				address:  '0x${c.address:x}'
				target:   '0x${if c.target != 0 {
					c.target
				} else {
					c.slot
				}:x}'
				kind:     if c.tail {
					'tail-call'
				} else if c.indirect {
					'indirect-call'
				} else {
					'call'
				}
				width:    64
			}
		}
	}
	return rows
}

pub fn (s &Session) classes(filter &string) []metadata.Class {
	mut result := []metadata.Class{}
	for item in s.metadata.classes {
		if filter.len == 0 || item.name.to_lower().contains(filter.to_lower()) {
			result << item.clone()
		}
	}
	return result
}

// Pointer runs are evidence for possible vtables, never asserted class identities.
pub fn (s &Session) vtables() []Vtable {
	mut result := []Vtable{}
	for table in s.metadata.vtables {
		mut methods := []string{}
		for address in table.methods { methods << '0x${address:x}' }
		result << Vtable{
			address: '0x${table.address:x}'
			name:    if table.class_name.len > 0 {
				table.class_name.clone()
			} else {
				'vtable_${table.address:x}'
			}
			methods: methods
			status:  table.status.clone()
		}
	}
	if result.len > 0 { return result }
	for sec in s.img.sections {
		if sec.executable || sec.file_size < 16 || sec.name !in ['.rodata', '.rdata', '.data.rel.ro',
			'__const', '__data'] {
			continue
		}
		mut address := (sec.address + 7) & ~u64(7)
		for address >= sec.address && address - sec.address < sec.size {
			start := address
			mut methods := []string{}
			for address - sec.address < sec.size {
				pointer := s.img.read_pointer(address) or { break }
				if !s.img.is_executable(pointer) { break }
				methods << '0x${pointer:x}'
				address += 8
			}
			if methods.len >= 2 {
				result << Vtable{ address: '0x${start:x}', name: 'class_${start:x}', methods: methods }
			}
			address += 8
		}
	}
	return result
}
