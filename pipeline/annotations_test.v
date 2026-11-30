module pipeline

import discover
import image
import project
import x86

fn annotated_function(address u64, displacement u8, immediate u8) discover.Function {
	bytes := [[u8(0x48), 0x8b, 0x05, displacement, 0, 0, 0], [u8(0x48), 0x83, 0xc0, immediate],
		[u8(0xc3)]]
	mut instructions := []x86.Instruction{}
	mut cursor := address
	for raw in bytes {
		instruction := x86.decode(&raw, cursor) or { panic(err) }
		cursor += u64(instruction.length)
		instructions << instruction
	}
	return discover.Function{
		address:      address
		size:         cursor - address
		instructions: instructions
		blocks:       [discover.Block{
			address:      address
			end_address:  cursor
			instructions: [
				0,
				1,
				2,
			]
			end:          .ret
		}]
	}
}

fn test_fingerprints_ignore_links_but_preserve_small_constants() {
	a := annotated_function(0x1000, 0x30, 7)
	b := annotated_function(0x9000, 0x70, 7)
	c := annotated_function(0x9000, 0x70, 8)
	af, size := function_fingerprint(&a)
	bf, bsize := function_fingerprint(&b)
	cf, _ := function_fingerprint(&c)
	assert af.len == 16 && af == bf && af != cf
	assert size == 12 && size == bsize
	mut reordered := a.clone()
	reordered.instructions.reverse_in_place()
	rf, rsize := function_fingerprint(&reordered)
	assert rf == af && rsize == size
}

fn test_annotations_bind_only_exact_subjects_and_stamp_functions() {
	s := Session{
		img:     image.Image{
			mappings: [
				image.Mapping{ va: 0x1000, size: 0x100, executable: true },
				image.Mapping{ va: 0x2000, size: 0x100, writable: true },
			]
		}
		program: discover.Program{ functions: [annotated_function(0x1000, 0x30, 7)] }
	}
	record := s.bind_annotation(&project.Annotation{ target: project.Subject{ kind: .param, address: 0x1000, index: 1 }, name: 'value' })!
	assert record.fp.len == 16 && (record.size or { u64(0) }) == 12
	line := s.bind_annotation(&project.Annotation{ line: '0x1007', comment: 'addition' })!
	assert line.fp == record.fp
	for subject in [project.Subject{ kind: .func, address: 0x1001 },
		project.Subject{ kind: .line, address: 0x1008 },
		project.Subject{ kind: .global, address: 0x1000 },
		project.Subject{ kind: .global, address: 0x9999 }] {
		if _ := s.bind_annotation(&project.Annotation{ target: subject, comment: 'bad subject' }) {
			assert false, 'invalid annotation subject was bound'
		}
	}
	global := s.bind_annotation(&project.Annotation{ global: '0x2008', name: 'data' })!
	assert global.fp.len == 0
	deleted := s.bind_annotation(&project.Annotation{ func: '0xdead', delete: true })!
	assert deleted.delete
}

fn test_asserted_signature_never_becomes_a_sound_machine_contract() {
	s := Session{
		program:     discover.Program{ functions: [annotated_function(0x1000, 0x30, 7)] }
		annotations: {
			'func:0x1000': project.Facts{ sig: 'void incorrect(void)' }
		}
		has_project: true
	}
	inputs := s.analysis_inputs()!
	assert inputs.own.len == 0 && inputs.own_types.len == 0
	assert inputs.prototypes.len == 0 && inputs.prototype_types.len == 0
}
