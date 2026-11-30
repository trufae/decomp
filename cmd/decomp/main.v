module main

import ir
import image
import json2
import os
import pipeline
import project
import strconv
import time

const version = 'decomp 0.1.0'

struct Args {
mut:
	command     string
	file        string
	positionals []string
	flags       map[string]string
}

fn usage() string {
	return $embed_file('../../docs/usage.txt').to_string()
}

fn parse(argv &[]string) !Args {
	if argv.len == 0 { return Args{ command: 'help' } }
	mut a := Args{ command: (*argv)[0].clone() }
	value_flags := ['function', 'address', 'name', 'out', 'grep', 'stage', 'project', 'dir', 'comment',
		'sig', 'type', 'decl', 'seeds', 'jobs', 'by', 'note']
	bool_flags := ['json', 'single-file', 'verify', 'no-project', 'force', 'no-gap-scan', 'addresses',
		'delete', 'help']
	mut i := 1
	mut positional_only := false
	for i < argv.len {
		arg := (*argv)[i].clone()
		if arg == '--' {
			positional_only = true
			i++
			continue
		}
		if !positional_only && arg.starts_with('--') {
			key := arg[2..].all_before('=')
			if key in value_flags {
				if arg.contains('=') {
					a.flags[key] = arg.all_after('=')
				} else {
					i++
					if i >= argv.len { return error('--${key} needs a value') }
					a.flags[key] = (*argv)[i].clone()
				}
			} else if key in bool_flags {
				if arg.contains('=') { return error('--${key} does not take a value') }
				a.flags[key] = 'true'
			} else {
				return error('unknown option --${key}')
			}
		} else {
			a.positionals << arg
		}
		i++
	}
	if a.command == 'project' {
		if a.positionals.len < 2 && 'help' !in a.flags {
			return error('project requires init|check|status|compact and FILE')
		}
		if a.positionals.len >= 2 { a.file = a.positionals[1].clone() }
	} else if a.positionals.len > 0 {
		a.file = a.positionals[0].clone()
	}
	return a
}

fn (a &Args) option(key string) string { return a.flags[key].clone() }

fn (a &Args) has(key string) bool { return key in a.flags }

fn validate_options(a &Args) ! {
	if a.command in ['project', 'annotate'] && a.has('no-project') {
		return error('--no-project cannot be used with ${a.command}')
	}
	common := ['project', 'no-project', 'force', 'no-gap-scan', 'jobs', 'help']
	extra := match a.command {
		'info' { ['json'] }
		'functions', 'imports', 'classes', 'class' { ['json', 'name'] }
		'disasm' { ['function', 'address'] }
		'ir' { ['function', 'address', 'stage', 'addresses'] }
		'decompile' { ['function', 'address', 'json', 'verify', 'seeds', 'addresses'] }
		'export' { ['out', 'name', 'single-file', 'verify', 'seeds', 'addresses'] }
		'strings' { ['grep', 'json'] }
		'xrefs', 'callers', 'callees' { ['function', 'address', 'json'] }
		'vtables' { ['json'] }
		'bench', 'selfcheck' { ['verify', 'seeds', 'addresses'] }
		'project' { ['dir'] }
		'annotate' { ['dir', 'name', 'comment', 'sig', 'type', 'decl', 'delete', 'by', 'note'] }
		else { []string{} }
	}
	for flag in a.flags.keys() {
		if flag !in common && flag !in extra {
			return error('--${flag} is not supported by ${a.command}')
		}
	}
	if a.has('function') && a.has('address') {
		return error('select either --function or --address')
	}
	if a.command == 'project' && a.positionals.len != 2 {
		return error('project requires exactly ACTION FILE')
	}
	if a.command !in ['project', 'annotate'] && a.positionals.len != 1 {
		return error('${a.command} requires exactly one FILE')
	}
}

fn main() {
	$if !ownership ? {
		$compile_error('decomp requires V ownership mode; compile with -ownership')
	}
	argv := os.args[1..].clone()
	a := parse(&argv) or {
		eprintln('decomp: ${err.msg()}')
		exit(2)
	}
	if a.command in ['help', '--help', '-h'] || a.has('help') {
		print(usage())
		return
	}
	if a.command in ['--version', '-V', 'version'] {
		println(version)
		return
	}
	run(&a) or {
		eprintln('decomp: ${a.file}: ${err.msg()}')
		exit(2)
	}
}

