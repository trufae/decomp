// Copyright (c) 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
// fd-x86/src/sem_str.rs: repeated strings lower to explicit control-flow loops.
module lift

import ir
import x86

struct StringForm {
	kind         int // MOVS, STOS, LODS, SCAS, CMPS
	bits         int
	pointer_bits int
}

fn string_form(ins &x86.Instruction) ?StringForm {
	name := &ins.mnemonic
	kind := if name.starts_with('movs') {
		0
	} else if name.starts_with('stos') {
		1
	} else if name.starts_with('lods') {
		2
	} else if name.starts_with('scas') {
		3
	} else if name.starts_with('cmps') {
		4
	} else {
		return none
	}
	if *name !in ['movsb', 'movsw', 'movsd', 'movsq', 'stosb', 'stosw', 'stosd', 'stosq', 'lodsb',
		'lodsw', 'lodsd', 'lodsq', 'scasb', 'scasw', 'scasd', 'scasq', 'cmpsb', 'cmpsw', 'cmpsd',
		'cmpsq'] {
		return none
	}
	mut pointer_operand := false
	for op in ins.operands {
		if op.kind == .reg && op.reg.root() >= 23 && op.reg.root() <= 54 { return none }
		if op.kind == .memory {
			if op.mem.segment in [.fs, .gs] { return none }
			if op.mem.base in [.rsi, .rdi, .esi, .edi] { pointer_operand = true }
		}
	}
	if !pointer_operand || ins.address_width !in [32, 64] || ins.locked { return none }
	bits := match (*name)[name.len - 1] {
		`b` { 8 }
		`w` { 16 }
		`d` { 32 }
		else { 64 }
	}
	return StringForm{kind, bits, ins.address_width}
}

fn string_read(mut f ir.Function, block int, reg int, bits int, address u64) int {
	value := read_root(mut f, block, reg, 64, address)
	return fit(mut f, block, value, bits, false, address)
}

fn string_write(mut f ir.Function, block int, reg int, value int, address u64) {
	wide := fit(mut f, block, value, 64, false, address)
	set_root(mut f, block, reg, wide, 64, address)
}

fn string_address(mut f ir.Function, block int, reg int, bits int, address u64) int {
	value := string_read(mut f, block, reg, bits, address)
	return fit(mut f, block, value, 64, false, address)
}

fn string_step(mut f ir.Function, block int, form StringForm, address u64) int {
	direction := read_root(mut f, block, 22, 1, address)
	size := u64(form.bits / 8)
	down := constant(mut f, block, u64(0) - size, form.pointer_bits, address)
	up := constant(mut f, block, size, form.pointer_bits, address)
	step := select_value(mut f, block, direction, down, up, form.pointer_bits, address)
	mut a := -1
	mut b := -1
	accumulator := x86.Operand{
		kind:  .reg
		reg:   match form.bits {
			8 { x86.Register.al }
			16 { x86.Register.ax }
			32 { x86.Register.eax }
			else { x86.Register.rax }
		}
		width: form.bits
	}
	match form.kind {
		0 {
			from := string_address(mut f, block, 6, form.pointer_bits, address)
			to := string_address(mut f, block, 7, form.pointer_bits, address)
			value := unary(mut f, block, .load, from, form.bits, address)
			f.append(block, ir.Inst{ op: .store, bits: form.bits, a: to, b: value, address: address })
		}
		1 {
			to := string_address(mut f, block, 7, form.pointer_bits, address)
			value := read_operand(mut f, block, &accumulator, form.bits, address)
			f.append(block, ir.Inst{ op: .store, bits: form.bits, a: to, b: value, address: address })
		}
		2 {
			from := string_address(mut f, block, 6, form.pointer_bits, address)
			value := unary(mut f, block, .load, from, form.bits, address)
			write_operand(mut f, block, &accumulator, value, address)
		}
		3 {
			at := string_address(mut f, block, 7, form.pointer_bits, address)
			a = read_operand(mut f, block, &accumulator, form.bits, address)
			b = unary(mut f, block, .load, at, form.bits, address)
		}
		else {
			first := string_address(mut f, block, 6, form.pointer_bits, address)
			second := string_address(mut f, block, 7, form.pointer_bits, address)
			a = unary(mut f, block, .load, first, form.bits, address)
			b = unary(mut f, block, .load, second, form.bits, address)
		}
	}
	if form.kind in [0, 2, 4] {
		old := string_read(mut f, block, 6, form.pointer_bits, address)
		next := binary(mut f, block, .add, old, step, form.pointer_bits, address)
		string_write(mut f, block, 6, next, address)
	}
	if form.kind != 2 {
		old := string_read(mut f, block, 7, form.pointer_bits, address)
		next := binary(mut f, block, .add, old, step, form.pointer_bits, address)
		string_write(mut f, block, 7, next, address)
	}
	if a >= 0 {
		result := binary(mut f, block, .sub, a, b, form.bits, address)
		carry := constant(mut f, block, 0, 1, address)
		arithmetic_flags(mut f, block, a, b, carry, result, true, false, form.bits, address)
		return binary(mut f, block, .eq, a, b, 1, address)
	}
	return -1
}

// Returns the block where lifting of the next machine instruction continues.
fn lift_string(mut f ir.Function, block int, ins &x86.Instruction) ?int {
	form := string_form(ins)?
	if !ins.rep && !ins.repne {
		string_step(mut f, block, form, ins.address)
		return block
	}
	head := synthetic_block(mut f)
	body := synthetic_block(mut f)
	exit := synthetic_block(mut f)
	if form.pointer_bits == 32 {
		// The count always zero-extends, even for zero iterations. MOVS/STOS
		// additionally zero-extend their pointers on that path (source premise).
		mut roots := [1]
		if form.kind == 0 {
			roots << 6
			roots << 7
		} else if form.kind == 1 {
			roots << 7
		}
		for reg in roots {
			value := string_read(mut f, block, reg, 32, ins.address)
			string_write(mut f, block, reg, value, ins.address)
		}
	}
	f.set_term(block, ir.Term{ kind: .jump, target: head, address: ins.address })
	count := string_read(mut f, head, 1, form.pointer_bits, ins.address)
	zero := constant(mut f, head, 0, form.pointer_bits, ins.address)
	done := binary(mut f, head, .eq, count, zero, 1, ins.address)
	f.set_term(head, ir.Term{ kind: .branch, cond: done, target: exit, other: body, address: ins.address })
	equal := string_step(mut f, body, form, ins.address)
	old_count := string_read(mut f, body, 1, form.pointer_bits, ins.address)
	one := constant(mut f, body, 1, form.pointer_bits, ins.address)
	remaining := binary(mut f, body, .sub, old_count, one, form.pointer_bits, ins.address)
	string_write(mut f, body, 1, remaining, ins.address)
	if equal >= 0 {
		stop := if ins.repne { equal } else { unary(mut f, body, .bit_not, equal, 1, ins.address) }
		f.set_term(body, ir.Term{ kind: .branch, cond: stop, target: exit, other: head, address: ins.address })
	} else {
		f.set_term(body, ir.Term{ kind: .jump, target: head, address: ins.address })
	}
	return exit
}
