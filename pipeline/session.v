// Copyright (c) 2026 fast-decomp contributors and V decomp contributors. MIT license.
module pipeline

import discover
import analysis
import image
import ir
import libdata
import lift
import metadata
import os
import project
import strings

pub struct Options implements IClone {
pub:
	project_dir   string
	no_project    bool
	force         bool
	gap_scan      bool = true
	extra_entries []u64
	jobs          int
	verify_runs   int
	addresses     bool
}

pub struct Session {
pub:
	options          Options
	path             string
	img              image.Image
	metadata         metadata.Index
	summaries        []analysis.Summary
	jobs             int
	verify_runs      int
	addresses        bool
	types            project.TypeLibrary
	annotations      map[string]project.Facts
	library          libdata.Catalogue
	contract_targets map[u64]int
pub mut:
	program     discover.Program
	project     project.Project
	has_project bool
}

pub struct FunctionRow {
pub:
	address      string
	size         u64
	instructions int
	blocks       int
	name         string
	c_name       string
	source       string
	demangled    string
	short        string
	flags        []string
}

pub struct Result {
pub:
	address            string
	name               string
	text               string
	unknown_effects    int
	diagnostics        []string
	structurally_valid bool
	verification       Verification
}

pub fn open(path &string, options &Options) !Session {
	img := image.open(path.clone())!
	library := if img.format == .macho {
		libdata.Catalogue{ abi: .sysv_amd64 }
	} else {
		libdata.builtin(if img.abi == .win64 { libdata.Abi.win64 } else { libdata.Abi.sysv_amd64 })!
	}
	mut contract_targets := map[u64]int{}
	mut noreturn_addresses := map[u64]bool{}
	for item in img.imports {
		index := if item.library.len > 0 {
			library.lookup_index(&item.name, &item.library) or { -1 }
		} else {
			-1
		}
		for address in [item.stub, item.slot] {
			if address == 0 { continue }
			if previous := contract_targets[address] {
				if previous != index { contract_targets[address] = -1 }
			} else {
				contract_targets[address] = index
			}
		}
	}
	for address, index in contract_targets {
		if index >= 0 && library.prototypes[index].noreturn { noreturn_addresses[address] = true }
	}
	metadata_index := metadata.analyze(&img)
	mut program := if img.arch == .x86_64 {
		discover.discover(&img, &discover.Options{ gap_scan: options.gap_scan, extra_entries: options.extra_entries.clone(), noreturn_addresses: noreturn_addresses })!
	} else {
		discover.Program{}
	}
	mut metadata_names := map[u64]int{}
	for i, n in metadata_index.names { metadata_names[n.address] = i }
	for i in 0 .. program.functions.len {
		address := program.functions[i].address
		if address in metadata_names && program.functions[i].name.starts_with('sub_') {
			n := &metadata_index.names[metadata_names[address]]
			program.functions[i].name = n.full.clone()
			program.functions[i].source = n.source.clone()
		}
		name := metadata.demangle(&program.functions[i].name)
		program.functions[i].demangled = name.full.clone()
		program.functions[i].short_name = name.short.clone()
		program.functions[i].c_name = name.ident.clone()
	}
	mut p := project.Project{}
	mut has_project := false
	mut annotations := map[string]project.Facts{}
	project_dir := if options.project_dir.len > 0 {
		options.project_dir.clone()
	} else {
		'${*path}.fdproj'
	}
	if !options.no_project && os.is_dir(project_dir) {
		p = project.load(&project_dir, &img.data, options.force)!
		has_project = true
		annotations = p.effective()
		for i in 0 .. program.functions.len {
			facts := annotations['func:0x${program.functions[i].address:x}'].clone()
			if facts.name.len > 0 {
				program.functions[i].name = facts.name.clone()
				program.functions[i].source = 'user'
				program.functions[i].demangled = facts.name.clone()
				program.functions[i].short_name = facts.name.clone()
				program.functions[i].c_name = metadata.identifier(&facts.name)
			}
		}
	}
	types := project.parse_types(&p.types, img.abi == .win64)!
	if has_project { p.validate_with_types(&types)! }
	mut used := map[string]bool{}
	for i in 0 .. program.functions.len {
		base := program.functions[i].c_name.clone()
		mut candidate := base.clone()
		mut suffix := 2
		for (candidate in used) {
			candidate = '${base}_${suffix}'
			suffix++
		}
		used[candidate] = true
		program.functions[i].c_name = candidate
	}
	summaries := analysis.summarize(&program, if img.abi == .win64 {
		ir.Abi.win64
	} else {
		ir.Abi.sysv
	})
	return Session{ options: options.clone(), path: path.clone(), img: img, metadata: metadata_index, summaries: summaries, jobs: options.jobs, verify_runs: options.verify_runs, addresses: options.addresses, types: types, annotations: annotations, library: library, contract_targets: contract_targets, program: program, project: p, has_project: has_project }
}

