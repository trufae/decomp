// Copyright (c) 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
// Scalar, function-local IR adapted from fast-decomp's fd-ir.
module ir

pub enum Abi {
	sysv
	win64
}

pub const register_count = 134

pub enum Op {
	nop
	constant
	undef
	copy
	get_reg
	set_reg
	add
	sub
	mul
	mul_hi_u
	mul_hi_s
	udiv
	sdiv
	urem
	srem
	udiv_wide
	urem_wide
	sdiv_wide
	srem_wide
	fadd
	fsub
	fmul
	fdiv
	fsqrt
	feq
	flt
	fle
	funordered
	sitofp
	fconvert
	fptosi_trunc
	fptosi_round
	band
	bor
	bxor
	shl
	lshr
	ashr
	rol
	ror
	umin
	umax
	smin
	smax
	neg
	bit_not
	eq
	ne
	ult
	ule
	ugt
	uge
	slt
	sle
	sgt
	sge
	zext
	sext
	trunc
	extract
	insert
	concat
	select
	add_carry
	add_overflow
	sub_borrow
	sub_overflow
	load
	store
	call
	unknown
	trap_if
	bswap
	ctz
	clz
	popcount
	parity
}

// Inst is deliberately copyable: no heap-owned data is allocated per instruction.
// An instruction's index in Function.insts is its value ID. a/b/c are value IDs;
// imm is a constant, extract/insert offset, or call/effect site index.
pub struct Inst {
pub mut:
	op      Op
	bits    int = 64
	a       int = -1
	b       int = -1
	c       int = -1
	imm     u64
	reg     int = -1
	address u64
	note    int = -1
}

pub enum TermKind {
	unset
	jump
	branch
	ret
	tail_call
	indirect_jump
	trap
	unreachable
	invalid
}

pub struct Term {
pub mut:
	kind           TermKind
	cond           int = -1
	value          int = -1
	target         int = -1
	other          int = -1
	target_address u64
	address        u64
	note           int = -1
}

pub struct Block implements IClone {
pub mut:
	address      u64
	instructions []int
	term         Term
}

pub struct CallSite implements IClone {
pub mut:
	name     string
	target   u64
	slot     u64
	indirect int = -1
	args     []int
	arg_regs []int
	writes   []int
	likely   bool = true
}

// Unknown instructions remain explicit effects. The decoder supplies the smallest
// known register/memory access sets; unknown is never treated as a pure no-op.
pub struct EffectSite implements IClone {
pub mut:
	name          string
	reads         []int
	writes        []int
	reads_memory  bool
	writes_memory bool
}

pub struct Function implements IClone {
pub mut:
	name        string
	address     u64
	abi         Abi
	entry       int
	insts       []Inst
	blocks      []Block
	notes       []string
	calls       []CallSite
	effects     []EffectSite
	params      []int
	result_bits int = 64
}

pub fn new_function(name string, address u64, abi Abi) Function {
	return Function{ name: name, address: address, abi: abi }
}

pub fn (mut f Function) add_block(address u64) int {
	id := f.blocks.len
	f.blocks << Block{ address: address }
	return id
}

pub fn (mut f Function) append(block int, inst Inst) int {
	assert block >= 0 && block < f.blocks.len
	id := f.insts.len
	f.insts << inst
	f.blocks[block].instructions << id
	return id
}

pub fn (mut f Function) set_term(block int, term Term) {
	assert block >= 0 && block < f.blocks.len
	f.blocks[block].term = term
}

pub fn (mut f Function) add_note(text string) int {
	id := f.notes.len
	f.notes << text
	return id
}

pub fn (mut f Function) add_call(site CallSite) int {
	id := f.calls.len
	f.calls << site
	return id
}

pub fn (mut f Function) add_effect(site EffectSite) int {
	id := f.effects.len
	f.effects << site
	return id
}

pub fn (op Op) arity() int {
	return match op {
		.copy, .set_reg, .neg, .bit_not, .zext, .sext, .trunc, .extract,
		.load, .trap_if, .bswap, .ctz, .clz, .popcount, .parity, .fsqrt,
		.sitofp, .fconvert, .fptosi_trunc, .fptosi_round {
			1
		}
		.add, .sub, .mul, .mul_hi_u, .mul_hi_s, .udiv, .sdiv, .urem, .srem,
		.band, .bor, .bxor, .shl, .lshr, .ashr, .rol, .ror, .umin, .umax, .smin, .smax,
		.eq, .ne, .ult, .ule, .ugt, .uge, .slt, .sle, .sgt, .sge,
		.insert, .concat, .store, .fadd, .fsub, .fmul, .fdiv, .feq, .flt, .fle, .funordered {
			2
		}
		.select, .add_carry, .add_overflow, .sub_borrow, .sub_overflow,
		.udiv_wide, .urem_wide, .sdiv_wide, .srem_wide {
			3
		}
		else { 0 }
	}
}

