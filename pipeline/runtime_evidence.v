// SPDX-License-Identifier: MIT
// Library name evidence is resolved once, before discovery. These maps retain
// original symbol/import names; user renames and likely names cannot change CFGs.
module pipeline

import image
import ir
import libdata

struct RuntimeEvidence {
	contracts  map[u64]int
	noreturn   map[u64]bool
	fp_writers map[u64]string
}

fn runtime_import_name(item &image.Import) string {
	if item.version.len > 0 && !item.name.contains('@') { return '${item.name}@${item.version}' }
	return item.name.clone()
}

fn runtime_import_identity(item &image.Import, abi libdata.Abi) bool {
	if item.library.len > 0 || item.version.len > 0 { return true }
	if abi != .sysv_amd64 { return false }
	if at := item.name.index('@') { return item.name[at + 1..].trim_left('@').len > 0 }
	return false
}

fn runtime_evidence(img &image.Image, library &libdata.Catalogue) RuntimeEvidence {
	mut contracts := map[u64]int{}
	mut noreturn_imports := map[u64]bool{}
	mut noreturn := map[u64]bool{}
	mut writers := map[u64]string{}
	for item in img.imports {
		lookup_name := runtime_import_name(&item)
		index := library.lookup_index(&lookup_name, &item.library) or { -1 }
		never := runtime_import_identity(&item, library.abi) && library.is_noreturn(&lookup_name, &item.library)
		fp_writer := library.is_fp_env_writer(&item.name)
		for address in [item.stub, item.slot] {
			if address == 0 { continue }
			if previous := contracts[address] {
				if previous != index { contracts[address] = -1 }
			} else {
				contracts[address] = index
			}
			// Every identity associated with an aliased slot must support the cut.
			if previous := noreturn_imports[address] {
				noreturn_imports[address] = previous && never
			} else {
				noreturn_imports[address] = never
			}
			if fp_writer && address !in writers { writers[address] = item.name.clone() }
		}
	}
	for address, never in noreturn_imports { if never { noreturn[address] = true } }
	for stub, slot in img.import_stubs {
		if index := contracts[slot] { contracts[stub] = index }
		if slot in noreturn { noreturn[stub] = true }
		if name := writers[slot] { writers[stub] = name.clone() }
	}
	for symbol in img.symbols {
		if symbol.kind != .function || !img.is_executable(symbol.address) { continue }
		// Imported stubs keep their library-identity rule even if also named by a symbol.
		if symbol.address !in contracts && library.is_noreturn_symbol(&symbol.name) {
			noreturn[symbol.address] = true
		}
		if symbol.address !in writers && library.is_fp_env_writer(&symbol.name) {
			writers[symbol.address] = symbol.name.clone()
		}
	}
	return RuntimeEvidence{ contracts: contracts, noreturn: noreturn, fp_writers: writers }
}

fn (s &Session) fp_environment_note(f &ir.Function, site int, address u64) ?string {
	if site < 0 || site >= f.calls.len { return none }
	call := &f.calls[site]
	name := s.fp_environment_writers[call.slot] or { s.fp_environment_writers[call.target] or { return none } }
	return 'FP environment: 0x${address:x}: call to ${name} changes control state; floating-point results assume the default rounding mode'
}

fn (s &Session) annotate_fp_environment(mut f ir.Function) {
	mut calls := []int{}
	for id, inst in f.insts { if inst.op == .call { calls << id } }
	for id in calls {
		if text := s.fp_environment_note(&f, int(f.insts[id].imm), f.insts[id].address) {
			note := f.add_note(text.clone())
			f.insts[id].note = note
		}
	}
	for block in 0 .. f.blocks.len {
		if f.blocks[block].term.kind != .tail_call { continue }
		if text := s.fp_environment_note(&f, f.blocks[block].term.site, f.blocks[block].term.address) {
			note := f.add_note(text.clone())
			f.blocks[block].term.note = note
		}
	}
}

fn environment_diagnostics(f &ir.Function) []string {
	mut result := []string{}
	for note in f.notes {
		if note.starts_with('FP environment: ') && note !in result { result << note.clone() }
	}
	return result
}