pub fn (s &Session) select(name &string, address u64, has_address bool) !int {
	if has_address {
		return s.program.find_address(address) or { return error('no function contains 0x${address:x}') }
	}
	if name.len == 0 { return error('select a function with --function NAME or --address VA') }
	return s.program.find_name(name)
}

pub fn (s &Session) function_rows(filter &string) []FunctionRow {
	mut rows := []FunctionRow{}
	for f in s.program.functions {
		if filter.len > 0 && !f.name.to_lower().contains(filter.to_lower()) && !f.demangled.to_lower().contains(filter.to_lower()) && !f.c_name.to_lower().contains(filter.to_lower()) {
			continue
		}
		mut flags := []string{}
		if f.noreturn { flags << 'noreturn' }
		if f.import_thunk { flags << 'import-thunk' }
		if f.diagnostics.len > 0 { flags << 'diagnostics' }
		for b in f.blocks {
			if b.end == .indirect_jump && 'unresolved-jump' !in flags { flags << 'unresolved-jump' }
			if b.end == .invalid && 'invalid-code' !in flags { flags << 'invalid-code' }
		}
		rows << FunctionRow{ address: '0x${f.address:x}', size: f.size, instructions: f.instructions.len, blocks: f.blocks.len, name: f.name.clone(), c_name: f.c_name.clone(), demangled: f.demangled.clone(), short: f.short_name.clone(), source: f.source.clone(), flags: flags }
	}
	return rows
}

pub fn (s &Session) info() string {
	mut out := strings.new_builder(1024)
	out.writeln('format       ${s.img.format}, ${s.img.arch}, ABI ${s.img.abi}')
	out.writeln('image base   0x${s.img.image_base:x}')
	out.writeln('file size    ${s.img.data.len} bytes')
	out.writeln('entry        0x${s.img.entry:x}')
	out.writeln('sections     ${s.img.sections.len}')
	for sec in s.img.sections {
		out.writeln('  0x${sec.address:x}  ${sec.size:10}  ${if sec.readable { 'r' } else { '-' }}${if sec.writable {
			'w'
		} else {
			'-'
		}}${if sec.executable { 'x' } else { '-' }}  ${sec.name}')
	}
	out.writeln('imports      ${s.img.imports.len}')
	out.writeln('exports      ${s.img.exports.len}')
	out.writeln('symbols      ${s.img.symbols.len}')
	out.writeln('hints        ${s.img.functions.len}')
	out.writeln('functions    ${s.program.functions.len}')
	if s.has_project {
		out.writeln('project      ${s.project.path} (${if s.project.verified {
			'verified'
		} else {
			'unverified'
		}})')
	}
	for warning in s.img.warnings { out.writeln('warning      ${warning}') }
	return out.str()
}

