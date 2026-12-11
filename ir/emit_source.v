// SPDX-License-Identifier: MIT
module ir

import strings

// SourceSpan describes a half-open range of UTF-8 bytes in the emitted code.
pub struct SourceSpan {
pub:
	start   int
	end     int
	address u64
}

struct SourceMap {
	enabled       bool
	zero_is_entry bool
mut:
	spans []SourceSpan
}

fn (mut source SourceMap) add(start int, end int, address u64) {
	if source.enabled && start < end && (address != 0 || source.zero_is_entry) {
		source.spans << SourceSpan{ start: start, end: end, address: address }
	}
}

fn (mut source SourceMap) write_line(mut out strings.Builder, text string, address u64) {
	start := out.len
	out.writeln(text)
	source.add(start, out.len, address)
}
