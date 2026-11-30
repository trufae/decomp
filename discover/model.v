// Copyright (c) 2026 fast-decomp contributors and V decomp contributors. MIT license.
module discover

import x86

pub enum End {
	fallthrough
	jump
	branch
	ret
	tail_call
	indirect_jump
	trap
	noreturn
	invalid
}

pub struct Edge {
pub:
	target u64
	kind   string
}

pub struct Block {
pub:
	address      u64
	end_address  u64
	instructions []int
	edges        []Edge
	end          End
}

pub struct Call {
pub:
	caller   u64
	address  u64
	target   u64
	slot     u64
	name     string
	indirect bool
	tail     bool
}

pub struct Reference {
pub:
	function u64
	address  u64
	target   u64
	kind     string
	width    int
}

// A graph owns its instruction and block arenas; subsequent stages borrow it.
pub struct Function {
pub mut:
	address      u64
	size         u64
	name         string
	source       string
	demangled    string
	short_name   string
	c_name       string
	instructions []x86.Instruction
	blocks       []Block
	calls        []Call
	references   []Reference
	diagnostics  []string
	import_thunk bool
	noreturn     bool
}

pub struct Program {
pub mut:
	functions   []Function
	diagnostics []string
}

pub struct Options {
pub:
	extra_entries      []u64
	use_hints          bool = true
	pointer_scan       bool = true
	gap_scan           bool = true
	max_instructions   int  = 100000
	noreturn_addresses map[u64]bool
}

pub fn (p &Program) find_address(address u64) ?int {
	for i in 0 .. p.functions.len {
		f := &p.functions[i]
		if f.address == address { return i }
		for b in f.blocks { if address >= b.address && address < b.end_address { return i } }
	}
	return none
}

pub fn (p &Program) find_name(name &string) !int {
	mut found := -1
	for i in 0 .. p.functions.len {
		f := &p.functions[i]
		if f.name == *name || f.c_name == *name || f.demangled == *name || f.short_name == *name || identifier(&f.name) == *name || 'sub_${f.address:x}' == *name {
			if found >= 0 { return error('ambiguous function ${*name}; select --address') }
			found = i
		}
	}
	if found < 0 { return error('no function named ${*name}') }
	return found
}

pub fn identifier(name &string) string {
	mut out := []u8{cap: name.len + 1}
	for c in name.bytes() {
		if (c >= `a` && c <= `z`) || (c >= `A` && c <= `Z`) || c == `_` || (c >= `0` && c <= `9` && out.len > 0) {
			out << c
		} else {
			out << `_`
		}
	}
	if out.len == 0 { return 'unnamed' }
	return out.bytestr()
}

pub fn default_noreturn(name &string) bool {
	mut n := name.all_before('@')
	if n.starts_with('__imp_') { n = n[6..].clone() }
	return n in ['abort', 'exit', '_exit', '_Exit', 'quick_exit', '__stack_chk_fail',
		'__stack_chk_fail_local', '__assert_fail', '__assert', '__assert_rtn', '_assert', '_wassert',
		'__cxa_throw', '__cxa_rethrow', '__cxa_bad_cast', '__cxa_bad_typeid', '__cxa_pure_virtual',
		'_Unwind_Resume', 'longjmp', '_longjmp', 'siglongjmp', '__longjmp_chk', '__fortify_fail',
		'__chk_fail', 'pthread_exit', 'ExitProcess', 'ExitThread', 'FatalExit', 'RaiseFailFastException',
		'_CxxThrowException', '_invalid_parameter_noinfo_noreturn', 'terminate'] || (n.starts_with('_ZSt') && n.contains('__throw_'))
}
