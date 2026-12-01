module main

import image
import json2
import pipeline
import project
import strconv

fn run_diff(a &Args) ! {
	window := a.has('address')
	if window != a.has('length') { return error('give --address and --length together') }
	address_text := a.option('address')
	length_text := a.option('length')
	address := if window { project.parse_address(&address_text)! } else { u64(0) }
	length := if window { project.parse_address(&length_text)! } else { u64(0) }
	limit := if a.has('max-ranges') { strconv.atoi(a.option('max-ranges'))! } else { 1000 }
	before := image.open(a.positionals[0].clone())!
	after := image.open(a.positionals[1].clone())!
	mut report := pipeline.diff_programs(&before, &after, pipeline.DiffOptions{ relative: a.has('relative'), window: window, address: address, length: length, max_ranges: limit })!
	report.before_file = a.positionals[0].clone()
	report.after_file = a.positionals[1].clone()
	if a.has('json') {
		println(json2.encode(report))
		return
	}
	println('coordinates\t${report.coordinates}')
	println('before\t${json2.encode(report.before_file)}\t${json2.encode(report.before)}')
	println('after\t${json2.encode(report.after_file)}\t${json2.encode(report.after)}')
	if window { println('window\t${report.start}\t${report.end}') }
	println('compared_bytes\t${report.compared_bytes}\nchanged_bytes\t${report.changed_bytes}\nadded_bytes\t${report.added_bytes}\nremoved_bytes\t${report.removed_bytes}\nomitted_byte_ranges\t${report.omitted_byte_ranges}')
	for row in report.byte_ranges {
		println('bytes\t${row.start}\t${row.length}\t${row.before_address}\t${row.after_address}\t${row.before_hex}\t${row.after_hex}')
	}
	for row in report.mappings {
		println('mapping\t${row.status}\t${row.start}\t${row.length}\t${json2.encode(row.before)}\t${json2.encode(row.after)}')
	}
	for row in report.metadata {
		println('metadata\t${row.status}\t${json2.encode(row.item)}')
	}
}