pub fn (s &Session) disassemble(index int) !string {
	if index < 0 || index >= s.program.functions.len { return error('function index out of range') }
	f := &s.program.functions[index]
	mut out := strings.new_builder(f.instructions.len * 64)
	out.writeln('; ${f.name} @ 0x${f.address:x}')
	for b in f.blocks {
		out.writeln('\nblock 0x${b.address:x} .. 0x${b.end_address:x}:')
		for id in b.instructions {
			ins := &f.instructions[id]
			bytes := s.img.bytes_at(ins.address, u64(ins.length))!
			out.writeln('  0x${ins.address:x}  ${bytes.hex():-30} ${ins.text}')
		}
		out.writeln('  end: ${b.end}')
		for edge in b.edges { out.writeln('  -> 0x${edge.target:x} (${edge.kind})') }
	}
	return out.str()
}

pub fn (s &Session) lifted(index int, optimize bool) !ir.Function {
	if index < 0 || index >= s.program.functions.len { return error('function index out of range') }
	mut f := lift.function(&s.img, &s.program, &s.program.functions[index])!
	ir.verify(&f)!
	if optimize {
		s.refine_imports(mut f)
		analysis.refine_calls(mut f, &s.summaries)
		ir.optimize(mut f)!
		analysis.simplify(mut f)!
	}
	return f
}

pub fn (s &Session) decompile(index int) !Result {
	f := s.lifted(index, true)!
	verification := if s.verify_runs > 0 {
		before := s.lifted(index, false)!
		check_equivalence(&before, &f, s.verify_runs)!
	} else {
		Verification{}
	}
	graph := &s.program.functions[index]
	mut names := map[int]string{}
	mut out := strings.new_builder(4096)
	out.writeln('/* ${graph.name.replace('*/', '* /')} @ 0x${graph.address:x}')
	out.writeln(' * ${graph.size} bytes, ${graph.blocks.len} blocks, ${graph.instructions.len} instructions; source: ${graph.source}')
	out.writeln(' * ABI conformance, static code and the default FP environment are assumed.')
	if s.has_project {
		facts := s.annotations['func:0x${graph.address:x}'].clone()
		if facts.sig.len > 0 {
			out.writeln(' * asserted signature: ${facts.sig.replace('*/', '* /')}')
			signature := project.validate_signature(&facts.sig, &s.types)!
			args := ir.argument_registers(f.abi)
			mut integer_index := 0
			mut float_index := 0
			return_type := &signature.types.types[signature.types.strip(signature.return_type_id)]
			return_supported := return_type.kind in [.void_type, .boolean, .pointer, .enumeration] || (return_type.kind == .integer && return_type.bits <= 64) || (return_type.kind == .floating && return_type.bits in [
				32,
				64,
			])
			for i, param in signature.params {
				if !return_supported { break }
				typ := &signature.types.types[signature.types.strip(param.type_id)]
				if typ.kind !in [.integer, .boolean, .pointer, .enumeration, .floating] || (typ.kind == .integer && typ.bits > 64) || (typ.kind == .floating && typ.bits !in [
					32,
					64,
				]) {
					break
				}
				if f.abi == .win64 {
					if i >= 4 { continue }
					root := if typ.kind == .floating { 70 + 4 * i } else { args[i] }
					names[root] = param.name.clone()
				} else if typ.kind == .floating && typ.bits in [32, 64] {
					if float_index < 8 { names[70 + 4 * float_index] = param.name.clone() }
					float_index++
				} else if typ.kind in [.integer, .boolean, .pointer, .enumeration] {
					if integer_index < args.len { names[args[integer_index]] = param.name.clone() }
					integer_index++
				} else {
					// Aggregate/x87 ABI classification is not inferred from an assertion.
					break
				}
			}
		}
		if facts.comment.len > 0 { out.writeln(' * ${facts.comment.replace('*/', '* /')}') }
		for ins in graph.instructions {
			key := 'line:0x${ins.address:x}'
			if key !in s.annotations { continue }
			line := s.annotations[key].clone()
			if line.comment.len > 0 {
				out.writeln(' * 0x${ins.address:x}: ${line.comment.replace('*/', '* /')}')
			}
		}
		mut shown := map[u64]bool{}
		for reference in graph.references {
			if reference.target in shown { continue }
			shown[reference.target] = true
			key := 'global:0x${reference.target:x}'
			if key !in s.annotations { continue }
			global := s.annotations[key].clone()
			if global.name.len > 0 || global.typ.len > 0 || global.comment.len > 0 {
				out.writeln(' * asserted global 0x${reference.target:x}: ${global.typ.replace('*/', '* /')} ${global.name.replace('*/', '* /')} ${global.comment.replace('*/', '* /')}')
			}
		}
	}
	for d in graph.diagnostics { out.writeln(' * diagnostic: ${d.replace('*/', '* /')}') }
	out.writeln(' */')
	out.write_string(ir.emit_with(&f, &ir.Presentation{ parameter_names: names, addresses: s.addresses }))
	return Result{ address: '0x${graph.address:x}', name: graph.name.clone(), text: out.str(), unknown_effects: f.effects.len, diagnostics: graph.diagnostics.clone(), structurally_valid: true, verification: verification }
}

