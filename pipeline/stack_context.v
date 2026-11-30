// Copyright (c) 2026 Dimitri Fourny and V decomp contributors. MIT license.
// fd-pipeline/context.rs: stack-protector evidence and unnamed MSVC helpers.
module pipeline

import analysis
import x86

fn canary_check_name(name &string) bool {
	plain := name.all_before('@')
	return plain in ['__stack_chk_fail', '__stack_chk_fail_local', '__security_check_cookie',
		'___security_check_cookie', '__report_gsfailure']
}

fn (s &Session) code_cookie_checks() []u64 {
	mut checks := []u64{}
	if s.img.security_cookie == 0 || s.img.arch != .x86_64 { return checks }
	for function in s.program.functions {
		if function.import_thunk { continue }
		span := s.img.file_span(function.address) or { continue }
		length := if span.size < 15 { span.size } else { 15 }
		bytes := s.img.bytes_at(function.address, u64(length)) or { continue }
		first := x86.decode(&bytes, function.address) or { continue }
		if first.mnemonic != 'cmp' || first.visible_count != 2 || first.operands.len < 2 {
			continue
		}
		left := first.operands[0]
		right := first.operands[1]
		if left.kind == .reg && left.reg == .rcx && left.width == 64 && right.kind == .memory && right.width == 64 && right.mem.base == .rip && right.mem.has_absolute && right.mem.absolute == s.img.security_cookie {
			checks << function.address
		}
	}
	return checks
}

fn (s &Session) canary_context(mut inputs AnalysisInputs) {
	mut sources := []analysis.CanarySource{}
	mut checks := map[u64]bool{}
	if s.img.abi == .sysv {
		sources << analysis.CanarySource{ kind: .tls, base_register: 56, address: 0x28 }
	}
	if s.img.security_cookie != 0 {
		sources << analysis.CanarySource{ kind: .global, address: s.img.security_cookie }
	}
	for imported in s.img.imports {
		plain := imported.name.all_before('@')
		if canary_check_name(&plain) {
			if imported.slot != 0 { checks[imported.slot] = true }
			if imported.stub != 0 { checks[imported.stub] = true }
		}
		if plain in ['__stack_chk_guard', '___stack_chk_guard'] && imported.slot != 0 {
			sources << analysis.CanarySource{ kind: .indirect, address: imported.slot }
		}
	}
	for address, slot in s.img.import_stubs { if slot in checks { checks[address] = true } }
	for symbol in s.img.symbols {
		if symbol.name in ['__stack_chk_guard', '__security_cookie', '___security_cookie'] {
			sources << analysis.CanarySource{ kind: .global, address: symbol.address }
		}
		if symbol.name == '.refptr.__stack_chk_guard' {
			sources << analysis.CanarySource{ kind: .indirect, address: symbol.address }
		}
		if canary_check_name(&symbol.name) { checks[symbol.address] = true }
	}
	for function in s.program.functions {
		if canary_check_name(&function.name) { checks[function.address] = true }
		if function.import_thunk {
			for call in function.calls {
				if call.target in checks || call.slot in checks { checks[function.address] = true }
			}
		}
	}
	for address in s.code_cookie_checks() { checks[address] = true }
	mut addresses := checks.keys()
	addresses.sort()
	mut unique := []analysis.CanarySource{}
	for source in sources { if source !in unique { unique << source } }
	inputs.stack = analysis.StackContext{ canary_sources: unique, canary_checks: addresses }
}
