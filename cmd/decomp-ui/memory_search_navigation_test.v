module main

import os
import rand

fn test_memory_search_navigation_double_click_stays_on_same_row() {
	mut nav := MemorySearchNavigation{ double_click: true }
	assert !nav.activate('0x1000', false, 1)
	assert !nav.activate('0x1001', true, 2)
	assert nav.activate('0x1001', true, 3)
	nav.clear_focus()
	assert !nav.activate('0x1001', true, 4)
}

fn test_memory_search_navigation_preference_and_focused_row() {
	dir := os.join_path(os.temp_dir(), 'decomp-memory-navigation-${rand.uuid_v4()}')
	defer { os.rmdir_all(dir) or {} }
	mut app := Workbench{ page: .memory_search, format: 'ELF', preference_dir: dir }
	app.memory_search.result = ServiceMemorySearch{
		matches: [ServiceMemoryBytes{ address: '0x1000', length: 1 },
			ServiceMemoryBytes{ address: 'file:0x1001', length: 2 }]
	}
	assert !app.memory_search.navigation.double_click
	assert app.handle_memory_search_event('memory-search-single-click')
	mut next := Workbench{ preference_dir: dir }
	next.load_memory_search_navigation()
	assert next.memory_search.navigation.double_click
	assert app.handle_memory_search_event('memory-search-hit:0x1000')
	assert app.page == .memory_search
	assert app.memory_search.focused_match() == '0x1000'
	assert app.handle_memory_search_event('memory-search-select:0x1000')
	assert app.handle_memory_search_event('memory-search-hit:file:0x1001')
	assert app.memory_search.focused_match() == 'file:0x1001'
	assert '0x1000' in app.memory_search.selected_matches
	app.edit_memory_match_filter('0x1000')
	assert app.memory_search.focused_match() == ''
	assert app.handle_memory_search_event('memory-search-open-match')
	assert app.page == .memory_search
	app.edit_memory_match_filter('')
	assert app.memory_search.focused_match() == ''
	assert app.handle_memory_search_event('memory-search-hit:file:0x1001')
	assert app.handle_memory_search_event('memory-search-open-match')
	assert app.page == .memory && app.memory.wanted? == 0x1001 && app.memory.wanted_file
}
