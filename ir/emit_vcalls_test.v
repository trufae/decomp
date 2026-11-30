// vtest vflags: -ownership
module ir

import os

fn vcall_test_function() Function {
	mut f := new_function('dispatch', 0x1000, .sysv)
	b := f.add_block(0x1000)
	p := f.append(b, Inst{ op: .entry_reg, bits: 64, reg: 7 })
	c := f.append(b, Inst{ op: .constant, bits: 64, imm: 24 })
	object := f.append(b, Inst{ op: .add, bits: 64, a: p, b: c })
	vt := f.append(b, Inst{ op: .load, bits: 64, a: object })
	index := f.append(b, Inst{ op: .constant, bits: 64, imm: 8 })
	address := f.append(b, Inst{ op: .add, bits: 64, a: vt, b: index })
	target := f.append(b, Inst{ op: .load, bits: 64, a: address })
	site := f.add_call(CallSite{ indirect: target, args: [p], arg_regs: [7], writes: [0], effects_known: true })
	call := f.append(b, Inst{ op: .call, bits: 64, imm: u64(site) })
	f.set_term(b, Term{ kind: .ret, value: call })
	return f
}

fn vcall_test_presentation() Presentation {
	return Presentation{
		value_types: {
			0: TypeHint{ kind: .pointer, bits: 64, structure: 0, name: 'Derived' }
		}
		structures:  [PresentedStruct{
			name:     'Derived'
			external: true
			vptrs:    [PresentedVptr{
				offset: 24
				member: 'B_base.vt'
				table:  'B_vtbl'
				slots:  [
					'vf0',
					'vf1',
				]
			}]
		}]
		vcalls:      {
			7: PresentedVcall{ virtual_: true, slot: 1, table: 'B_vtbl', slot_name: 'vf1' }
		}
	}
}

fn test_virtual_callees_keep_materialized_target_and_vptr_reads() {
	f := vcall_test_function()
	shown := vcall_test_presentation()
	mut inlined := []bool{len: f.insts.len, init: true}
	inlined[0] = false
	inlined[3] = false
	inlined[6] = false
	cached := presented_callee(&f, 7, 6, &inlined, &shown) or { panic('cached call missing') }
	assert cached.text.contains('(v6)') && cached.text.contains('B_vtbl::vf1')
	assert !cached.text.contains('B_base') && !cached.resolved
	read := presented_vtable_read(&f, 5, &inlined, &shown) or { panic('slot read missing') }
	assert read.contains('struct B_vtbl') && read.contains('(v3)') && read.contains('->vf1')
	assert !read.contains('B_base')
	inlined[6] = true
	table_call := presented_callee(&f, 7, 6, &inlined, &shown) or { panic('cached vptr missing') }
	assert table_call.text.contains('(v3)') && table_call.text.contains('->vf1')
	inlined[3] = true
	object_call := presented_callee(&f, 7, 6, &inlined, &shown) or { panic('class call missing') }
	assert object_call.text.contains('B_base.vt->vf1')
	direct_read := presented_vtable_read(&f, 2, &inlined, &shown) or { panic('vptr read missing') }
	assert direct_read.contains('B_base.vt') && !direct_read.contains('->vf1')
	compile_vcall_expressions(&cached.text, &table_call.text, &object_call.text)
	text := emit_with(&f, &shown)
	assert text.contains('B_base.vt->vf1')
}

fn compile_vcall_expressions(cached &string, table &string, object &string) {
	dir := os.join_path(os.vtmp_dir(), 'decomp_vcall_${os.getpid()}')
	os.mkdir_all(dir) or { panic(err) }
	defer { os.rmdir_all(dir) or {} }
	file := os.join_path(dir, 'test.c')
	binary := os.join_path(dir, 'test')
	source := '#include <stdint.h>\n#include <stddef.h>\nstruct B_vtbl { uint64_t (*vf0)(); uint64_t (*vf1)(); };\nstruct B { struct B_vtbl *vt; };\nstruct Derived { uint8_t pad[24]; struct B B_base; };\nstatic uint64_t first(uint64_t p) { (void)p; return 11; }\nstatic uint64_t second(uint64_t p) { (void)p; return 22; }\nint main(void) { struct B_vtbl before = { first, first }, after = { second, second }; struct Derived value = { .B_base = { &before } }; uint64_t v0 = (uint64_t)(uintptr_t)&value, v3 = (uint64_t)(uintptr_t)&before, v6 = (uint64_t)(uintptr_t)first; value.B_base.vt = &after; if (${*cached}(v0) != 11) return 1; if (${*table}(v0) != 11) return 2; if (${*object}(v0) != 22) return 3; return 0; }\n'
	os.write_file(file, source) or { panic(err) }
	compiled := os.exec(['cc', '-std=gnu11', '-Wall', '-Wextra', '-Werror', file.clone(), '-o',
		binary.clone()])
	assert compiled.exit_code == 0, compiled.output
	ran := os.exec([binary])
	assert ran.exit_code == 0, ran.output
}