fn run(a &Args) ! {
	if a.file.len == 0 { return error('missing FILE; use --help') }
	validate_options(a)!
	if a.command == 'project' {
		run_project(a)!
		return
	}
	if a.command == 'annotate' {
		run_annotate(a)!
		return
	}
	valid := ['info', 'functions', 'imports', 'disasm', 'ir', 'decompile', 'export', 'strings',
		'xrefs', 'callers', 'callees', 'vtables', 'classes', 'class', 'bench', 'selfcheck', 'serve',
		'mcp']
	if a.command !in valid { return error('unknown command ${a.command}; use --help') }
	mut timer := time.new_stopwatch()
	jobs := if a.has('jobs') { strconv.atoi(a.option('jobs'))! } else { 0 }
	if a.has('jobs') && (jobs < 1 || jobs > 1024) {
		return error('--jobs must be between 1 and 1024')
	}
	if a.has('seeds') && !a.has('verify') && a.command != 'selfcheck' {
		return error('--seeds requires --verify or selfcheck')
	}
	seeds := if a.has('verify') || a.command == 'selfcheck' {
		if a.has('seeds') { strconv.atoi(a.option('seeds'))! } else { 4 }
	} else {
		0
	}
	if seeds < 0 || seeds > 1024 { return error('--seeds must be between 0 and 1024') }
	mut s := pipeline.open(&a.file, &pipeline.Options{ project_dir: a.option('project'), no_project: a.has('no-project'), force: a.has('force'), gap_scan: !a.has('no-gap-scan'), jobs: jobs, verify_runs: seeds, addresses: a.has('addresses') })!
	open_ms := timer.elapsed().milliseconds()
	name := a.option('function')
	address_text := a.option('address')
	address := if a.has('address') { project.parse_address(&address_text)! } else { u64(0) }
	match a.command {
		'info' {
			if a.has('json') {
				println(json2.encode(Info{ file: s.path.clone(), format: s.img.format.str(), architecture: s.img.arch.str(), abi: s.img.abi.str(), entry: '0x${s.img.entry:x}', image_base: '0x${s.img.image_base:x}', file_size: s.img.data.len, functions: s.program.functions.len, sections: s.img.sections.len, imports: s.img.imports.len, warnings: s.img.warnings.clone() }))
			} else {
				print(s.info())
			}
		}
		'functions' {
			filter := a.option('name')
			rows := s.function_rows(&filter)
			if a.has('json') {
				println(json2.encode(rows))
			} else {
				println('address\tsize\tinstructions\tname\tflags\tc_name\tsource')
				for row in rows {
					println('${row.address}\t${row.size}\t${row.instructions}\t${row.name}\t${row.flags.join(',')}\t${row.c_name}\t${row.source}')
				}
			}
		}
		'imports' {
			filter := a.option('name')
			rows := s.imports(&filter)
			if a.has('json') {
				println(json2.encode(rows))
			} else {
				println('name\tlibrary\tslot\tstub\tdeclaration\tstatus')
				for row in rows {
					println('${row.name}\t${row.library}\t${row.slot}\t${row.stub}\t${row.declaration}\t${row.status}')
				}
			}
		}
		'disasm', 'ir', 'decompile' {
			index := s.select(&name, address, a.has('address'))!
			if a.command == 'disasm' {
				print(s.disassemble(index)!)
			} else if a.command == 'ir' {
				stage := a.option('stage')
				if stage !in ['', 'lifted', 'opt'] {
					return error('supported IR stages: lifted, opt')
				}
				f := s.lifted(index, stage != 'lifted')!
				print(ir.dump(&f))
			} else {
				result := s.decompile(index)!
				if a.has('json') { println(json2.encode(result)) } else { print(result.text) }
			}
		}
		'export' {
			out := a.option('out')
			filter := a.option('name')
			if out.len == 0 { return error('export requires --out PATH') }
			count := s.export(&out, &filter, a.has('single-file'))!
			eprintln('exported ${count} functions to ${out}')
		}
		'strings' {
			filter := a.option('grep')
			if a.has('json') {
				println(json2.encode(s.strings(&filter)))
			} else {
				print(s.strings_tsv(&filter))
			}
		}
		'xrefs', 'callers', 'callees' {
			index := if name.len > 0 { s.select(&name, 0, false)! } else { -1 }
			target := if index >= 0 { s.program.functions[index].address } else { address }
			if a.command != 'xrefs' && index < 0 && !a.has('address') {
				return error('${a.command} requires --function or --address')
			}
			rows := if a.command == 'xrefs' {
				s.xrefs(target, index >= 0 || a.has('address'))
			} else {
				s.call_refs(target, a.command == 'callers')
			}
			if a.has('json') {
				println(json2.encode(rows))
			} else {
				println('function\tname\taddress\ttarget\tkind\twidth')
				for r in rows {
					println('${r.function}\t${r.name}\t${r.address}\t${r.target}\t${r.kind}\t${r.width}')
				}
			}
		}
		'vtables' {
			rows := s.vtables()
			if a.has('json') {
				println(json2.encode(rows))
			} else {
				println('address\tname\tmethods\tstatus')
				for r in rows { println('${r.address}\t${r.name}\t${r.methods.len}\t${r.status}') }
			}
		}
		'classes', 'class' {
			filter := a.option('name')
			rows := s.classes(&filter)
			if a.has('json') {
				println(json2.encode(rows))
			} else {
				println('name\ttype_info\tvtables\tbases\tsource\tstatus')
				for c in rows {
					println('${c.name}\t0x${c.type_info:x}\t${c.vtables.len}\t${c.bases.len}\t${c.source}\t${c.status}')
					if a.command == 'class' {
						for b in c.bases {
							println('  base ${b.name}, offset ${b.offset}, virtual=${b.is_virtual}, ${b.status}')
						}
					}
				}
			}
		}
		'bench', 'selfcheck' {
			timer.restart()
			mut failures := 0
			mut unknown := 0
			mut bytes := 0
			mut matched := 0
			mut skipped := 0
			mut reasons := []string{}
			for start := 0; start < s.program.functions.len; start += 64 {
				end := if start + 64 < s.program.functions.len {
					start + 64
				} else {
					s.program.functions.len
				}
				indices := []int{len: end - start, init: start + index}
				results := s.decompile_many(&indices, jobs)
				for outcome in results {
					if outcome.error.len > 0 {
						eprintln('0x${s.program.functions[outcome.index].address:x}: ${outcome.error}')
						failures++
						continue
					}
					unknown += outcome.result.unknown_effects
					bytes += outcome.result.text.len
					matched += outcome.result.verification.matched
					skipped += outcome.result.verification.skipped
					for reason in outcome.result.verification.skip_reasons {
						if reason !in reasons { reasons << reason }
					}
				}
			}
			println('functions: ${s.program.functions.len}\nload/discovery: ${open_ms} ms\nlift/optimize/emit: ${timer.elapsed().milliseconds()} ms\noutput: ${bytes} bytes\nunknown effects: ${unknown}\nverification failures: ${failures}')
			if seeds > 0 {
				println('IR execution samples matched: ${matched}\nIR execution samples skipped: ${skipped}')
				for reason in reasons { println('  skipped: ${reason}') }
			}
			if failures > 0 { exit(1) }
		}
		'serve' { serve(s, false)! }
		'mcp' { serve(s, true)! }
		else {}
	}
}

