// vtest vflags: -ownership
module metadata

import json2
import os

struct RustNameFixture {
	mode     string
	raw      string
	expected string
}

fn test_upstream_rust_dependency_fixtures() {
	text := os.read_file(os.join_path(@VMODROOT, 'metadata/testdata/names_rust.json'))!
	cases := json2.decode[[]RustNameFixture](text)!
	for case in cases {
		actual := if case.mode.starts_with('v0_') {
			rust_v0_text(&case.raw, case.mode == 'v0_short') or { panic('${case.raw}: ${err}') }
		} else {
			parsed := rust_legacy(&case.raw) or { panic('${case.raw}: ${err}') }
			if case.mode == 'legacy_short' { parsed.short.clone() } else { parsed.full.clone() }
		}
		expected := if case.mode == 'legacy_short' {
			abbreviated_name(&case.expected)
		} else {
			case.expected.clone()
		}
		assert actual == expected, '${case.mode} ${case.raw}: ${actual} != ${expected}'
	}
}

fn test_source_rust_names_and_overload_hashes() {
	legacy := '_ZN4core3fmt5write17h0123456789abcdefE'
	name := demangle(&legacy)
	assert name.full == 'core::fmt::write::h0123456789abcdef'
	assert name.short == 'core::fmt::write'
	assert name.ident == 'core__fmt__write'
	assert name.params == 'h0123456789abcdef'
	assert name.scheme == 'rust_legacy'
	cpp := '_ZN4core3fmt5writeE'
	assert demangle(&cpp).scheme == 'itanium'
	raw := '_RINvCshNomWfStjau_1r5totalNtB2_4RectEB2_'
	parsed := demangle(&raw)
	assert parsed.full == 'r[cf49ea70618a10f0]::total::<r[cf49ea70618a10f0]::Rect>'
	assert parsed.short == 'r::total::<r::Rect>'
	assert parsed.ident == 'r__total_r_Rect'
	implementation := '_RNvXs_NtCs1234_7mycrate4implNtB4_4RectNtB4_5Shape4area'
	assert demangle(&implementation).scheme == 'rust_v0'
	assert demangle(&implementation).ident.ends_with('__area')
	closure := '_RNCNvCsgStHSCytQ6I_7mycrate4main0B3_'
	assert demangle(&closure).short == 'mycrate::main::{closure#0}'
	assert demangle(&closure).ident == 'mycrate__main__closure_0'
}

fn test_rust_lifetimes_bound_function_types_and_output_limits() {
	for raw, expected in {
		'_RMC0FG_RL0_hEu': "<for<'a> fn(&'a u8)>"
		'_RMC0FUKCilEu':   '<unsafe extern "C" fn(isize, i32)>'
	} {
		assert rust_v0_text(&raw, true)! == expected
	}
	for raw in ['_R', '_RNv', '_RB_', '_RC999999999999x', '_RMC0RL9_h', '_RIC0Kb2_E', '_RIC0Kcd800_E',
		'_RIC0Reff_E', '_RMC0' + 'R'.repeat(600) + 'p', '_RC4097' + 'a'.repeat(4097)] {
		name := demangle(&raw)
		assert name.scheme == 'plain', raw
	}
}

fn test_rust_punycode_grammar_and_zero_padded_unicode_escapes() {
	uppercase := '_RCu3_ABC'
	assert rust_v0_text(&uppercase, true)! == 'punycode{ABC}'
	escaped := '$u00000061$'
	assert rust_legacy_component(&escaped) == 'a'
	invalid := '$uffffffffffffffffffffffffff$'
	assert rust_legacy_component(&invalid) == invalid
}
