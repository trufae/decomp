// vtest vflags: -ownership
module pipeline

import analysis
import discover
import image
import ir
import metadata

fn virtual_test_session(writable bool, value u64, ifunc bool) Session {
	mut bytes := []u8{len: 16}
	for i in 0 .. 8 { bytes[i] = u8(value >> (8 * i)) }
	return Session{
		img:      image.Image{
			data:     bytes
			mappings: [image.Mapping{ va: 0x2000, size: 16, file_size: 16, readable: true, writable: writable }]
			pointers: if ifunc {
				[image.PointerSlot{ slot: 0x2000, target: value, ifunc: true }]
			} else {
				[]image.PointerSlot{}
			}
		}
		program:  discover.Program{
			functions: [
				discover.Function{ address: 0x5000, c_name: 'adjustor_thunk' },
				discover.Function{ address: 0x6000, c_name: 'implementation' },
			]
		}
		metadata: metadata.Index{
			classes:      [metadata.Class{ name: 'Widget', ident: 'Widget', size: 8 }]
			class_tables: [metadata.ClassTable{ class: 0, address: 0x2000, len: 1 }]
			slots:        [metadata.ClassSlot{ function: 0x5000, target: 0x6000, kind: .thunk, adjust: -8, owner: 0 }]
			roles:        [metadata.ClassRole{ function: 0x5000, kind: .slot, class: 0, table: 0, slot: 0 }]
		}
	}
}

fn test_virtual_exact_targets_require_loader_final_bytes_and_keep_thunks() {
	v := analysis.VirtualCall{ exact: 0x2000, class_id: 0 }
	for pair in [[false, false], [true, false], [false, true]] {
		s := virtual_test_session(pair[0], 0x5000, pair[1])
		assert s.virtual_target(&v) == if pair[0] || pair[1] { u64(0) } else { u64(0x5000) }
	}
	mismatch := virtual_test_session(false, 0x6000, false)
	assert mismatch.virtual_target(&v) == 0
	s := virtual_test_session(false, 0x5000, false)
	classes := s.class_types()
	mut fact := ir.PresentedVcall{ virtual_: true, slot: v.slot }
	s.fill_virtual_fact(&v, &classes, mut fact)
	assert fact.resolved == 0x5000 && fact.resolved_name == 'adjustor_thunk'
	assert fact.table == 'Widget_vtbl' && fact.slot_name == 'vf0'
	assert fact.vptr_member == 'vt' && fact.object_type == 'Widget'
}

fn test_virtual_presentation_connects_structure_members_tail_keys_and_method_casts() {
	s := virtual_test_session(false, 0x5000, false)
	mut f := ir.new_function('caller', 0x1000, .sysv)
	b := f.add_block(0x1000)
	p := f.append(b, ir.Inst{ op: .entry_reg, bits: 64, reg: 7 })
	vptr := f.append(b, ir.Inst{ op: .load, bits: 64, a: p })
	target := f.append(b, ir.Inst{ op: .load, bits: 64, a: vptr })
	site := f.add_call(ir.CallSite{ indirect: target, args: [p], arg_regs: [7], writes: [0], effects_known: true })
	call := f.append(b, ir.Inst{ op: .call, bits: 64, imm: u64(site) })
	f.set_term(b, ir.Term{ kind: .tail_call, site: site, value: target })
	facts := analysis.Facts{
		interface: analysis.FunctionInterface{
			calls: [
				analysis.CallArguments{ call: call, block: b, target: 0x5000 },
				analysis.CallArguments{ call: -1, block: b, tail: true },
			]
		}
		types:     analysis.TypeFacts{
			views:         [analysis.StructView{ tag: analysis.class_tag(0) }]
			virtual_calls: [
				analysis.VirtualCall{ call: call, block: b, object: p, class_id: 0, exact: 0x2000 },
				analysis.VirtualCall{ call: -1, block: b, object: p, class_id: 0 },
			]
		}
	}
	prepared := Prepared{}
	mut shown := ir.Presentation{ structures: [ir.PresentedStruct{ name: 'Widget', external: true }] }
	s.fill_virtual_presentation(&f, &facts, &prepared, mut shown)
	assert shown.structures[0].vptrs.len == 1
	assert shown.structures[0].vptrs[0].member == 'vt'
	assert shown.structures[0].vptrs[0].slots == ['vf0']
	assert shown.vcalls[call].this_type == 'Widget'
	assert shown.vcalls[call].resolved_name == 'adjustor_thunk'
	assert shown.vcalls[-1].virtual_ && shown.vcalls[-1].resolved == 0
}