fn test_generic_virtual_shape_checks_and_proven_targets() {
	f := vcall_test_function()
	mut inlined := []bool{len: f.insts.len, init: true}
	inlined[0] = false
	mut shown := Presentation{
		vcalls: {
			7: PresentedVcall{ virtual_: true, slot: 1 }
		}
	}
	object := presented_callee(&f, 7, 6, &inlined, &shown) or { panic('generic object call missing') }
	assert object.text.starts_with('VCALL(')
	inlined[3] = false
	table := presented_callee(&f, 7, 6, &inlined, &shown) or { panic('generic table call missing') }
	assert table.text == 'VTCALL(v3, 1)'
	shown.vcalls[7] = PresentedVcall{ virtual_: true, slot: 2 }
	if _ := presented_callee(&f, 7, 6, &inlined, &shown) {
		assert false, 'mismatched slot must remain an ordinary indirect call'
	}
	shown.vcalls[7] = PresentedVcall{ virtual_: true, slot: 1, resolved: 0x1234, resolved_name: 'adjustor_thunk' }
	resolved := presented_callee(&f, 7, 6, &inlined, &shown) or { panic('proven target missing') }
	assert resolved.text == 'adjustor_thunk' && resolved.resolved
	shown.vcalls[7] = PresentedVcall{ virtual_: true, slot: 1, resolved: 0x1234, resolved_name: 'bad;name' }
	fallback := presented_callee(&f, 7, 6, &inlined, &shown) or { panic('target address fallback missing') }
	assert fallback.text == 'sub_1234'
}

fn test_method_receiver_casts_preserve_width_register_and_project_types() {
	f := vcall_test_function()
	inlined := []bool{len: f.insts.len}
	shown := Presentation{
		vcalls: {
			7: PresentedVcall{ this_type: 'Derived' }
		}
	}
	arg := PresentedArgument{ value: 0, bits: 64, reg: 7, typ: TypeHint{ bits: 64 } }
	call := PresentedCall{ args: [arg.clone()] }
	cast := shown_call_arguments(&f, 7, &call, &inlined, &shown)
	assert cast == ['(struct Derived *)(uintptr_t)(v0)']
	for other in [PresentedArgument{ ...arg, bits: 32 }, PresentedArgument{ ...arg, reg: 6 },
		PresentedArgument{ ...arg, unread: true },
		PresentedArgument{ ...arg, typ: TypeHint{ kind: .pointer, bits: 64, spelling: 'void *' } }] {
		other_call := PresentedCall{ args: [other.clone()] }
		if _ := presented_receiver(&f, 7, &other_call, &inlined, &shown) {
			assert false, 'receiver cast must not override unrelated or asserted arguments'
		}
	}
}

fn test_virtual_member_paths_reject_invalid_or_out_of_range_members() {
	f := vcall_test_function()
	inlined := []bool{len: f.insts.len, init: true}
	shown := Presentation{
		value_types: {
			0: TypeHint{ kind: .pointer, bits: 64, structure: 0 }
		}
		structures:  [PresentedStruct{
			name:  'Derived'
			vptrs: [PresentedVptr{
				offset: 24
				member: 'bad;member'
				table:  'B_vtbl'
				slots:  [
					'vf0',
					'vf1',
				]
			}]
		}]
	}
	if _ := presented_vtable_read(&f, 2, &inlined, &shown) {
		assert false, 'invalid member path accepted'
	}
	empty_component := 'base..vt'
	bad_start := '1bad'
	nested := 'Outer_base.Inner_base.vt'
	assert !vtable_member_path(&empty_component)
	assert !vtable_identifier(&bad_start)
	assert vtable_member_path(&nested)
}

fn test_virtual_load_inlining_preserves_effect_and_trap_order() {
	shown := vcall_test_presentation()
	f := vcall_test_function()
	plain := presentation_inline(&f, &shown)
	assert plain[3] && plain[6]
	for barrier in [Op.store, .unknown, .udiv, .load, .trap_if] {
		mut guarded := f.clone()
		if barrier == .unknown {
			site := guarded.add_effect(EffectSite{ name: 'may_write', writes_memory: true })
			guarded.insert_before(7, Inst{ op: .unknown, imm: u64(site) })
		} else {
			guarded.insert_before(7, Inst{
				op:   barrier
				bits: if barrier == .trap_if {
					1
				} else {
					64
				}
				a:    if barrier == .trap_if { 1 } else { 2 }
				b:    0
			})
		}
		inlined := presentation_inline(&guarded, &shown)
		assert !inlined[3] && !inlined[6], 'crossed ${barrier}'
	}
	mut changed := f.clone()
	changed.insert_before(6, Inst{ op: .store, bits: 64, a: 2, b: 0 })
	cached := presentation_inline(&changed, &shown)
	assert !cached[3] && cached[6]
	callee := presented_callee(&changed, 7, 6, &cached, &shown) or { panic('cached vptr form missing') }
	assert callee.text.contains('(v3)') && !callee.text.contains('B_base')
	mut repeated := f.clone()
	repeated.calls[0].args << 6
	shared := presentation_inline(&repeated, &shown)
	assert !shared[3] && !shared[6]
}

fn test_virtual_load_inlining_supports_tailcalls_but_keeps_resolved_loads() {
	mut f := vcall_test_function()
	f.insts[7] = Inst{ op: .nop }
	f.set_term(0, Term{ kind: .tail_call, site: 0, value: 6 })
	mut shown := vcall_test_presentation()
	shown.vcalls.delete(7)
	shown.vcalls[-1] = PresentedVcall{ virtual_: true, slot: 1, table: 'B_vtbl', slot_name: 'vf1' }
	inlined := presentation_inline(&f, &shown)
	assert inlined[3] && inlined[6]
	shown.vcalls[-1] = PresentedVcall{ virtual_: true, slot: 1, resolved: 0x5000 }
	resolved := presentation_inline(&f, &shown)
	assert !resolved[3] && !resolved[6]
}
