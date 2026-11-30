module pipeline

import analysis
import dataindex
import discover
import image
import ir
import json2
import metadata
import project
import x86

fn test_description_reads_graph_data_class_and_assertion_facts() {
	mut bytes := []u8{len: 64}
	literal := 'hello world'.bytes()
	for i, byte in literal { bytes[i] = byte }
	graph := discover.Function{
		address:      0x1000
		name:         'chosen'
		c_name:       'chosen'
		demangled:    'chosen'
		source:       'user'
		size:         8
		instructions: [x86.Instruction{ address: 0x1000 }]
		calls:        [
			discover.Call{ address: 0x1001, target: 0x1100 },
			discover.Call{ address: 0x1002, indirect: true },
			discover.Call{ address: 0x1003, import_index: 0 },
			discover.Call{ address: 0x1004, target: 0x1100, tail: true },
		]
	}
	annotations := {
		'func:0x1000':    project.Facts{ name: 'chosen', comment: 'description comment' }
		'line:0x1000':    project.Facts{ comment: 'entry comment' }
		'param:0x1000:1': project.Facts{ name: 'head' }
		'global:0x2020':  project.Facts{ name: 'counter', comment: 'global comment' }
	}
	s := Session{
		img:               image.Image{ data: bytes, mappings: [image.Mapping{ va: 0x2000, size: 64, file_size: 64, readable: true }], sections: [image.Section{ address: 0x2000, size: 64, readable: true, kind: .readonly }], symbols: [image.Symbol{ address: 0x2020, size: 8, name: 'old_counter', kind: .object }], imports: [image.Import{ name: 'puts' }] }
		program:           discover.Program{
			functions:  [graph, discover.Function{ address: 0x1100, name: 'callee' },
				discover.Function{ address: 0x1200, name: 'caller' }]
			call_edges: [
				discover.CallEdge{ caller: 0, callee: 1 },
				discover.CallEdge{ caller: 0, callee: 1, tail: true },
				discover.CallEdge{ caller: 2, callee: 0 },
				discover.CallEdge{ caller: 2, callee: 0, tail: true },
			]
		}
		metadata:          metadata.Index{
			classes:   [metadata.Class{ name: 'Widget' }]
			roles:     [
				metadata.ClassRole{ function: 0x1000, class: 0, table: 2, slot: 3 },
				metadata.ClassRole{ function: 0x1000, kind: .structor, class: 0, structor: 0 },
			]
			structors: [metadata.Structor{ function: 0x1000, class: 0, kind: .constructor }]
		}
		annotations:       annotations
		name_replacements: {
			u64(0x1000): NameReplacement{ name: '_Z3foov', source: 'symbol' }
		}
		has_project:       true
		project:           project.Project{
			verified: true
			records:  [
				project.Annotation{ func: '0x1000', name: 'chosen' },
				project.Annotation{ target: project.Subject{ kind: .param, address: 0x1000, index: 1 }, name: 'head' },
			]
		}
	}
	mut extra := analysis.RegisterSet{}
	extra.insert(6)
	analyzed := Analyzed{ function: ir.new_function('chosen', 0x1000, .sysv), facts: analysis.Facts{ interface: analysis.FunctionInterface{ params_extra: extra, params_extra_why: 3 } } }
	prepared := Prepared{
		names:     PresentationNames{
			globals: {
				u64(0x2020): 'counter_rendered'
			}
		}
		data_uses: [[
			dataindex.Use{ va: 0x2000, kinds: dataindex.address },
			dataindex.Use{ va: 0x2020, kinds: dataindex.read | dataindex.write, widths: 8 },
		]]
	}
	shown := ir.Presentation{ function_name: 'chosen', has_interface: true, params: [ir.PresentedParameter{ reg: 7, name: 'head', typ: ir.TypeHint{ kind: .pointer, bits: 64 } }], result: ir.TypeHint{ kind: .void_ } }
	messages := ['test diagnostic']
	description := s.describe(0, &analyzed, &prepared, &shown, &shown, &messages)
	assert description.address == '0x1000' && description.size == 8 && description.instructions == 1
	assert (description.name_source or { '' }) == 'user'
	old := description.replaces or { panic('missing replaced name') }
	assert old.name == '_Z3foov' && old.source == 'symbol'
	assert description.signature.text == 'void chosen(void * head)'
	assert description.signature.params[0].status == 'asserted'
	assert description.signature.params[0].location == 'rdi'
	assert description.signature.params_list.status == 'at least these'
	assert description.signature.params_list.also_read == ['rsi']
	assert description.signature.params_list.also_read_by == ['indirect call', 'call without a summary']
	result := description.signature.result or { panic('missing void result') }
	assert result.void_ && result.location == none
	assert description.callees.len == 4 && description.callees[0].kind == 'call'
	assert description.callees[1].kind == 'indirect' && description.callees[2].kind == 'import'
	assert description.callees[3].kind == 'tail'
	assert description.callers.len == 1 && (description.callers[0].name or { '' }) == 'caller'
	assert description.strings.len == 1 && description.strings[0].text == 'hello world'
	assert description.globals.len == 1 && description.globals[0].name == 'counter_rendered'
	assert description.globals[0].name_source == 'user' && description.globals[0].kinds == [
		'read',
		'write',
	]
	assert description.classes.len == 2 && description.classes[0].role == 'slot'
	assert (description.classes[0].slot or { -1 }) == 3 && description.classes[1].role == 'constructor'
	assert description.project.line_comments[0].comment == 'entry comment'
	assert description.project.assertions.len == 2
	assert description.diagnostics.len == 1 && description.diagnostics[0].code == 'Analysis'
	encoded := json2.encode(description.clone())
	decoded := json2.decode[map[string]json2.Any](encoded)!
	assert decoded['demangled']!.str() == 'chosen'
}

