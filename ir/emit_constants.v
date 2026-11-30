// Copyright (c) 2026 Dimitri Fourny and V decomp contributors. MIT license.
module ir

import strings

fn emit_named_constants(mut out strings.Builder, presentation &Presentation) {
	mut names := presentation.named_constants.keys()
	names.sort()
	for name in names {
		out.writeln('#ifndef ${name}\n#define ${name} 0x${presentation.named_constants[name]:x}ULL\n#endif')
	}
}
