module main

fn test_memory_search_highlights_follow_returned_pages_and_skip_removed_rows() {
	mut app := Workbench{
		page:   .memory_search
		format: 'ELF'
	}
	app.memory_search.pattern = '61 61'
	app.request_memory_search(.first)
	app.receive_memory_search(Update{
		memory_search: ServiceMemorySearch{
			matches: [ServiceMemoryBytes{ address: '0x1001', length: 3 }]
			next:    '0x1003'
		}
	})
	app.request_memory_search(.next)
	app.receive_memory_search(Update{
		memory_search: ServiceMemorySearch{
			matches: [ServiceMemoryBytes{ address: '0x1003', length: 3 },
				ServiceMemoryBytes{ address: 'file:0x1003', length: 1 }]
		}
	})
	page := MemoryPage{ start: 0x1000, length: 8 }
	assert app.memory_search.memory_highlight_mask(page, false) ==
		[false, true, true, true, true, true, false, false]
	assert app.memory_search.memory_highlight_mask(page, true) ==
		[false, false, false, true, false, false, false, false]
	assert app.memory_search.memory_highlight_mask(MemoryPage{ start: 0x1005, length: 2 },
		false) == [true, false]
	assert app.handle_memory_search_event('memory-search-select:0x1003')
	assert app.handle_memory_search_event('memory-search-remove-selected')
	assert app.memory_search.memory_highlight_mask(page, false) ==
		[false, true, true, true, false, false, false, false]
	assert app.handle_memory_search_event('memory-search-highlight-matches')
	assert app.memory_search.memory_highlight_mask(page, false).len == 0
	app.page = .memory
	assert app.handle_memory_event('memory-highlight-matches')
	assert app.memory_search.memory_highlight_mask(page, false)[1]
	app.memory_search.clear_results()
	assert app.memory_search.memory_highlight_mask(page, false).len == 0
}

fn test_memory_search_highlights_cover_combined_rows_and_use_current_directional_lengths() {
	mut view := MemorySearchView{
		combined:         true
		combined_rows:    [ServiceMemoryBytes{ address: '0x1000', length: 1 },
			ServiceMemoryBytes{ address: '0x3000', length: 2 }]
		highlights_dirty: true
	}
	page := MemoryPage{ start: 0x3000, length: 4 }
	assert view.memory_highlight_mask(page, false) == [true, true, false, false]
	view.add_find_match(ServiceMemoryBytes{ address: '0x3000', length: 3 })
	assert view.memory_highlight_mask(page, false) == [true, true, true, false]
}
