// Copyright (c) 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
// The staged public analysis driver translated from fd-analysis/src/lib.rs.
module analysis

import ir

// refresh_interface re-reads snapshot operands after simplification. Metadata
// never keeps an instruction alive or invents a value for an unread parameter.
pub fn refresh_interface(f &ir.Function, frame &FrameInfo, mut iface FunctionInterface) {
	mut calls := []CallArguments{}
	for call in iface.calls {
		if call.tail {
			if call.block < 0 || call.block >= f.blocks.len || f.blocks[call.block].term.kind != .tail_call {
				continue
			}
		} else if call.call < 0 || call.call >= f.insts.len || f.insts[call.call].op != .call {
			continue
		}
		calls << call
		for index in call.args_start .. call.args_start + call.args_len {
			if iface.args[index].loc.kind == .register {
				if iface.args[index].unread && iface.args[index].value < 0 { continue }
				iface.args[index].value = call_snapshot(f, call.call, call.block, iface.args[index].loc.reg)
			} else if iface.args[index].store >= 0 {
				mut value := -1
				for arg in frame.stack_args {
					if arg.store == iface.args[index].store {
						value = arg.value
						break
					}
				}
				iface.args[index].value = value
			} else {
				iface.args[index].value = resolved(f, iface.args[index].value)
			}
		}
	}
	iface.calls = calls
}

// analyze preserves value IDs through all stages. Callers that need a checker
// boundary may invoke the same three public stages separately.
pub fn analyze(mut f ir.Function, ctx &Context) !Facts {
	ir.optimize(mut f)!
	mut frame := analyze_stack(mut f, &ctx.stack)!
	if frame.stats.changed {
		ir.optimize(mut f)!
		refresh_frame(&f, mut frame)!
	}
	mut iface := analyze_interface(mut f, &frame, &ctx.interface)!
	if iface.stats.changed {
		ir.optimize(mut f)!
		refresh_frame(&f, mut frame)!
		refresh_interface(&f, &frame, mut iface.interface)
	}
	types := analyze_types(&f, &frame, &iface.interface, &ctx.interface, &ctx.types, mut iface.contract)!
	return Facts{ frame: frame, contract: iface.contract, interface: iface.interface, types: types, interface_stats: iface.stats }
}
