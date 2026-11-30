module pipeline

import discover

fn test_schedule_normal_recursion_does_not_create_tail_rounds() {
	mut program := discover.Program{}
	program.functions << discover.Function{ address: 0x1000, calls: [discover.Call{ target: 0x2000 }] }
	program.functions << discover.Function{
		address: 0x2000
		calls:   [
			discover.Call{ target: 0x1000 },
			discover.Call{ target: 0x3000 },
		]
	}
	program.functions << discover.Function{ address: 0x3000 }
	schedule := schedule_all(&program)
	assert schedule.component_of[0] == schedule.component_of[1]
	assert schedule.unit_of[0] != schedule.unit_of[1]
	assert !schedule.tail_cycle.any(it)
	assert schedule.unit_of[2] < schedule.unit_of[1]
	assert schedule.batches().len >= 2
}

fn test_schedule_tail_cycles_and_callee_closed_subsets() {
	mut program := discover.Program{}
	program.functions << discover.Function{ address: 0x1000, calls: [discover.Call{ target: 0x2000, tail: true }] }
	program.functions << discover.Function{
		address: 0x2000
		calls:   [
			discover.Call{ target: 0x1000, tail: true },
			discover.Call{ target: 0x3000 },
		]
	}
	program.functions << discover.Function{ address: 0x3000 }
	program.functions << discover.Function{ address: 0x4000 }
	schedule := schedule_closure(&program, &[0])
	assert schedule.unit_of[0] == schedule.unit_of[1]
	assert schedule.tail_cycle[schedule.unit_of[0]]
	assert schedule.unit_of[3] == -1
	assert schedule.critical_path(&[u64(2), 5]) == 7
}

fn test_schedule_deep_graph_uses_no_recursive_tarjan_stack() {
	mut program := discover.Program{}
	for i in 0 .. 2048 {
		calls := if i + 1 < 2048 {
			[discover.Call{ target: 0x1000 + u64(i + 1) * 16 }]
		} else {
			[]discover.Call{}
		}
		program.functions << discover.Function{ address: 0x1000 + u64(i) * 16, calls: calls }
	}
	schedule := schedule_closure(&program, &[0])
	assert schedule.units.len == 2048
	assert schedule.unit_of[2047] == 0
	assert schedule.unit_of[0] == 2047
	assert schedule.critical_path(&[]u64{len: 2048, init: 1}) == 2048
}
