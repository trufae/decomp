module main

import os
import rand

fn test_disabling_automatic_memory_selection_survives_relaunch() {
	dir := os.join_path(os.temp_dir(), 'decomp-search-selection-${rand.uuid_v4()}')
	defer { os.rmdir_all(dir) or {} }
	mut first := Workbench{ format: 'ELF', page: .memory_search, preference_dir: dir }
	assert first.memory_search.auto_selection
	assert first.handle_memory_search_event('memory-search-auto-selection')
	assert !first.memory_search.auto_selection

	ranges := [MemorySelection{ start: 0x4020, end: 0x4026 },
		MemorySelection{ start: 0x50, end: 0x54, file: true }]
	mut next := Workbench{
		format:         'ELF'
		page:           .memory
		preference_dir: dir
		memory:         MemoryView{ match_selection: ranges }
	}
	next.load_memory_search_auto_selection()
	assert !next.memory_search.auto_selection
	assert next.handle_memory_search_event('workspace-memory-search')
	assert next.memory_search.selection_scope.len == 0
	next.page = .memory
	assert next.handle_memory_event('memory-search-selection')
	request := next.memory_search.search_request()
	assert request.selection_ranges == ranges && request.regions == ['loaded', 'file']
	assert next.handle_memory_search_event('memory-search-selection-only')
	assert next.handle_memory_search_event('memory-search-auto-selection')
	assert next.memory_search.auto_selection && next.memory_search.selection_scope == ranges
	first.load_memory_search_auto_selection()
	assert first.memory_search.auto_selection
}
