module pipeline

import analysis
import discover
import image

fn demand_summary(present u16, extra u16) analysis.FunctionContract {
	return analysis.FunctionContract{ known: true, params: analysis.ParamShape{ present: present, extra: extra } }
}

fn demand_call(callee int, set u16, constant u16, prepared u16, again u16, forwards u32) DemandRecord {
	return DemandRecord{
		active: true
		uses:   [ResultUse{ callee: callee }]
		extra:  [ExtraUse{
			callee: callee
			masks:  [
				set,
				constant,
				prepared,
				again,
				u16(forwards),
				u16(forwards >> 16),
			]!
		}]
	}
}

fn test_passed_on_parameter_evidence_requires_every_call_and_no_gap() {
	summaries := [demand_summary(1, 14), demand_summary(1, 0), demand_summary(1, 0)]
	records := [DemandRecord{}, demand_call(0, 6, 0, 0, 0, 0), demand_call(0, 2, 12, 0, 0, 0)]
	mut gained := []u16{len: 3}
	passed_on_params(.win64, &summaries, &records, false, mut gained)
	assert gained == [u16(6), 0, 0]
	gap := [DemandRecord{}, demand_call(0, 12, 0, 0, 0, 0), demand_call(0, 12, 0, 0, 0, 0)]
	gained = []u16{len: 3}
	passed_on_params(.win64, &summaries, &gap, true, mut gained)
	assert gained == [u16(0), 0, 0]
	constants := [DemandRecord{}, demand_call(0, 0, 2, 0, 0, 0), demand_call(0, 0, 2, 0, 0, 0)]
	passed_on_params(.win64, &summaries, &constants, true, mut gained)
	assert gained == [u16(0), 0, 0]
}

fn test_separately_compiled_callers_allow_prepared_values_but_not_leftovers() {
	summaries := [demand_summary(1, 14), demand_summary(1, 0), demand_summary(1, 0)]
	records := [DemandRecord{}, demand_call(0, 0, 0, 0, 2, 0), demand_call(0, 0, 0, 2, 0, 0)]
	mut strict := []u16{len: 3}
	mut apart := []u16{len: 3}
	passed_on_params(.win64, &summaries, &records, false, mut strict)
	passed_on_params(.win64, &summaries, &records, true, mut apart)
	assert strict == [u16(0), 0, 0]
	assert apart == [u16(2), 0, 0]
	leftover := [DemandRecord{}, demand_call(0, 2, 0, 0, 0, 0), demand_call(0, 0, 0, 0, 0, 0)]
	apart = []u16{len: 3}
	passed_on_params(.win64, &summaries, &leftover, true, mut apart)
	assert apart == [u16(0), 0, 0]
	one := [DemandRecord{}, demand_call(0, 2, 0, 0, 0, 0), DemandRecord{}]
	passed_on_params(.win64, &summaries, &one, true, mut apart)
	assert apart == [u16(2), 0, 0]
}

fn test_moved_entry_parameter_follows_callee_gain_but_untouched_register_does_not() {
	summaries := [demand_summary(1, 2), demand_summary(1, 0), demand_summary(1, 2),
		demand_summary(0, 0)]
	for apart in [false, true] {
		records := [DemandRecord{}, demand_call(0, 2, 0, 0, 0, 0), demand_call(0, 2, 0, 0, 0, 2 << 4),
			demand_call(2, 0, 0, 0, 0, 0)]
		mut gained := []u16{len: 4}
		passed_on_params(.win64, &summaries, &records, apart, mut gained)
		assert gained == [u16(2), 0, 2, 0]
	}
	untouched := [DemandRecord{}, demand_call(0, 2, 0, 0, 0, 0), demand_call(0, 2, 0, 0, 0, 10 << 4),
		demand_call(2, 0, 0, 0, 0, 0)]
	mut gained := []u16{len: 4}
	passed_on_params(.win64, &summaries, &untouched, true, mut gained)
	assert gained == [u16(2), 0, 0, 0]
}

fn demand_program() discover.Program {
	return discover.Program{
		functions: [discover.Function{ address: 0x1000 }, discover.Function{ address: 0x2000 },
			discover.Function{ address: 0x3000 }]
	}
}

fn test_result_demand_propagates_forwarding_and_keeps_open_callers_unknown() {
	program := demand_program()
	img := image.Image{}
	mut records := [DemandRecord{ active: true },
		DemandRecord{ active: true, uses: [ResultUse{ callee: 0, uses: [.forwarded, .none_]! }] },
		DemandRecord{ active: true, uses: [ResultUse{ callee: 1, uses: [.semantic, .none_]! }] }]
	prints := []bool{len: 3}
	voids := []bool{len: 3}
	slots := []SlotFamily{}
	used := result_demands(&program, &img, &records, &prints, &voids, false, &slots)
	assert used.results[0].int_result == .used_proven
	assert used.results[1].int_result == .used_proven
	assert used.results[2].int_result == .unknown
	assert used.results[0].vector_result == .unused
	records[2].uses = [ResultUse{ callee: 1 }]
	unused := result_demands(&program, &img, &records, &prints, &voids, false, &slots)
	assert unused.results[0].int_result == .unused && unused.results[1].int_result == .unused
	opened := image.Image{ exports: [image.Export{ address: 0x2000 }] }
	unknown := result_demands(&program, &opened, &records, &prints, &voids, false, &slots)
	assert unknown.results[0].int_result == .unknown
	assert unknown.results[1].int_result == .unknown
	records[2].taken = [0]
	taken := result_demands(&program, &img, &records, &prints, &voids, false, &slots)
	assert taken.results[0].int_result == .unknown
}

fn test_virtual_slot_demands_and_conflicting_pointer_votes() {
	program := demand_program()
	img := image.Image{}
	records := [
		DemandRecord{ active: true, kinds: [KindUse{ callee: 2, pointer_args: 3, result: 1 }] },
		DemandRecord{ active: true, kinds: [KindUse{ callee: 2, other_args: 2, result: 2 }] },
		DemandRecord{ active: true },
	]
	slots := [SlotFamily{
		members: [0, 1]
		uses:    [SlotUse{
			caller: 2
			uses:   [
				.semantic,
				.none_,
			]!
		}]
	}]
	prints := []bool{len: 3}
	voids := []bool{len: 3}
	used := result_demands(&program, &img, &records, &prints, &voids, false, &slots)
	assert used.results[0].int_result == .used && used.results[1].int_result == .used
	assert !used.kinds[2].result_pointer && used.kinds[2].parameter_pointers == 1
	proven_void := [false, true, false]
	agreed := result_demands(&program, &img, &records, &prints, &proven_void, true, &slots)
	assert agreed.slot_void == [true, true, false]
	assert agreed.results[0].int_result == .unused
}