fn test_description_signature_assertions_and_unknown_result_are_distinct() {
	f := ir.new_function('target', 0x1000, .win64)
	shown := ir.Presentation{ has_interface: true, function_name: 'target', params: [ir.PresentedParameter{ stack: true, offset: 40, name: 'stack_arg', typ: ir.TypeHint{ bits: 32 }, likely: true }], result: ir.TypeHint{ bits: 64 }, result_likely: true }
	s := Session{}
	iface := analysis.FunctionInterface{ params_evidence: .likely }
	guessed := s.describe_signature(&f, &iface, &shown)
	assert guessed.source == 'analysis' && guessed.params[0].status == 'likely'
	assert guessed.params[0].location == 'stack+0x28'
	assert guessed.params_list.status == 'likely' && guessed.result == none
	asserted_session := Session{
		annotations: {
			'func:0x1000': project.Facts{ sig: 'void target(void)' }
		}
	}
	void_shown := ir.Presentation{ has_interface: true, function_name: 'target', result: ir.TypeHint{ kind: .void_ } }
	asserted := asserted_session.describe_signature(&f, &iface, &void_shown)
	assert asserted.source == 'project' && asserted.params_list.status == 'asserted'
	result := asserted.result or { panic('missing asserted result') }
	assert result.void_ && result.status == 'asserted'
}

fn test_json_description_and_utf8_pages_preserve_independent_owned_facts() {
	r := Result{ text: 'aπb', structurally_valid: true, description: DecompileDescription{ address: '0x1234', name: 'sample', c_name: 'sample', signature: DescribedSignature{ text: 'void sample(void)' } } }
	all := r.json()
	assert all.contains('"text":"aπb"') && all.contains('"name_source":null')
	assert all.contains('"result":null') && all.contains('"verification":')
	first := r.page_json(0, 2)!
	assert first.contains('"text":"a"') && first.contains('"next_offset":1')
	second := r.page_json(1, 2)!
	assert second.contains('"text":"π"') && second.contains('"next_offset":3')
	assert second.contains('"signature":{"text":"void sample(void)"')
	if _ := r.page_json(2, 2) {
		assert false, 'accepted a split UTF-8 offset'
	}
	if _ := r.page_json(1, 1) {
		assert false, 'accepted a byte count too small for a character'
	}
	assert r.text == 'aπb' && r.description.signature.text == 'void sample(void)'
}

fn test_description_alternates_import_and_tail_call_owners() {
	s := Session{
		img:     image.Image{
			imports: [image.Import{ name: 'calloc' }, image.Import{ name: 'strncpy' }]
		}
		program: discover.Program{
			functions: [
				discover.Function{
					address: 0x1000
					calls:   [
						discover.Call{ address: 0x1001, import_index: 0 },
						discover.Call{ address: 0x1002, target: 0x2000, tail: true },
						discover.Call{ address: 0x1003, import_index: 1 },
					]
				},
				discover.Function{ address: 0x2000, name: 'cold' },
			]
		}
	}
	mut description := DecompileDescription{}
	s.describe_calls(0, mut description)
	assert description.callees.len == 3
	assert (description.callees[0].name or { '' }) == 'calloc'
	assert (description.callees[1].name or { '' }) == 'cold'
	assert (description.callees[2].name or { '' }) == 'strncpy'
}