struct Info {
	file         string
	format       string
	architecture string
	abi          string
	entry        string
	image_base   string
	file_size    int
	functions    int
	sections     int
	imports      int
	warnings     []string
}

fn project_path(a &Args) string {
	if a.has('dir') { return a.option('dir') }
	if a.has('project') { return a.option('project') }
	return '${a.file}.fdproj'
}

fn run_project(a &Args) ! {
	action := a.positionals[0].clone()
	path := project_path(a)
	bytes := os.read_bytes(a.file)!
	if action == 'init' {
		project.init(&a.file, &path, &bytes)!
		println('created ${path}')
		return
	}
	p := project.load(&path, &bytes, a.has('force'))!
	img := image.parse(bytes.clone())!
	match action {
		'check', 'status' {
			p.validate(img.abi == .win64)!
			println('project: ${path}\nverified: ${p.verified}\nrecords: ${p.records.len}\ndiagnostics: ${p.diagnostics.len}')
			for d in p.diagnostics { eprintln(d) }
			if p.diagnostics.len > 0 { exit(1) }
		}
		'compact' {
			if !a.has('force') { p.validate(img.abi == .win64)! }
			p.compact(a.has('force'))!
			println('compacted ${path}')
		}
		else { return error('unknown project action ${action}') }
	}
}

fn run_annotate(a &Args) ! {
	if a.positionals.len < 2 { return error('annotate requires a subject') }
	path := project_path(a)
	bytes := os.read_bytes(a.file)!
	_ := project.load(&path, &bytes, a.has('force'))!
	img := image.parse(bytes.clone())!
	kind := a.positionals[1].clone()
	if kind == 'types' {
		if a.positionals.len != 2 { return error('annotate types accepts no address') }
		for flag in ['name', 'comment', 'sig', 'type', 'delete', 'by', 'note'] {
			if a.has(flag.clone()) { return error('--${flag} does not apply to type declarations') }
		}
		declaration := a.option('decl')
		if declaration.len == 0 { return error('types requires --decl') }
		project.append_types_for_abi(&path, &declaration, img.abi == .win64)!
		return
	}
	if a.positionals.len != 3 { return error('annotate requires exactly one address') }
	address := project.parse_address(&a.positionals[2])!
	if kind !in ['func', 'line', 'global'] {
		return error('supported subjects: func, line, global, types')
	}
	record := project.Annotation{
		func:    if kind == 'func' { '0x${address:x}' } else { '' }
		line:    if kind == 'line' {
			'0x${address:x}'
		} else {
			''
		}
		global:  if kind == 'global' { '0x${address:x}' } else { '' }
		name:    a.option('name')
		comment: a.option('comment')
		sig:     a.option('sig')
		typ:     a.option('type')
		delete:  a.has('delete')
		by:      a.option('by')
		note:    a.option('note')
	}
	project.append_checked(&path, &record, img.abi == .win64)!
}
