// Copyright (c) 2026 Dimitri Fourny and V decomp contributors. MIT license.
module libdata

// Exact C spelling in source-family priority order. This is name evidence for
// a static symbol, and deliberately performs no loader decoration or alias fixup.
pub fn (cat &Catalogue) lookup_c_index(name &string) ?int {
	entries := cat.names[*name] or { return none }
	if entries.len == 0 { return none }
	return entries[0]
}
