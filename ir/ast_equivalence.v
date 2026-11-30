// Copyright (c) 2026 Dimitri Fourny and V decomp contributors. MIT license.
// fd-emit/check.rs: compare the IR with independently executed statements.
module ir

fn ast_step_limit(steps int) int {
	return if steps > 0x1fffffff { 0x7fffffff } else { steps * 4 }
}

pub fn check_ast_equivalent(f &Function, ast &AstProgram, options &EquivOptions, immutable &ConstMemory) !EquivStats {
	verify(f)!
	check_ast(ast)!
	if options.runs < 0 || options.step_limit < 1 { return error('invalid AST equivalence limits') }
	mut seeds := EquivRng{ state: options.seed }
	mut stats := EquivStats{}
	for run in 0 .. options.runs {
		seed := if run == 0 { options.seed } else { seeds.next() }
		mut regs := edge_biased_registers(seed)
		for reg, value in options.entry_values {
			if reg < 0 || reg >= register_count { return error('invalid fixed entry register') }
			regs[reg] = value & width_mask(register_bits(reg))
		}
		eval_options := EvalOptions{ seed: seed, model_effects: true, unknown_memory: true, sample_undef: true, scribble: run % 2 == 1, scribble_skip: options.scribble_skip }
		mut left := evaluate_trace(f, &regs, &map[u64]u8{}, options.step_limit, eval_options, immutable)!
		mut right := evaluate_ast_trace(ast, &regs, &map[u64]u8{}, ast_step_limit(options.step_limit), eval_options, immutable)!
		mut endless := false
		if left.step_limited() && !right.step_limited() {
			left = evaluate_trace(f, &regs, &map[u64]u8{}, one_sided_limit(right.steps, f, options.step_limit), eval_options, immutable)!
			endless = left.step_limited()
			if endless && right.events.len > 0 { right.events.pop() }
		} else if right.step_limited() && !left.step_limited() {
			right = evaluate_ast_trace(ast, &regs, &map[u64]u8{}, ast_step_limit(one_sided_limit(left.steps, &ast.function, options.step_limit)), eval_options, immutable)!
			endless = right.step_limited()
			if endless && left.events.len > 0 { left.events.pop() }
		}
		limited := left.step_limited() || right.step_limited()
		if limited {
			a := left.events.len - int(left.step_limited())
			b := right.events.len - int(right.step_limited())
			common := if a < b { a } else { b }
			left.events.trim(common)
			right.events.trim(common)
		}
		for trace in [&left, &right] {
			for event in trace.events {
				if event.kind == .malformed { return error('AST run ${run}: ${event.detail}') }
			}
		}
		if difference := left.first_difference(&right, &options.compare) {
			return error('AST run ${run} seed 0x${seed:x}: ${difference}')
		}
		if endless { return error('AST run ${run}: only one representation terminates') }
		stats.runs++
		stats.events += u64(left.events.len)
		if limited { stats.step_limited++ }
	}
	return stats
}
