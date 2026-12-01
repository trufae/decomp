module main

import ui2

fn test_program_diff_formats_analysis_and_project_changes() {
	report := format_diff_report('{
		"coordinates": "mapping_offset",
		"compared_bytes": 20,
		"changed_bytes": 1,
		"byte_ranges": [{"start":"0x4","length":1,"before_hex":"01","after_hex":"02"}],
		"instructions": {"changes":[{"start":"0x4","status":"added","before":null,"after":{"text":"ret","hex":"c3"}}]},
		"references": {"changes":[{"source":"0x4","kind":"register-read","status":"added","register":"esi","entry_register":"rsi","entry_bit":0,"argument_slot":1,"operand":0,"width":32}]},
		"data": {"changes":[]},
		"project": {"annotations":[],"bookmarks":[{"address":"0x4","status":"changed","before":{"type":"Note","category":"review","comment":"draft"},"after":{"type":"Note","category":"review","comment":"updated"}}]}
	}') or { panic(err) }
	assert report.contains('Relative to first mapping')
	assert report.contains('20 bytes compared  ·  1 changed')
	assert report.contains('− 01\n    + 02')
	assert report.contains('Instructions  ·  1')
	assert report.contains('    + ret  [c3]')
	assert !report.contains('− null')
	assert report.contains('esi ← rsi bit 0  ·  operand 0  ·  argument slot 1  ·  32 bits')
	assert report.contains('Data definitions  ·  0')
	assert report.contains('− Note review  draft\n    + Note review  updated')
}

fn test_workspace_tabs_dispatch_and_preserve_bookmark_draft() {
	mut app := Workbench{}
	tabs := workspace_tabs(.code, 67, 310)
	assert tabs.children.map(it.text) == ['Code', 'Annotations', 'Control Flow', 'References',
		'Memory', 'Strings', 'Symbols', 'Program Diff', 'Bookmarks']
	assert app.handle_annotation_event('workspace-annotations')
	assert app.page == .annotations
	assert app.handle_parity_event('workspace-diff')
	assert app.page == .program_diff
	assert app.handle_parity_event('workspace-bookmarks')
	assert app.page == .bookmarks
	app.bookmarks.loaded = true
	app.bookmarks.rows = [Bookmark{ address: '0x401000', kind: 'Warning', category: 'review', comment: 'draft' }]
	assert app.handle_parity_event('bookmark-row:0')
	app.bookmarks.comment = 'edited'
	assert app.handle_parity_event('workspace-code')
	assert app.handle_parity_event('workspace-bookmarks')
	assert app.bookmarks.comment == 'edited'
	assert app.bookmarks.selected == 0
	app.path = '/tmp/example'
	view := app.bookmarks_panel(ui2.rect(0, 0, 740, 500))
	assert view.children.any(it.text == 'Save Changes' && it.enabled)
	assert view.children.any(it.id == 'bookmark-address' && !it.enabled)
	app.reset_parity_views()
	assert !app.bookmarks.loaded
	assert app.bookmarks.selected == -1
}

fn test_bookmark_process_arguments_preserve_user_text() {
	mark := Bookmark{ address: '0x401000', kind: 'Note', category: '', comment: '--comment line\ncontinued' }
	set_args := edit_bookmark_args('/tmp/exe with spaces', 'set', mark)
	assert set_args == ['bookmark', '/tmp/exe with spaces', 'set', '--address', '0x401000', '--type',
		'Note', '--category', '', '--comment', '--comment line\ncontinued']
	remove_args := edit_bookmark_args('/tmp/exe with spaces', 'remove', mark)
	assert remove_args[2] == 'remove'
	assert remove_args[3..] == set_args[3..9]
}