pub fn (op Op) is_float() bool {
	return op in [.fadd, .fsub, .fmul, .fdiv, .fsqrt, .feq, .flt, .fle, .funordered, .sitofp,
		.fconvert, .fptosi_trunc, .fptosi_round]
}

pub fn (op Op) has_value() bool {
	return op !in [.nop, .set_reg, .store, .unknown, .trap_if]
}

pub fn (op Op) is_pure() bool {
	return op !in [.nop, .get_reg, .set_reg, .load, .store, .call, .unknown, .trap_if]
}

pub fn (op Op) may_trap() bool {
	return op in [.udiv, .sdiv, .urem, .srem, .udiv_wide, .urem_wide, .sdiv_wide, .srem_wide, .load,
		.store, .call, .unknown, .trap_if]
}

pub fn (inst &Inst) operand(index int) int {
	return match index {
		0 { inst.a }
		1 { inst.b }
		2 { inst.c }
		else { -1 }
	}
}

pub fn (f &Function) live_instructions() int {
	mut count := 0
	for inst in f.insts {
		if inst.op != .nop { count++ }
	}
	return count
}

pub fn register_name(reg int) string {
	if reg >= 70 && reg < 134 {
		n := (reg - 70) / 4
		lane := (reg - 70) % 4
		return match lane {
			0 { 'xmm${n}_lo64' }
			1 { 'xmm${n}_hi64' }
			2 { 'ymm${n}_hi_lo64' }
			else { 'ymm${n}_hi_hi64' }
		}
	}
	if reg >= 23 && reg < 39 { return 'xmm${reg - 23}' }
	if reg >= 39 && reg < 55 { return 'ymm${reg - 39}_hi' }
	if reg >= 58 && reg < 66 { return 'st${reg - 58}' }
	return match reg {
		0 { 'rax' }
		1 { 'rcx' }
		2 { 'rdx' }
		3 { 'rbx' }
		4 { 'rsp' }
		5 { 'rbp' }
		6 { 'rsi' }
		7 { 'rdi' }
		8 { 'r8' }
		9 { 'r9' }
		10 { 'r10' }
		11 { 'r11' }
		12 { 'r12' }
		13 { 'r13' }
		14 { 'r14' }
		15 { 'r15' }
		16 { 'cf' }
		17 { 'pf' }
		18 { 'af' }
		19 { 'zf' }
		20 { 'sf' }
		21 { 'of' }
		22 { 'df' }
		55 { 'mxcsr' }
		56 { 'fs_base' }
		57 { 'gs_base' }
		66 { 'x87_cw' }
		67 { 'x87_sw' }
		68 { 'x87_tw' }
		69 { 'avx512_state' }
		else { 'reg_${reg}' }
	}
}

pub fn register_bits(reg int) int {
	if reg >= 16 && reg <= 22 { return 1 }
	if reg >= 23 && reg < 55 { return 128 }
	if reg == 55 { return 32 }
	if reg >= 58 && reg < 66 { return 80 }
	if reg >= 66 && reg < 69 { return 16 }
	if reg == 69 { return 512 }
	return 64
}

pub fn argument_registers(abi Abi) []int {
	return if abi == .win64 { [1, 2, 8, 9] } else { [7, 6, 2, 1, 8, 9] }
}

pub fn caller_saved_registers(abi Abi) []int {
	mut out := if abi == .win64 {
		[0, 1, 2, 8, 9, 10, 11, 16, 17, 18, 19, 20, 21]
	} else {
		[0, 1, 2, 6, 7, 8, 9, 10, 11, 16, 17, 18, 19, 20, 21]
	}
	for n in 0 .. 16 {
		if abi == .sysv || n < 6 {
			out << 70 + n * 4
			out << 71 + n * 4
		}
		out << 72 + n * 4
		out << 73 + n * 4
	}
	for reg in 58 .. 66 { out << reg }
	out << 67
	out << 68
	out << 69
	return out
}

pub fn candidate_argument_registers(abi Abi) []int {
	mut out := argument_registers(abi)
	for n in 0 .. if abi == .sysv { 8 } else { 4 } { out << 70 + 4 * n }
	return out
}
