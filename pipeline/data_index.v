// Copyright (c) 2026 Dimitri Fourny and V decomp contributors. MIT license.
module pipeline

import analysis
import dataindex
import ir
import strings

fn function_virtual_sites(index int, types &analysis.TypeFacts, iface &analysis.FunctionInterface, abi ir.Abi) []dataindex.VirtualSite {
	mut sites := []dataindex.VirtualSite{}
	for site in types.virtual_calls {
		mut args := u16(0)
		for call in iface.calls {
			if call.call != site.call || call.block != site.block { continue }
			for at in call.shown_start .. call.shown_start + call.shown_len {
				if at < 0 || at >= iface.args.len || iface.args[at].loc.kind != .register {
					continue
				}
				slot := analysis.argument_slot(abi, iface.args[at].loc.reg)
				if slot >= 0 && slot < 16 { args |= u16(1) << slot }
			}
		}
		sites << dataindex.VirtualSite{ function: index, site: site.address, class_id: site.class_id, offset: site.offset, slot: site.slot, resolved: site.exact, args: args }
	}
	return sites
}

pub fn (s &Session) whole_data() !dataindex.Index {
	all := []int{len: s.program.functions.len, init: index}
	prepared := s.prepare(&all)!
	return prepared.data.clone()
}

pub struct GlobalRow {
pub:
	address string
	name    string
	section string
	size    u64
	relro   bool
	kinds   []string
	widths  []int
}

fn (s &Session) global_name(va u64) string {
	if facts := s.annotations['global:0x${va:x}'] {
		if facts.name.len > 0 { return facts.name.clone() }
	}
	for symbol in s.img.symbols {
		if symbol.address == va && symbol.kind == .object && symbol.name.len > 0 {
			return symbol.name.clone()
		}
	}
	if name := s.debug.data_at(va) { return name.clone() }
	return 'data_${va:x}'
}

pub fn (s &Session) global_rows(data &dataindex.Index, filter &string) []GlobalRow {
	mut rows := []GlobalRow{}
	for global in data.globals {
		name := s.global_name(global.va)
		if filter.len > 0 && !name.to_lower().contains(filter.to_lower()) { continue }
		rows << GlobalRow{ address: '0x${global.va:x}', name: name, section: global.section.str(), size: global.size, relro: global.relro, kinds: dataindex.kind_names(global.kinds), widths: dataindex.widths(global.widths) }
	}
	return rows
}

pub fn (s &Session) globals(filter &string) ![]GlobalRow {
	data := s.whole_data()!
	return s.global_rows(&data, filter)
}

pub fn (s &Session) globals_tsv(data &dataindex.Index) string {
	mut out := strings.new_builder(1024)
	out.writeln('address\tname\tsection\tsize\trelro\tkinds\twidths')
	empty := ''
	for row in s.global_rows(data, &empty) {
		out.writeln('${row.address}\t${row.name}\t${row.section}\t${row.size}\t${row.relro}\t${row.kinds.join('|')}\t${row.widths.map(it.str()).join(',')}')
	}
	return out.str()
}

pub fn (s &Session) virtual_calls() ![]dataindex.VirtualSite {
	all := []int{len: s.program.functions.len, init: index}
	prepared := s.prepare(&all)!
	return prepared.virtuals.sites.clone()
}

fn (s &Session) data_header(index int, prepared &Prepared, mut out strings.Builder) {
	mut shown_strings := 0
	mut shown_globals := 0
	if index >= 0 && index < prepared.data_uses.len {
		for use in prepared.data_uses[index] {
			found := dataindex.classify_use(&s.img, &prepared.data_uses[index], use)
			if found.kind == .string_ && shown_strings < 16 {
				span := s.img.file_span(use.va) or { continue }
				if found.string_entry.len > span.size { continue }
				text := dataindex.text(&s.img.data[span.offset..span.offset + found.string_entry.len], found.string_entry.encoding)
				short := if text.runes().len > 60 {
					text.runes()[..60].string() + '…'
				} else {
					text.clone()
				}
				out.writeln(' * string 0x${use.va:x}: "${short.replace('\n', '\\n').replace('\r', '\\r').replace('*/', '* /')}"')
				shown_strings++
			} else if found.kind == .global_ && shown_globals < 16 {
				out.writeln(' * global 0x${use.va:x}: ${s.global_name(found.global.va).replace('*/', '* /')} (${dataindex.kind_names(use.kinds).join('|')}; bytes ${dataindex.widths(use.widths)})')
				shown_globals++
			}
		}
	}
	for role in s.metadata.roles {
		if role.function != s.program.functions[index].address || role.class < 0 || role.class >= s.metadata.classes.len {
			continue
		}
		out.writeln(' * class role: ${s.metadata.classes[role.class].name.replace('*/', '* /')} ${role.kind}')
	}
}

pub fn (s &Session) data_xrefs_tsv(data &dataindex.Index) string {
	mut out := strings.new_builder(1024)
	out.writeln('function\tname\taddress\ttarget\tkind\twidth')
	for r in s.data_xrefs(data, 0, false) {
		out.writeln('${r.function}\t${r.name}\t${r.address}\t${r.target}\t${r.kind}\t${r.width}')
	}
	return out.str()
}

pub fn (s &Session) vcalls_tsv(index &dataindex.VirtualIndex) string {
	mut out := strings.new_builder(1024)
	out.writeln('function\tsite\tclass\toffset\tslot\tresolved\targs')
	for site in index.sites {
		out.writeln('${site.function}\t0x${site.site:x}\t${site.class_id}\t${site.offset}\t${site.slot}\t0x${site.resolved:x}\t${site.args}')
	}
	return out.str()
}
