// Native libsig command family translated from fd-cli/libsig.rs.
module main

import libid
import os
import pipeline
import strconv
import strings

fn libsig_usage() string {
	return 'usage: decomp libsig build FILE --pdb PDB [--whole LIBRARY] [--own-std] -o OUT [--origin TEXT] [--jobs N]\n' +
		'       decomp libsig build FILE (--archive LIB.a ... | --all-symbols) --library NAME -o OUT [--origin TEXT]\n' +
		'       decomp libsig merge -o OUT [--library LIB,...] IN.libsig ...\n' +
		'       decomp libsig info IN.libsig ...\n' +
		'       decomp libsig match FILE [--sig IN.libsig ...] [--only] [--truth PDB] [--wrong] [--list] [--jobs N]\n' +
		'       decomp libsig archive LIB.a\n\n' +
		'build reads library provenance from PDB modules, or symbol membership from static archives;\n' +
		'      --all-symbols labels every named function, --whole labels a runtime DLL, and --own-std\n' +
		'      includes standard-library instances in program-owned objects for measurement.\n' +
		'merge retains conflicting candidates and drops own-code entries no library code resembles.\n' +
		'match applies code, data and call-context evidence; --truth validates precision against the PDB.\n'
}

struct LibsigArgs {
mut:
	positionals []string
	flags       map[string][]string
}

fn (a &LibsigArgs) has(key string) bool { return key in a.flags }

fn (a &LibsigArgs) value(key string) string {
	if key !in a.flags || a.flags[key].len == 0 { return '' }
	return a.flags[key][0].clone()
}

fn (a &LibsigArgs) values(key string) []string { return a.flags[key].clone() }

fn parse_libsig(args &[]string, command &string) !LibsigArgs {
	mut out := LibsigArgs{}
	parse_libsig_into(args, command, mut out)!
	return out
}

fn parse_libsig_into(args &[]string, command &string, mut out LibsigArgs) ! {
	allowed := match *command {
		'build' {
			['pdb', 'whole', 'own-std', 'out', 'origin', 'jobs', 'archive', 'all-symbols', 'library']
		}
		'merge' { ['out', 'library'] }
		'info', 'archive' { []string{} }
		'match' { ['sig', 'only', 'truth', 'wrong', 'list', 'jobs'] }
		else { return error('unknown libsig subcommand ${*command}') }
	}
	boolean := ['all-symbols', 'only', 'wrong', 'list', 'own-std']
	mut i := 0
	mut positional_only := false
	for i < args.len {
		arg := &(*args)[i]
		if *arg == '--' && !positional_only {
			positional_only = true
			i++
			continue
		}
		if positional_only || !arg.starts_with('-') {
			out.positionals << arg.clone()
			i++
			continue
		}
		key := if *arg == '-o' {
			'out'
		} else if arg.starts_with('--') {
			arg[2..].all_before('=')
		} else {
			return error('unknown libsig option ${*arg}')
		}
		if key !in allowed { return error('option --${key} is not valid for libsig ${*command}') }
		if key in out.flags && key !in ['archive', 'sig'] {
			return error('option --${key} may only be specified once')
		}
		if key in boolean {
			if arg.contains('=') { return error('--${key} does not take a value') }
			out.flags[key.clone()] = ['true']
		} else {
			mut value := ''
			if arg.contains('=') {
				value = arg.all_after('=')
			} else {
				i++
				if i >= args.len { return error('--${key} needs a value') }
				value = (*args)[i].clone()
			}
			if value.len == 0 { return error('--${key} must not be empty') }
			out.flags[key.clone()] << value
		}
		i++
	}
}

