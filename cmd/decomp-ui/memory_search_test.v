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
