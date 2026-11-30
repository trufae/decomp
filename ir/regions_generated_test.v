module ir

fn test_generated_stress_condition_switch_coverage() {
	mut f := generate_function(25, GenerateConfig{ shape: .stress, blocks: 9, instructions_per_block: 3, abi: .win64 })
	build_ssa(mut f) or { panic(err) }
	optimize(mut f) or { panic(err) }
	prepare_structure(mut f) or { panic('${err}\n${format_ir(&f)}') }
	ast := lower_ast(&f) or { panic('${err}\n${format_ir(&f)}') }
	check_assigned(&ast, true) or { panic(err) }
}