fn run_libsig(args &[]string) ! {
	if args.len == 0 { return error('libsig requires a subcommand\n${libsig_usage()}') }
	if (*args)[0] == 'help' || '--help' in *args || '-h' in *args {
		print(libsig_usage())
		return
	}
	command := (*args)[0].clone()
	options := parse_libsig(&(*args)[1..], &command)!
	match command {
		'build' { libsig_build(&options)! }
		'merge' { libsig_merge(&options)! }
		'info' { libsig_info(&options)! }
		'match' { libsig_match(&options)! }
		'archive' { libsig_archive(&options)! }
		else { return error('unknown libsig subcommand ${command}') }
	}
}

fn libsig_one_file(args &LibsigArgs, command string) !string {
	if args.positionals.len != 1 { return error('libsig ${command} requires exactly one FILE') }
	return args.positionals[0].clone()
}

fn libsig_open(path &string, args &LibsigArgs) !pipeline.Session {
	mut jobs := 0
	if args.has('jobs') {
		value := args.value('jobs')
		n := strconv.parse_uint(value, 10, 32) or { return error('--jobs must be a nonnegative integer') }
		if n > 2147483647 { return error('--jobs exceeds the supported range') }
		jobs = int(n)
	}
	return pipeline.open(path, &pipeline.Options{ no_project: true, jobs: jobs, libsig: pipeline.LibsigOptions{ off: true } })
}

fn write_signature_file(path &string, bytes &[]u8) ! { os.write_file_array(*path, *bytes)! }

fn libsig_build(args &LibsigArgs) ! {
	path := libsig_one_file(args, 'build')!
	output := args.value('out')
	if output.len == 0 { return error('libsig build requires -o OUT') }
	if args.has('pdb') {
		if args.has('archive') || args.has('all-symbols') || args.has('library') {
			return error('--pdb cannot be combined with --archive, --all-symbols or --library; use --whole for a PDB-backed runtime DLL')
		}
	} else {
		if args.has('whole') || args.has('own-std') {
			return error('--whole and --own-std require --pdb')
		}
		if !args.has('library') || (!args.has('archive') && !args.has('all-symbols')) {
			return error('libsig build requires --pdb, or --library with --archive or --all-symbols')
		}
	}
	session := libsig_open(&path, args)!
	leaf := os.file_name(path)
	origin := if args.has('origin') {
		args.value('origin')
	} else {
		'${leaf} with its ${if args.has('pdb') { 'PDB' } else { 'symbols' }}'
	}
	if args.has('pdb') {
		pdb := args.value('pdb')
		whole := args.value('whole')
		mut builder, stats := pipeline.build_signatures_from_pdb(&session, &pdb, &whole, args.has('own-std'), &origin)!
		bytes := builder.write()!
		write_signature_file(&output, &bytes)!
		println('${output}: ${stats.library_functions} library entries, ${stats.own_entries} own-code entries written (${builder.entries.len} entries after merging equal ones, ${bytes.len} bytes)')
	} else {
		archives := args.values('archive')
		library := args.value('library')
		mut builder, stats := pipeline.build_signatures_from_symbols(&session, &archives, args.has('all-symbols'), &library, &origin)!
		bytes := builder.write()!
		write_signature_file(&output, &bytes)!
		println('${output}: ${stats.library_functions} library entries, ${stats.own_entries} own-code entries written (${builder.entries.len} entries after merging equal ones, ${bytes.len} bytes)')
	}
}

fn libsig_merge(args &LibsigArgs) ! {
	output := args.value('out')
	if output.len == 0 { return error('libsig merge requires -o OUT') }
	if args.positionals.len == 0 { return error('libsig merge requires input files') }
	mut builder := libid.Builder{}
	for path in args.positionals {
		file := libid.read(&path)!
		builder.add_file(&file)!
	}
	stats := builder.normalize()
	if args.has('library') {
		keep := args.value('library').split(',').filter(it.len > 0)
		if keep.len == 0 { return error('--library must name at least one library') }
		builder.retain_libraries(&keep)
	}
	bytes := builder.write()!
	write_signature_file(&output, &bytes)!
	println('${output}: ${stats.read} entries read, ${stats.duplicates} equal ones kept once, ${stats.own_dropped} own-code entries dropped, ${stats.conflicts} signatures with several names; ${builder.entries.len} entries, ${bytes.len} bytes')
}

