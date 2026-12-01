module main

fn test_memory_pattern_preview_coalesces_edits_and_ignores_superseded_responses() {
	mut app := Workbench{ format: 'ELF' }
	app.memory_search.pattern = '1234'
	app.memory_search.clear_preview()
	app.request_memory_pattern_preview()
	mut original := ServiceRequest{}
	assert app.requests.try_pop(mut original) == .success
	assert original.op == 'preview_memory_pattern'
	assert original.pattern == '1234'

	app.memory_search.pattern = 'A.'
	app.memory_search.clear_preview()
	app.request_memory_pattern_preview()
	mut latest := ServiceRequest{}
	assert app.requests.try_pop(mut latest) == .not_ready

	app.memory_search.receive_pattern_preview(Update{
		cursor: original.cursor
		err:    'An error from the previous pattern'
	})
	assert app.memory_search.preview_error == ''
	assert app.memory_search.preview.bytes == ''
	app.request_memory_pattern_preview()
	assert app.requests.try_pop(mut latest) == .success
	assert latest.pattern == 'A.'
	app.memory_search.receive_pattern_preview(Update{
		cursor:         latest.cursor
		memory_pattern: ServiceMemoryPattern{ bytes: 'a0', mask: 'f0' }
	})
	assert app.memory_search.preview.bytes == 'a0'
	assert app.memory_search.preview.mask == 'f0'
	app.request_memory_pattern_preview()
	assert app.requests.try_pop(mut latest) == .not_ready
}

fn test_recent_memory_searches_keep_distinct_settings_and_reload_the_query() {
	mut view := MemorySearchView{
		MemorySearchQuery: MemorySearchQuery{
			pattern:        '1234'
			start:          '0x1000'
			end:            '0x2000'
			alignment:      '2'
			hex_byte_order: 'little'
		}
	}
	view.remember_search()
	view.hex_byte_order = 'big'
	view.remember_search()
	assert view.recent.len == 2
	view.ignore_case = true // Irrelevant to Hex.
	view.remember_search()
	assert view.recent.len == 2
	for n in 0 .. memory_search_recent_limit - 2 {
		view.pattern = '${n:02x}'
		view.remember_search()
	}
	assert view.recent.len == memory_search_recent_limit
	view.show_recent = true
	view.result = ServiceMemorySearch{ matches: [ServiceMemoryBytes{ address: '0x9999' }] }
	view.previous = ['0x9999']
	view.preview = ServiceMemoryPattern{ bytes: 'ffff' }
	assert !view.recall_search(view.recent.len)
	assert view.recall_search(view.recent.len - 1)
	assert view.pattern == '1234'
	assert view.start == '0x1000'
	assert view.end == '0x2000'
	assert view.alignment == '2'
	assert view.hex_byte_order == 'little'
	assert view.preview.bytes == ''
	assert view.preview_revision == 1
	assert !view.show_recent
	assert view.result.matches.len == 0
	assert view.previous.len == 0
	view.remember_search()
	assert view.recent.first().hex_byte_order == 'little'
	view.pattern = '5678'
	view.remember_search()
	assert view.recent.len == memory_search_recent_limit
	assert view.recent.last().pattern != '1234'
}

fn test_memory_search_history_records_successful_first_pages() {
	mut app := Workbench{ format: 'ELF' }
	app.memory_search.pattern = '12g'
	app.request_memory_search(.first)
	app.receive_memory_search(Update{ err: 'Invalid hex pattern' })
	assert app.memory_search.recent.len == 0

	app.memory_search.pattern = '1234'
	app.request_memory_search(.first)
	app.receive_memory_search(Update{ memory_search: ServiceMemorySearch{ next: '0x1000' } })
	assert app.memory_search.recent.len == 1
	assert app.memory_search.recent[0].pattern == '1234'
	app.request_memory_search(.next)
	app.receive_memory_search(Update{})
	assert app.memory_search.recent.len == 1
}
