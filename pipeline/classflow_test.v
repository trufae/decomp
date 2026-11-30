module pipeline

import analysis

fn flow_test_context() ClassFlowContext {
	return ClassFlowContext{
		primary_bases:     [-1, 0, 0]
		sizes:             [u32(16), 40, 24]
		slots:             [
			1,
			3,
			2,
		]
		polymorphic:       [true, true, true]
		functions:         {
			u64(100): 0
			200:      1
			300:      2
		}
		known_callers:     [true, true, true]
		method_candidates: [false, false, false]
		globals:           {
			u64(0x1000): u64(0)
		}
	}
}

fn test_flow_calls_returns_and_primary_base_join() {
	ctx := flow_test_context()
	mut facts := []analysis.TypeFacts{len: 3}
	facts[0].flow_locals = [analysis.FlowLocal{ value: 1, class_id: 1 },
		analysis.FlowLocal{ value: 2, class_id: 2 }]
	facts[0].flow = [analysis.FlowFact{ value: 1, kind: .argument, callee: 200 },
		analysis.FlowFact{ value: 2, kind: .argument, callee: 200 }]
	facts[1].flow_locals = [analysis.FlowLocal{ value: 3, printed: true, signature: true, extent: 16 }]
	facts[1].flow = [analysis.FlowFact{ value: 3, kind: .parameter },
		analysis.FlowFact{ value: 3, kind: .return_ }]
	facts[2].flow_locals = [analysis.FlowLocal{ value: 4, printed: true, virtual_calls: 1 }]
	facts[2].flow = [analysis.FlowFact{ value: 4, kind: .result, callee: 200 }]
	result := solve_class_flow(&facts, &ctx)
	assert result.of(1)[3] == 0
	assert result.of(1)[-1] == 0
	assert result.of(2)[4] == 0
	assert result.stats.params == 1
	assert result.stats.capped == 0
}

fn test_unknown_second_phase_withdraws_call_guess() {
	ctx := flow_test_context()
	mut facts := []analysis.TypeFacts{len: 2}
	facts[0].flow_locals = [analysis.FlowLocal{ value: 1, class_id: 1 },
		analysis.FlowLocal{ value: 2 }]
	facts[0].flow = [analysis.FlowFact{ value: 1, kind: .argument, callee: 200 },
		analysis.FlowFact{ value: 2, kind: .fresh },
		analysis.FlowFact{ value: 2, kind: .argument, callee: 200 }]
	facts[1].flow_locals = [analysis.FlowLocal{ value: 3, printed: true, signature: true }]
	facts[1].flow = [analysis.FlowFact{ value: 3, kind: .parameter }]
	result := solve_class_flow(&facts, &ctx)
	assert result.of(1).len == 0
	assert result.stats.params_conflict == 1
	assert result.stats.rounds_total > result.stats.rounds_phase1
}

fn test_fields_globals_frame_and_pointee_roundtrip() {
	ctx := flow_test_context()
	mut facts := []analysis.TypeFacts{len: 3}
	facts[0].flow_locals = [analysis.FlowLocal{ value: 1, class_id: 1 },
		analysis.FlowLocal{ value: 2, class_id: 2 },
		analysis.FlowLocal{ value: 3, printed: true, signature: true }]
	facts[0].flow = [
		analysis.FlowFact{ value: 2, kind: .store, object: 1, offset: 8 },
		analysis.FlowFact{ value: 2, kind: .global_store, address: 0x1000 },
		analysis.FlowFact{ value: 2, kind: .frame_store, offset: -16 },
		analysis.FlowFact{ value: 3, kind: .frame_load, offset: -16 },
		analysis.FlowFact{ value: 3, kind: .argument, callee: 200 },
		analysis.FlowFact{ value: 1, kind: .argument_field, callee: 300, offset: 8 },
	]
	facts[1].flow_locals = [analysis.FlowLocal{ value: 4, class_id: 1 },
		analysis.FlowLocal{ value: 5, printed: true, signature: true },
		analysis.FlowLocal{ value: 6, printed: true, signature: true }]
	facts[1].flow = [analysis.FlowFact{ value: 5, kind: .load, object: 4, offset: 8 },
		analysis.FlowFact{ value: 6, kind: .global_load, address: 0x1000 }]
	facts[2].flow_locals = [analysis.FlowLocal{ value: 7 },
		analysis.FlowLocal{ value: 8, printed: true, signature: true }]
	facts[2].flow = [analysis.FlowFact{ value: 7, kind: .parameter },
		analysis.FlowFact{ value: 8, kind: .load, object: 7 }]
	result := solve_class_flow(&facts, &ctx)
	assert result.of(0)[3] == 2
	assert result.of(1)[5] == 2 && result.of(1)[6] == 2
	assert result.of(2)[8] == 2
	assert result.fields == [FlowField{0, 8, 2}]
	assert result.stats.derefs > 0
}

fn test_virtual_and_global_code_results_and_invalidation() {
	mut ctx := flow_test_context()
	ctx.methods = [FlowMethod{0, 0, 0, 0}]
	ctx.globals = {
		u64(0x1000): u64(100)
	}
	mut facts := []analysis.TypeFacts{len: 2}
	facts[0].flow_locals = [analysis.FlowLocal{ value: 1, class_id: 1 }]
	facts[0].flow = [analysis.FlowFact{ value: 1, kind: .return_ }]
	facts[1].flow_locals = [analysis.FlowLocal{ value: 2, class_id: 0 },
		analysis.FlowLocal{ value: 3, printed: true, signature: true },
		analysis.FlowLocal{ value: 4, printed: true, signature: true }]
	facts[1].flow = [analysis.FlowFact{ value: 3, kind: .virtual_result, object: 2 },
		analysis.FlowFact{ value: 4, kind: .code_result, address: 0x1000 }]
	result := solve_class_flow(&facts, &ctx)
	assert result.of(1)[3] == 1 && result.of(1)[4] == 1
	facts[0].flow << analysis.FlowFact{ kind: .global_store_other, address: 0x1000 }
	invalid := solve_class_flow(&facts, &ctx)
	assert 4 !in invalid.of(1)
	assert invalid.of(1)[3] == 1
}

fn test_access_extent_narrows_only_unique_fitting_descendant() {
	ctx := flow_test_context()
	mut facts := []analysis.TypeFacts{len: 2}
	facts[0].flow_locals = [analysis.FlowLocal{ value: 1, class_id: 0 }]
	facts[0].flow = [analysis.FlowFact{ value: 1, kind: .argument, callee: 200 }]
	facts[1].flow_locals = [analysis.FlowLocal{ value: 2, printed: true, signature: true, extent: 32 }]
	facts[1].flow = [analysis.FlowFact{ value: 2, kind: .parameter }]
	result := solve_class_flow(&facts, &ctx)
	assert result.of(1)[2] == 1
	assert result.stats.narrowed == 1
	facts[1].flow_locals[0].extent = 20
	ambiguous := solve_class_flow(&facts, &ctx)
	assert ambiguous.of(1).len == 0
	assert ambiguous.stats.downcasts == 1
}