fn libsig_info(args &LibsigArgs) ! {
	if args.positionals.len == 0 { return error('libsig info requires input files') }
	for path in args.positionals {
		file := libid.read(&path)!
		mut own_count := 0
		mut libraries := map[string]int{}
		for entry in file.entries {
			if entry.flags & libid.own != 0 {
				own_count++
			} else {
				name := file.library(entry.library)
				libraries[name]++
			}
		}
		println('${path}: format ${libid.version}, ${file.size()} bytes')
		println('  family ${file.meta.family}, component ${file.meta.component}; toolsets ${file.meta.toolsets.join(' ')}; builds ${file.meta.builds.join(' ')}')
		println('  ${file.entries.len} entries: ${file.entries.len - own_count} library, ${own_count} own code; ${file.names.len} names')
		mut names := libraries.keys()
		names.sort()
		for name in names {
			println('  library ${if name.len > 0 { name } else { '-' }}: ${libraries[name]} entries')
		}
		for origin in file.meta.origin { println('  origin: ${origin}') }
	}
}

fn libsig_match(args &LibsigArgs) ! {
	path := libsig_one_file(args, 'match')!
	if args.has('wrong') && !args.has('truth') { return error('--wrong requires --truth PDB') }
	session := libsig_open(&path, args)!
	options := pipeline.LibsigOptions{ files: args.values('sig'), only_files: args.has('only') }
	mut messages := []string{}
	result := pipeline.recognize_with(&session, &options, mut messages)
	for message in messages { eprintln('decomp: ${message}') }
	toolset := libid.identify_toolset(&session.img)
	println('${path}: ${toolset.describe()}')
	recognition := result or {
		println('no signature file applies')
		return
	}
	println('files: ${recognition.files.len} found; used:')
	for selected in recognition.report.selection.files {
		file := &recognition.files[selected.file]
		toolsets := file.meta.toolsets.clone()
		println('  ${recognition.origins[selected.file]} (${file.meta.component} ${toolsets.join(' ')}; ${selected.rule.describe()})')
	}
	println('${recognition.report.matches.named.len} functions named, ${recognition.report.matches.ambiguous.len} with candidates only; ${recognition.milliseconds:.1f} ms')
	if args.has('truth') {
		pdb := args.value('truth')
		truth := pipeline.signature_truth(&session, &pdb)!
		evaluation := libid.evaluate(&session.program, &recognition.files, &recognition.report.matches, &truth, &recognition.report.signatures)
		print(evaluation.table())
		if args.has('wrong') {
			for wrong in evaluation.wrong {
				function := &session.program.functions[wrong.function]
				println('wrong 0x${function.address:x} ${libid.code_size(function)} bytes: ${wrong.given} (PDB: ${wrong.truth})')
			}
		}
	}
	if args.has('list') || !args.has('truth') {
		mut output := strings.new_builder(1024)
		for i in 0 .. session.program.functions.len {
			function := &session.program.functions[i]
			if name := recognition.name(i) {
				output.writeln('0x${function.address:x}\t${libid.code_size(function)}\t${name.name}\t${name.library}\t${pipeline.signature_evidence_text(name.evidence, name.round)}')
			} else if candidates := recognition.candidates(i) {
				mut names := []string{}
				for candidate in candidates.names { names << candidate.text.clone() }
				output.writeln('0x${function.address:x}\t${libid.code_size(function)}\t?\t${names.join(' | ')}${if candidates.own {
					' | (program code)'
				} else {
					''
				}}')
			}
		}
		print(output.str())
	}
}

fn libsig_archive(args &LibsigArgs) ! {
	path := libsig_one_file(args, 'archive')!
	bytes := os.read_bytes(path)!
	names := libid.archive_symbols(&bytes)!
	for name in names { println(name) }
}
