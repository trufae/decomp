// vtest vflags: -ownership
// Source regression cases from fd-names/tests.rs, plus native grammar boundaries.
module metadata

import os

fn ms_kind_words(kind u32) string {
	labels := ['function', 'ctor', 'dtor', 'operator', 'conversion', 'vtable', 'vtt', 'typeinfo',
		'typeinfo-name', 'thunk', 'guard', 'tls', 'lambda', 'local', 'clone', 'template', 'truncated',
		'import-slot', 'string']
	mut words := []string{}
	for index, label in labels { if kind & (u32(1) << index) != 0 { words << label.clone() } }
	return words.join(',')
}

fn test_msvc_upstream_full_short_identifier_kind_and_parameters() {
	fixture := os.read_file(os.join_path(@VMODROOT, 'metadata/testdata/names_msvc.tsv'))!
	for line in fixture.trim_right('\n').split('\n') {
		fields := line.split('\t')
		assert fields.len == 5
		name := msvc_demangle(&fields[0]) or { panic('${fields[0]}: ${err}') }
		assert name.full == fields[1], '${fields[0]}: ${name.full} != ${fields[1]}'
		assert name.short == fields[2], '${fields[0]}: ${name.short} != ${fields[2]}'
		assert name.ident == fields[3], '${fields[0]}: ${name.ident} != ${fields[3]}'
		assert ms_kind_words(name.kind) == fields[4], '${fields[0]}: ${ms_kind_words(name.kind)} != ${fields[4]}'
	}
	raw := '?area@Rect@@QEBAHXZ'
	name := msvc_demangle(&raw)!
	assert name.params == '(void) const'
}

fn test_msvc_rtti_plain_nested_template_and_ending_digits() {
	for raw, expected in {
		'.?AVWindow@@':                  'Window'
		'.?AV?$Pool@UStation@@$0BAA@@@': 'Pool<struct Station, 256>'
		'.?AVI2@@':                      'I2'
		'.?AUInner@Outer@ns@@':          'ns::Outer::Inner'
		'.?AVSpriteLoader8bpp@@':        'SpriteLoader8bpp'
		'.?ATValue@ns@@':                'ns::Value'
		'.?AW4Choice@ns@@':              'ns::Choice'
	} {
		actual := msvc_rtti_name(&raw) or { panic(raw.clone()) }
		assert actual == expected, '${raw}: ${actual}'
	}
	for raw in ['', '.?AV', '.?AVWin\xffdow@@', '\x00', '.?AVBad@@garbage'] {
		if actual := msvc_rtti_name(&raw) {
			assert false, '${raw}: ${actual}'
		}
	}
}

fn test_msvc_malformed_backreferences_and_resource_bounds() {
	for raw in ['plain', '?', '??', '?bad', '?foo@@YAH9@Z', '?foo@9@YAHXZ', '??_R9X@@',
		'?f@@YAXPEA' + 'PEA'.repeat(129) + 'H@Z', '?f@@YAX' + 'H'.repeat(1024) + '@Z', '?f@@YAX\x00Z'] {
		if name := msvc_demangle(&raw) {
			assert false, '${raw}: ${name.full}'
		}
	}
}

// COMPLETE dependency cases retain access/calling conventions and use different
// spacing. Compare the remaining tokens, retaining all declarator punctuation.
fn ms_signature_tokens(text &string) string {
	mut out := text.clone()
	for word in ['public:', 'protected:', 'private:', '__cdecl', '__thiscall', '__stdcall', '__fastcall',
		'__pascal', '__regcall'] {
		out = out.replace(word, '')
	}
	return out.replace(' ', '')
}

fn test_msvc_dependency_declarator_and_backreference_corpus() {
	fixture := os.read_file(os.join_path(@VMODROOT, 'metadata/testdata/names_msvc_dependency.tsv'))!
	for line in fixture.trim_right('\n').split('\n') {
		fields := line.split('\t')
		assert fields.len == 2
		name := msvc_demangle(&fields[0]) or { panic('${fields[0]}: ${err}') }
		assert ms_signature_tokens(&name.full) == ms_signature_tokens(&fields[1]), '${fields[0]}: ${name.full} != ${fields[1]}'
	}
}