fn export_filename(graph &discover.Function) string {
	name := if graph.c_name.len > 120 { graph.c_name[..120].clone() } else { graph.c_name.clone() }
	return '${graph.address:x}_${name}.c'
}

pub fn (s &Session) export(path &string, filter &string, single_file bool) !int {
	mut count := 0
	mut index := strings.new_builder(1024)
	index.writeln('address\tsize\tinstructions\tname\tfile\tunknown_effects')
	input_path := os.real_path(s.path)
	output_path := os.real_path(*path)
	if output_path == input_path { return error('output path is the input executable') }
	mut selected := []int{}
	for i in 0 .. s.program.functions.len {
		f := &s.program.functions[i]
		if filter.len > 0 && !f.name.to_lower().contains(filter.to_lower()) && !f.demangled.to_lower().contains(filter.to_lower()) {
			continue
		}
		selected << i
	}
	prelude_path := os.join_path(if single_file { os.dir(*path) } else { path.clone() }, 'fd_prelude.h')
	if os.real_path(prelude_path) == input_path || (single_file && os.real_path(prelude_path) == output_path) {
		return error('prelude output collides with input or combined output')
	}
	if !single_file {
		for name in ['index.tsv', 'strings.tsv'] {
			if os.real_path(os.join_path(*path, name)) == input_path {
				return error('${name} output collides with input')
			}
		}
		for i in selected {
			if os.real_path(os.join_path(*path, 'functions', export_filename(&s.program.functions[i]))) == input_path {
				return error('function output collides with input')
			}
		}
		os.mkdir_all(os.join_path(*path, 'functions'))!
	}
	mut combined := if single_file { os.create(*path)! } else { os.File{} }
	defer { if single_file { combined.close() } }
	if single_file { combined.writeln('#include "fd_prelude.h"\n')! }
	for start := 0; start < selected.len; start += 64 {
		end := if start + 64 < selected.len { start + 64 } else { selected.len }
		batch := selected[start..end].clone()
		results := s.decompile_many(&batch, s.jobs)
		for outcome in results {
			if outcome.error.len > 0 {
				return error('0x${s.program.functions[outcome.index].address:x}: ${outcome.error}')
			}
			f := &s.program.functions[outcome.index]
			file := export_filename(f)
			if single_file {
				combined.writeln(outcome.result.text)!
			} else {
				os.write_file(os.join_path(*path, 'functions', file), outcome.result.text)!
			}
			index.writeln('0x${f.address:x}\t${f.size}\t${f.instructions.len}\t${f.name}\tfunctions/${file}\t${outcome.result.unknown_effects}')
			count++
		}
	}
	if single_file {
		os.write_file(prelude_path, ir.prelude())!
	} else {
		os.write_file(os.join_path(*path, 'index.tsv'), index.str())!
		os.write_file(prelude_path, ir.prelude())!
		empty := ''
		os.write_file(os.join_path(*path, 'strings.tsv'), s.strings_tsv(&empty))!
	}
	return count
}
