// SPDX-License-Identifier: MIT
module pipeline

import os

fn test_debug_types_reach_pseudocode_and_description() {
	dir := os.join_path(os.vtmp_dir(), 'decomp-debug-recovery-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or {} }
	source := os.join_path(dir, 'debug.c')
	object := os.join_path(dir, 'debug.o')
	executable := os.join_path(dir, 'debug-fixture')
	os.write_file(source, '
struct pair { long low; long high; };
__attribute__((used,noinline)) struct pair aggregate(struct pair p, long k) {
	return (struct pair){p.low + k, p.high - k};
}
__attribute__((used,noinline)) unsigned __int128 wide(unsigned __int128 x, unsigned long y) {
	return x + y;
}
__attribute__((used,noinline)) long member(struct pair *p) {
	return p->high;
}
volatile long *volatile escaped;
__attribute__((used,noinline)) long slots(long a, long b, long c, long d, long e,
		long f, long g, long h, long last) {
	volatile long offset = a + b + c + d + e + f + g + h;
	escaped = &offset;
	return offset + last;
}
int main(void) { return 0; }
')!
	compiled := os.exec(['cc', '-O2', '-gdwarf-4', '-c', source.clone(), '-o', object.clone()])
	assert compiled.exit_code == 0, compiled.output
	linked := os.exec(['cc', object.clone(), '-o', executable.clone()])
	assert linked.exit_code == 0, linked.output
	$if macos {
		dsym := os.exec(['dsymutil', executable.clone()])
		assert dsym.exit_code == 0, dsym.output
	}
	s := open(&executable, &Options{ no_project: true, gap_scan: false, libsig: LibsigOptions{ off: true } })!
	assert s.debug.source == .dwarf, s.debug.notes.str()
	aggregate_name := 'aggregate'
	member_name := 'member'
	wide_name := 'wide'
	slots_name := 'slots'
	aggregate := s.decompile(s.select(&aggregate_name, 0, false)!)!
	assert aggregate.description.signature.source == 'dwarf', aggregate.text
	aggregate_result := aggregate.description.signature.result or { panic(aggregate.text) }
	assert aggregate_result.locations.len == 2, aggregate.text
	assert aggregate.text.contains('fd_make_result('), aggregate.text
	assert aggregate.description.signature.params.any(it.name == 'p_0'), aggregate.text
	wide := s.decompile(s.select(&wide_name, 0, false)!)!
	assert wide.description.signature.source == 'dwarf', wide.text
	assert wide.description.signature.params.any(it.name == 'x_0'), wide.text
	wide_result := wide.description.signature.result or { panic(wide.text) }
	assert wide_result.locations.len == 2, wide.text
	member := s.decompile(s.select(&member_name, 0, false)!)!
	assert member.text.contains('->high'), member.text
	slots := s.decompile(s.select(&slots_name, 0, false)!)!
	assert slots.description.signature.params.any(it.name == 'last' && it.location.starts_with('stack+')), slots.text
	assert slots.description.debug_variables.any(it.name == 'offset' && !it.parameter), slots.text
	assert slots.text.contains('frame_offset'), slots.text
}
