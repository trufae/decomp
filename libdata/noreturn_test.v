// vtest vflags: -ownership
module libdata

fn test_source_plain_rust_function_item_noreturn_names() {
	for symbol, path in {
		'_RNvNtCs8uuN1nrGffB_4core9panicking9panic_fmt':                                 'core::panicking::panic_fmt'
		'_RNvNtCs8uuN1nrGffB_4core9panicking5panic':                                     'core::panicking::panic'
		'_RNvNtCs8uuN1nrGffB_4core6option13unwrap_failed':                               'core::option::unwrap_failed'
		'_RNvNtCs3BN1jqgSbDf_5alloc7raw_vec12handle_error':                              'alloc::raw_vec::handle_error'
		'_RNvNtCsh0g7Hz38UNf_3std7process5abort':                                        'std::process::abort'
		'_RNvNtNtCs8uuN1nrGffB_4core5slice5index16slice_index_fail':                     'core::slice::index::slice_index_fail'
		'_RNvNtNtCs8uuN1nrGffB_4core9panicking11panic_const23panic_const_div_by_zero':   'core::panicking::panic_const::*'
		'_RNvCs5WqGp7zLRnA_7___rustc17rust_begin_unwind':                                '__rustc::rust_begin_unwind'
		'__RNvNtCs8uuN1nrGffB_4core9panicking9panic_fmt':                                'core::panicking::panic_fmt'
		'_RNvNtCs8uuN1nrGffB_4core9panicking9panic_fmt.llvm.123':                        'core::panicking::panic_fmt'
		'_ZN4core9panicking9panic_fmt17h0123456789abcdefE':                              'core::panicking::panic_fmt'
		'__ZN4core9panicking9panic_fmt17h0123456789abcdefE':                             'core::panicking::panic_fmt'
		'_ZN3std7process4exit17hfedcba9876543210E':                                      'std::process::exit'
		'_ZN4core9panicking11panic_const24panic_const_add_overflow17h0123456789abcdefE': 'core::panicking::panic_const::*'
		'_ZN4core9panicking5panic17h0123456789abcdefE.llvm.9':                           'core::panicking::panic'
	} {
		assert rust_symbol_is(&symbol, &path), symbol
	}
	for symbol, path in {
		'_RNvNtCs8uuN1nrGffB_4core9panicking5panic':                                      'core::panicking::panic_fmt'
		'_RNvNtCs8uuN1nrGffB_4core9panicking9panic_fmt':                                  'core::panicking'
		'_RNvNtNtCs8uuN1nrGffB_4core9panicking11panic_const23panic_const_div_by_zero':    'core::panicking::*'
		'_RINvNtCs8uuN1nrGffB_4core9panicking13assert_failedyyEB4_':                      'core::panicking::assert_failed'
		'_RNCNvNtCsh0g7Hz38UNf_3std5alloc8rust_oom0B5_':                                  'std::alloc::rust_oom'
		'_RNvNtCsh0g7Hz38UNf_3std9panicking4HOOKx':                                       'std::panicking::HOOK'
		'_RNvNtCs8uuN1nrGffB_4core9panicking':                                            'core::panicking::panic'
		'_R':                                                                             'core::panicking::panic'
		'':                                                                               'core::panicking::panic'
		'_ZN4core9panicking9panic_fmtE':                                                  'core::panicking::panic_fmt'
		'_ZN4core9panicking9panic_fmt17h0123456789abcdeE':                                'core::panicking::panic_fmt'
		'_ZN4core9panicking9panic_fmt17h0123456789abcdefEx':                              'core::panicking::panic_fmt'
		'_ZN4core9panicking9panic_fmt28_$u7b$$u7b$closure$u7d$$u7d$17h0123456789abcdefE': 'core::panicking::panic_fmt'
		'_ZN4core9panicking99panic':                                                      'core::panicking::panic'
		'_ZN':                                                                            'core'
		'_RNvNtC99999999999999999999999999999core9panicking5panic':                       'core::panicking::panic'
	} {
		assert !rust_symbol_is(&symbol, &path), symbol
	}
	panic_fmt := '_ZN4core9panicking9panic_fmt17h0123456789abcdefE'
	wrong := 'core::panicking::panic'
	module_name := 'core::panicking'
	assert !rust_symbol_is(&panic_fmt, &wrong)
	assert !rust_symbol_is(&panic_fmt, &module_name)
}

fn test_source_runtime_catalogue_and_fp_environment_names() {
	cat := builtin(.sysv_amd64)!
	for symbol in ['_RNvNtCs8uuN1nrGffB_4core9panicking9panic_fmt',
		'_ZN4core9panicking18panic_bounds_check17h0123456789abcdefE',
		'_RNvNtNtCs8uuN1nrGffB_4core9panicking11panic_const23panic_const_div_by_zero',
		'_RNvNtCs3BN1jqgSbDf_5alloc5alloc18handle_alloc_error',
		'_RNvCs5WqGp7zLRnA_7___rustc17rust_begin_unwind', 'rust_begin_unwind', 'runtime.throw',
		'runtime.gopanic'] {
		assert cat.is_noreturn_symbol(&symbol), symbol
	}
	for symbol in ['_RNvNtCsh0g7Hz38UNf_3std9panicking12default_hook', 'runtime.mallocgc', 'main',
		'_ZN4core3fmt5write17h0123456789abcdefE'] {
		assert !cat.is_noreturn_symbol(&symbol), symbol
	}
	writer := 'fesetround@GLIBC_2.2.5'
	reader := 'fegetround'
	assert cat.is_fp_env_writer(&writer)
	assert !cat.is_fp_env_writer(&reader)
	win := builtin(.win64)!
	for symbol in ['abort', '__stack_chk_fail'] {
		assert win.is_noreturn_symbol(&symbol)
	}
	control := '_controlfp'
	assert win.is_fp_env_writer(&control)
}
