module main

import math
import ui2

const memory_search_row_height = 31.0
const memory_search_narrow_width = 420.0
const memory_search_preview_height = 54.0
const memory_search_recent_row_height = 46.0
const memory_search_select_width = 30.0
const memory_search_actions_width = 680.0
const memory_search_pager_width = 424.0
const memory_search_filter_height = 34.0

fn memory_search_field(id string, hint string, title string, value string, frame ui2.Rect, enabled bool) ui2.Element {
	submit := if id == memory_search_find_from_id {
		'memory-search-find-next'
	} else {
		'memory-search-run'
	}
	return ui2.Element{
		...ui2.text_field_with_change_and_submit(id, submit, hint, value, frame,
			ui2.BoxStyle{ bg: header_bg, radius: 5 }, ui2.TextStyle{ color: text_fg, size: 13 }, ui2.keyboard_default)
		enabled:             enabled
		autocorrect:         false
		accessibility_label: title
	}
}

fn memory_search_hex_text(hex string, limit int) string {
	length := math.min(hex.len / 2, limit)
	mut groups := []string{cap: length}
	for index in 0 .. length {
		groups << hex[index * 2..index * 2 + 2]
	}
	text := groups.join(' ')
	return if hex.len > length * 2 { '${text} …' } else { text }
}

fn memory_search_preview(hex string) string {
	return memory_search_hex_text(hex, 24)
}

fn (view &MemorySearchView) pattern_preview(frame ui2.Rect) ui2.Element {
	box := ui2.BoxStyle{ bg: workspace_bg, radius: 5 }
	if view.preview_error != '' {
		message := ui2.label('', view.preview_error, ui2.rect(8, 2, frame.width - 16, frame.height - 4),
			ui2.TextStyle{ color: text_fg, size: 12, lines: 3 })
		return ui2.view('', frame, box, [
			ui2.Element{ ...message, tooltip: view.preview_error },
		])
	}
	if view.encoding == .regex {
		message := if view.pattern == '' {
			'Regular expressions match raw bytes. Use \\xNN for a byte value.'
		} else if view.preview_busy || view.preview_requested != view.preview_revision {
			'Validating regular expression…'
		} else {
			'Valid regular expression'
		}
		return ui2.view('', frame, box, [
			label(message, 8, 2, frame.width - 16, frame.height - 4, 12, text_fg, false),
		])
	}
	length := view.preview.bytes.len / 2
	bytes := if length == 0 { '—' } else { memory_search_hex_text(view.preview.bytes, length) }
	mask := if length == 0 { '—' } else { memory_search_hex_text(view.preview.mask, length) }
	viewport_width := frame.width - 55
	text_width := math.max(viewport_width, f64(bytes.len) * 8 + 8)
	lines := [
		memory_mono(bytes, ui2.rect(0, 0, text_width, 21), text_fg, .left, false),
		memory_mono(mask, ui2.rect(0, 21, text_width, 21), muted, .left, false),
	]
	viewport := ui2.rect(49, 0, viewport_width, frame.height)
	sequence := if text_width > viewport_width {
		ui2.scroll_with_mode(memory_search_preview_id, viewport, workspace_bg, .horizontal_only, lines)
	} else {
		ui2.view('', viewport, ui2.BoxStyle{ bg: workspace_bg }, lines)
	}
	return ui2.view('', frame, box, [
		label('Bytes', 8, 0, 38, 21, 12, muted, false),
		label('Mask', 8, 21, 38, 21, 12, muted, false),
		sequence,
	])
}

struct MemorySearchColumns {
	bytes_x    f64
	value_x    f64
	label_x    f64
	unit_x     f64
	row_height f64
	compact    bool
	has_value  bool
}

fn memory_search_columns(width f64, has_value bool) MemorySearchColumns {
	minimum_width := if has_value { 700.0 } else { 600.0 }
	if width < minimum_width {
		return MemorySearchColumns{
			bytes_x:    153
			value_x:    width
			label_x:    width
			row_height: if has_value { 68 } else { 49 }
			compact:    true
			has_value:  has_value
		}
	}
	value_x := 155 + math.min((width - 155) * 0.26, 245.0)
	label_x := if has_value {
		value_x + 0.39 * (width - value_x)
	} else {
		math.min(width * 0.53, 510.0)
	}
	return MemorySearchColumns{
		bytes_x:    155
		value_x:    if has_value { value_x } else { label_x }
		label_x:    label_x
		unit_x:     label_x + 0.43 * (width - label_x)
		row_height: memory_search_row_height
		has_value:  has_value
	}
}

fn memory_search_match_row(hit &ServiceMemoryBytes, id string, frame ui2.Rect, columns MemorySearchColumns, bg u32, enabled bool) ui2.Element {
	preview := memory_search_preview(hit.hex)
	context := &hit.context
	description := [context.label, context.unit].filter(it != '').join(' · ')
	mut cells := [
		memory_mono(hit.address, ui2.rect(10, 0, columns.bytes_x - 20, memory_search_row_height), accent, .left, true),
		memory_mono(preview, ui2.rect(columns.bytes_x, 0, columns.value_x - columns.bytes_x - 10,
			memory_search_row_height), text_fg, .left, false),
	]
	if columns.compact {
		if columns.has_value && hit.value != '' {
			cells << [
				label('Value', 10, 26, 41, 18, 12, muted, false),
				memory_mono(hit.value, ui2.rect(55, 26, frame.width - 65, 18), text_fg, .left, false),
			]
		}
		context_y := if columns.has_value { 45.0 } else { 26.0 }
		cells << label(description, 10, context_y, frame.width - 20, 18, 12, muted, false)
	} else {
		if columns.has_value {
			cells << memory_mono(hit.value, ui2.rect(columns.value_x, 0, columns.label_x - columns.value_x - 10,
				memory_search_row_height), text_fg, .left, false)
		}
		cells << [
			label(context.label, columns.label_x, 0, columns.unit_x - columns.label_x - 10,
				memory_search_row_height, 12, text_fg, false),
			label(context.unit, columns.unit_x, 0, frame.width - columns.unit_x - 10,
				memory_search_row_height, 12, muted, false),
		]
	}
	hint := if context.unit_address != '' && context.unit_address != hit.address {
		'${description} at ${context.unit_address}'
	} else {
		description
	}
	caption := '${hit.address}, ${hit.length} bytes, ${preview}.'
	value_hint := if hit.value == '' { '' } else { 'Match value ${hit.value}' }
	details := [value_hint, hint].filter(it != '')
	return ui2.Element{
		...ui2.button_view(id, frame, ui2.BoxStyle{ bg: bg }, cells)
		enabled:             enabled
		accessibility_label: '${caption} ${if details.len > 0 {
			details.join('. ') + '. '
		} else {
			''
		}}Open in Memory.'
		tooltip:             'Open ${hit.address} in Memory${if details.len > 0 {
			'\n' + details.join('\n')
		} else {
			''
		}}'
	}
}

fn (view &MemorySearchView) selectable_match_row(hit &ServiceMemoryBytes, id string, frame ui2.Rect, columns MemorySearchColumns, highlighted bool, alternate bool) ui2.Element {
	selected := hit.address in view.selected_matches
	bg := if selected || highlighted {
		selected_bg
	} else if alternate {
		panel_bg
	} else {
		workspace_bg
	}
	return ui2.view('', frame, ui2.BoxStyle{ bg: bg }, [
		ui2.Element{
			...diff_option('memory-search-select:${hit.address}', '', selected,
				ui2.rect(7, 2, 23, 26), !view.busy)
			accessibility_label: 'Select match at ${hit.address}'
		},
		memory_search_match_row(hit, id, ui2.rect(memory_search_select_width, 0,
			frame.width - memory_search_select_width, frame.height), columns, bg, !view.busy),
	])
}

fn (view &MemorySearchView) match_list(frame ui2.Rect, matches []ServiceMemoryBytes) ui2.Element {
	width := frame.width - memory_search_select_width
	columns := memory_search_columns(width, view.table.column == .value || matches.any(it.value != ''))
	header_height := if columns.compact { 50.0 } else { 25.0 }
	mut header := [
		view.match_sort_header(.address, 'Address', ui2.rect(0, 0, columns.bytes_x - 10, 25), matches.len),
		view.match_sort_header(.bytes, 'Bytes', ui2.rect(columns.bytes_x - 10, 0,
			columns.value_x - columns.bytes_x, 25), matches.len),
	]
	if columns.compact {
		field_width := width / if columns.has_value { 3.0 } else { 2.0 }
		mut field_x := 0.0
		if columns.has_value {
			header << view.match_sort_header(.value, 'Value', ui2.rect(0, 25, field_width, 25), matches.len)
			field_x = field_width
		}
		header << [
			view.match_sort_header(.label, 'Label', ui2.rect(field_x, 25, field_width, 25), matches.len),
			view.match_sort_header(.unit, 'Code unit', ui2.rect(field_x + field_width, 25, field_width, 25), matches.len),
		]
	} else {
		if columns.has_value {
			header << view.match_sort_header(.value, 'Match value', ui2.rect(columns.value_x - 10,
				0, columns.label_x - columns.value_x, 25), matches.len)
		}
		header << [
			view.match_sort_header(.label, 'Label', ui2.rect(columns.label_x - 10, 0,
				columns.unit_x - columns.label_x, 25), matches.len),
			view.match_sort_header(.unit, 'Code unit', ui2.rect(columns.unit_x - 10, 0,
				width - columns.unit_x + 10, 25), matches.len),
		]
	}
	layout := ui2.virtual_list_fixed(matches.len, columns.row_height, 0) or { panic(err) }
	list := ui2.virtual_list(
		id:                  memory_search_list_id
		frame:               ui2.rect(0, header_height, frame.width, math.max(frame.height - header_height, 1))
		layout:              layout
		offset:              ui2.scroll_offset(memory_search_list_id)
		theme:               ui2.ComponentTheme{ background: workspace_bg }
		accessibility_label: 'Memory search results'
		item:                fn [view, matches, columns] (index int, row ui2.Rect) ui2.Element {
			hit := &matches[index]
			return ui2.Element{
				...view.selectable_match_row(hit, 'memory-search-hit:${hit.address}', row,
					columns, hit.address == view.find_highlight, index % 2 == 1)
				key: hit.address
			}
		}
	) or { panic(err) }
	return ui2.view('', frame, ui2.BoxStyle{ bg: workspace_bg }, [
		ui2.view('', ui2.rect(0, 0, frame.width, header_height), ui2.BoxStyle{ bg: header_bg }, [
			ui2.Element{
				...diff_option('memory-search-select-all', '', matches.len > 0 && view.selected_matches.len == matches.len,
					ui2.rect(7, 0, 23, 25), !view.busy && matches.len > 0)
				accessibility_label: 'Select all visible matches'
				tooltip:             'Select or clear the matches in the results list'
			},
			ui2.view('', ui2.rect(memory_search_select_width, 0, width, header_height), ui2.BoxStyle{ bg: header_bg }, header),
		]),
		ui2.Element{ ...list, persistent_scrollbars: true },
	])
}

fn (view &MemorySearchView) match_sort_header(column MemorySearchColumn, title string, frame ui2.Rect, count int) ui2.Element {
	active := view.table.column == column
	indicator := if !active {
		''
	} else if view.table.descending {
		' ↓'
	} else {
		' ↑'
	}
	name := if column == .value { 'Match value' } else { title }
	direction := if !active {
		'Search order'
	} else if view.table.descending {
		'Descending'
	} else {
		'Ascending'
	}
	return ui2.Element{
		...ui2.button_view('${memory_search_sort_prefix}${column}', frame, ui2.BoxStyle{
			bg:     if active { selected_bg } else { header_bg }
			radius: 3
		}, [
			label(title + indicator, 10, 0, frame.width - 13, frame.height,
				12, if active { accent } else { muted }, true),
		])
		enabled:             !view.busy && (count > 0 || view.table.active())
		accessibility_label: 'Sort by ${name}'
		accessibility_value: direction
		tooltip:             '${name} · ${direction}'
	}
}

fn (query &MemorySearchQuery) history_description() string {
	name := match query.encoding {
		.ascii { 'ASCII' }
		.utf8 { 'UTF-8' }
		.utf16le { 'UTF-16LE' }
		.utf16be { 'UTF-16BE' }
		else { query.encoding.str().capitalize() }
	}
	mut settings := [name]
	order := query.selected_byte_order()
	if order != '' { settings << '${order.capitalize()} endian' }
	if query.encoding == .decimal {
		sign := if query.unsigned { 'unsigned' } else { 'signed' }
		settings << '${query.width}-bit ${sign}'
	}
	if query.encoding.text() {
		if query.ignore_case { settings << 'Ignore case' }
		if query.escape_sequences { settings << 'Escapes' }
	}
	if !(query.instructions && query.defined_data && query.undefined_data) {
		if query.instructions { settings << 'Instructions' }
		if query.defined_data { settings << 'Defined data' }
		if query.undefined_data { settings << 'Undefined data' }
	}
	start_bound, end_bound := query.search_bounds()
	start := start_bound.trim_space()
	end := end_bound.trim_space()
	if start != '' || end != '' {
		lower := if start == '' { 'Start' } else { start }
		upper := if end == '' { 'End' } else { end }
		settings << if query.selection_scope.len > 0 {
			'Selection ${lower}–${upper}'
		} else {
			'${lower}–${upper}'
		}
	}
	if query.selection_scope.len > 1 { settings << '${query.selection_scope.len} selected ranges' }
	if query.file_bytes {
		settings << if query.loaded_blocks {
			'Loaded and file bytes'
		} else {
			'Unmapped file bytes'
		}
	}
	alignment := query.alignment.trim_space().int()
	if alignment > 1 { settings << 'Alignment ${alignment}' }
	return settings.join(' · ')
}

fn (view &MemorySearchView) recent_searches(frame ui2.Rect) ui2.Element {
	mut rows := []ui2.Element{cap: view.recent.len}
	for index, query in view.recent {
		pattern := query.pattern.replace_each(['\r', '\\r', '\n', '\\n', '\t', '\\t'])
		description := query.history_description()
		rows << ui2.Element{
			...ui2.button_view('memory-search-recent:${index}',
				ui2.rect(0, f64(index) * memory_search_recent_row_height, frame.width, memory_search_recent_row_height),
				ui2.BoxStyle{ bg: if index % 2 == 0 { workspace_bg } else { panel_bg } }, [
					memory_mono(pattern, ui2.rect(10, 2, frame.width - 20, 23), text_fg, .left, true),
					label(description, 10, 24, frame.width - 20, 18, 12, muted, false),
				])
			accessibility_label: '${pattern}, ${description}'
			tooltip:             '${pattern}\n${description}'
		}
	}
	return ui2.scroll('memory-search-recent-list', frame, workspace_bg, rows)
}

fn (app &Workbench) memory_search_panel(frame ui2.Rect) ui2.Element {
	view := &app.memory_search
	width := frame.width
	narrow := width < memory_search_narrow_width
	ready := app.format != '' && !view.busy
	button_y := if narrow { 39.0 } else { 6.0 }
	button_x := math.max(12, width - 303)
	mut children := [
		label('Search Memory', 12, 6, if narrow { width - 24 } else { button_x - 20 }, 27,
			15, text_fg, true),
		workspace_button('memory-search-toggle-search', if view.hide_search {
			'Show Search'
		} else {
			'Hide Search'
		},
			ui2.rect(button_x, button_y, 102, 27), false, true),
		workspace_button('memory-search-toggle-options', if view.hide_options {
			'Show Options'
		} else {
			'Hide Options'
		},
			ui2.rect(button_x + 108, button_y, 104, 27), false, true),
		workspace_button('memory-search-recent', 'Recent', ui2.rect(button_x + 218, button_y,
			73, 27), view.show_recent, ready && view.recent.len > 0),
	]
	header_height := if narrow { 73.0 } else { 40.0 }
	viewport_height := math.max(frame.height - header_height, 1)
	viewport := ui2.rect(1, header_height, width - 2, viewport_height)
	mut body := []ui2.Element{}
	mut y := 0.0
	if !view.hide_search {
		controls, bottom := view.search_controls(width, y, ready)
		body << controls
		y = bottom
	} else if view.pattern != '' {
		pattern := view.pattern.replace_each(['\r', '\\r', '\n', '\\n', '\t', '\\t'])
		summary := '${pattern}  ·  ${view.history_description()}'
		body << ui2.Element{
			...label(summary, 12, y, width - 24, 28, 12, muted, false)
			tooltip: summary
		}
		y += 35.0
	}
	if !view.hide_options {
		options, bottom := app.memory_search_options(width, y, ready)
		body << options
		y = bottom
	}
	find_controls, status_y := view.find_controls(width, y, ready)
	body << find_controls
	action_height := if width < memory_search_actions_width { 31.0 } else { 0.0 }
	pager_height := if width < memory_search_pager_width { 31.0 } else { 0.0 }
	filter_height := if view.show_match_table() { memory_search_filter_height } else { 0.0 }
	height := math.max(viewport_height, status_y + 119 + action_height + pager_height + filter_height)
	body << app.memory_search_results(width, height, status_y, ready)
	if height > viewport_height {
		children << ui2.scroll_with_mode('memory-search-panel-scroll', viewport, panel_bg, .vertical_only, [
			ui2.view('', ui2.rect(0, 0, width, height), ui2.BoxStyle{ bg: panel_bg }, body),
		])
	} else {
		children << ui2.view('', viewport, ui2.BoxStyle{ bg: panel_bg }, body)
	}
	return panel(frame, children)
}

fn memory_search_options_height(encoding MemorySearchEncoding) f64 {
	if encoding == .decimal || encoding.text() { return 70 }
	if encoding.numeric() || encoding == .hex { return 35 }
	return 0
}

fn (view &MemorySearchView) search_controls(width f64, y f64, ready bool) ([]ui2.Element, f64) {
	offset := if width < 495 { 34.0 } else { 0.0 }
	preview_bottom := y + 72 + offset + memory_search_preview_height
	can_combine := view.can_combine()
	show_combine := can_combine && view.combine_menu
	menu_columns := if width >= 624 { 5 } else { 2 }
	menu_height := if show_combine { f64((5 + menu_columns - 1) / menu_columns) * 34 } else { 0.0 }
	range_y := preview_bottom + menu_height
	range_width := (width - 31) / 2
	can_search := ready && view.pattern != '' && view.has_search_scope()
	selection_only := view.selection_scope.len > 0
	start, end := view.search_bounds()
	pattern_hint := match view.encoding {
		.hex { 'Hex groups, e.g. 1234 8? .' }
		.binary { 'Binary bytes, e.g. 01111111 01??01.1' }
		.decimal { 'Decimal integers, e.g. 42 120' }
		.float, .double { 'Floating-point values, e.g. 3.14 -0.0' }
		.regex { 'Regular expression, e.g. ID=[0-9]+' }
		else {
			if view.escape_sequences { 'Text, e.g. Line\\n' } else { 'Literal text' }
		}
	}
	mut children := [
		workspace_button('memory-search-hex', 'Hex', ui2.rect(12, y, 46, 28), view.encoding == .hex, ready),
		workspace_button('memory-search-binary', 'Binary', ui2.rect(64, y, 59, 28), view.encoding == .binary, ready),
		workspace_button('memory-search-text', 'Text', ui2.rect(129, y, 58, 28), view.encoding.text(), ready),
	]
	format_x := if offset > 0 { 12.0 } else { 193.0 }
	format_y := y + offset
	children << [
		workspace_button('memory-search-decimal', 'Decimal', ui2.rect(format_x, format_y, 78, 28),
			view.encoding == .decimal, ready),
		workspace_button('memory-search-float', 'Float', ui2.rect(format_x + 84, format_y, 55, 28),
			view.encoding == .float, ready),
		workspace_button('memory-search-double', 'Double', ui2.rect(format_x + 145, format_y, 68, 28),
			view.encoding == .double, ready),
		workspace_button('memory-search-regex', 'Regex', ui2.rect(format_x + 219, format_y, 64, 28),
			view.encoding == .regex, ready),
	]
	children << [
		memory_search_field(memory_search_pattern_id, pattern_hint, 'Byte pattern', view.pattern,
			ui2.rect(12, y + 36 + offset, width - if can_combine { 199 } else { 97 }, 32), ready),
		workspace_button('memory-search-run', 'Search', ui2.rect(width - 78, y + 36 + offset, 66, 32), true,
			can_search),
		view.pattern_preview(ui2.rect(12, y + 72 + offset, width - 24, memory_search_preview_height - 4)),
	]
	if can_combine {
		children << workspace_button('memory-search-combine', 'Combine…',
			ui2.rect(width - 180, y + 36 + offset, 96, 32), show_combine, ready)
	}
	if show_combine {
		children << memory_search_combine_actions(width, preview_bottom, menu_columns, can_search)
	}
	if view.selection_scope.len > 1 {
		children << ui2.Element{
			...label('${view.selection_scope.len} selected address ranges', 12, range_y,
				width - 24, 51, 12, muted, false)
			tooltip: view.selection_scope.map('${memory_location(it.start, it.file)}–0x${it.end - 1:x}').join('\n')
		}
	} else {
		only_file := view.file_bytes && !view.loaded_blocks
		hint := if view.file_bytes { 'Optional · file:0x… for offsets' } else { 'Optional' }
		children << [
			label(if only_file { 'Start file offset' } else { 'Start address' }, 12, range_y, range_width, 19, 12, muted, false),
			label(if only_file { 'End file offset (exclusive)' } else { 'End address (exclusive)' },
				19 + range_width, range_y, range_width, 19, 12, muted, false),
			memory_search_field(memory_search_start_id, hint, 'Start address', start,
				ui2.rect(12, range_y + 22, range_width, 29), ready && !selection_only),
			memory_search_field(memory_search_end_id, hint, 'Exclusive end address', end,
				ui2.rect(19 + range_width, range_y + 22, range_width, 29), ready && !selection_only),
		]
	}
	return children, range_y + 59
}

fn memory_search_combine_actions(width f64, y f64, columns int, enabled bool) []ui2.Element {
	button_width := math.min(114, (width - 24 - f64(columns - 1) * 6) / f64(columns))
	titles := ['Union', 'Intersection', 'Symmetric Diff', 'Current Only', 'New Only']
	actions := ['add', 'intersect', 'xor', 'current', 'new']
	hints := ['Keep matches from either search.', 'Keep only addresses found by both searches.',
		'Keep addresses found by exactly one search.', 'Keep current matches the new search missed.',
		'Keep new matches that are absent from the current results.']
	mut buttons := []ui2.Element{cap: titles.len}
	for i, title in titles {
		buttons << ui2.Element{
			...workspace_button('memory-search-combine:${actions[i]}', title,
				ui2.rect(12 + f64(i % columns) * (button_width + 6), y + f64(i / columns) * 34,
					button_width, 28), false, enabled)
			tooltip: hints[i]
		}
	}
	return buttons
}

fn (app &Workbench) memory_search_options(width f64, y f64, ready bool) ([]ui2.Element, f64) {
	view := &app.memory_search
	narrow := width < memory_search_narrow_width
	selection_only := view.selection_scope.len > 0
	selection_height := if narrow { 34.0 } else { 0.0 }
	options_y := y + 35 + selection_height
	filter_y := y + 40 + selection_height + memory_search_options_height(view.encoding)
	filter_height := if narrow { 69.0 } else { 35.0 }
	regions_y := filter_y + filter_height
	stack_highlights := width < 503
	mut children := [
		label('Alignment (bytes)', 12, y, 115, 28, 12, muted, false),
		memory_search_field(memory_search_alignment_id, '1', 'Byte alignment', view.alignment,
			ui2.rect(128, y, 100, 28), ready),
		diff_option('memory-search-selection-only', 'Selection only', selection_only,
			ui2.rect(if narrow { 12 } else { 241 }, y + selection_height, 145, 28),
			ready && (selection_only || app.memory.selected_ranges().len > 0)),
		diff_option('memory-search-instructions', 'Instructions', view.instructions,
			ui2.rect(12, filter_y, 111, 28), ready),
		diff_option('memory-search-defined', 'Defined data', view.defined_data,
			ui2.rect(128, filter_y, 119, 28), ready),
		diff_option('memory-search-undefined', 'Undefined data', view.undefined_data,
			ui2.rect(if narrow { 12 } else { 252 }, if narrow { filter_y + 34 } else { filter_y }, 133, 28), ready),
		diff_option('memory-search-loaded-blocks', 'Loaded blocks', view.loaded_blocks,
			ui2.rect(12, regions_y, 127, 28), ready),
		diff_option('memory-search-file-bytes', 'Unmapped file bytes', view.file_bytes,
			ui2.rect(145, regions_y, 166, 28), ready),
		diff_option('memory-search-highlight-matches', 'Highlight matches', view.show_highlights,
			ui2.rect(if stack_highlights { 12 } else { 317 }, regions_y + if stack_highlights {
				34.0
			} else {
				0.0
			},
				172, 28), app.format != ''),
	]
	if view.encoding.text() {
		children << [
			workspace_button('memory-search-ascii', 'ASCII', ui2.rect(12, options_y, 50, 28),
				view.encoding == .ascii, ready),
			workspace_button('memory-search-utf8', 'UTF-8', ui2.rect(66, options_y, 54, 28),
				view.encoding == .utf8, ready),
			workspace_button('memory-search-utf16le', 'UTF-16LE', ui2.rect(124, options_y, 76, 28),
				view.encoding == .utf16le, ready),
			workspace_button('memory-search-utf16be', 'UTF-16BE', ui2.rect(204, options_y, 76, 28),
				view.encoding == .utf16be, ready),
			diff_option('memory-search-ignore-case', 'Ignore case', view.ignore_case,
				ui2.rect(12, options_y + 35, 118, 28), ready),
			diff_option('memory-search-escape-sequences', 'Escape sequences', view.escape_sequences,
				ui2.rect(134, options_y + 35, 138, 28), ready),
		]
	}
	if view.encoding.numeric() || view.encoding == .hex {
		order := view.selected_byte_order()
		children << workspace_button('memory-search-little', 'Little endian', ui2.rect(12, options_y, 102, 28),
			order == 'little', ready)
		children << workspace_button('memory-search-big', 'Big endian', ui2.rect(120, options_y, 94, 28),
			order == 'big', ready)
	}
	if view.encoding == .decimal {
		width_button := if narrow { 40.0 } else { 42.0 }
		gap := if narrow { 2.0 } else { 4.0 }
		for index, bits in [8, 16, 32, 64] {
			children << workspace_button('memory-search-width:${bits}', '${bits}-bit',
				ui2.rect(12 + (width_button + gap) * index, options_y + 35, width_button, 28),
				view.width == bits, ready)
		}
		children << diff_option('memory-search-unsigned', 'Unsigned', view.unsigned,
			ui2.rect(if narrow { 182 } else { 198 }, options_y + 35, 100, 28), ready)
	}
	return children, regions_y + if stack_highlights { 69.0 } else { 35.0 }
}

fn (view &MemorySearchView) find_controls(width f64, y f64, ready bool) ([]ui2.Element, f64) {
	narrow := width < memory_search_narrow_width
	find_buttons_y := y + if narrow { 34.0 } else { 0.0 }
	find_buttons_x := if narrow { 12.0 } else { width - 223 }
	find_width := if narrow { width - 112 } else { width - 329 }
	can_find := ready && view.pattern != '' && view.has_search_scope() && view.find_from.trim_space() != ''
	children := [
		label('Find from', 12, y, 84, 28, 12, muted, false),
		memory_search_field(memory_search_find_from_id, 'Address', 'Find from address', view.find_from,
			ui2.rect(100, y, find_width, 28), ready),
		workspace_button('memory-search-find-previous', 'Find Previous',
			ui2.rect(find_buttons_x, find_buttons_y, 112, 28), false, can_find),
		workspace_button('memory-search-find-next', 'Find Next',
			ui2.rect(find_buttons_x + 118, find_buttons_y, 93, 28), false, can_find),
	]
	return children, find_buttons_y + 35
}

fn (app &Workbench) memory_search_results(width f64, height f64, status_y f64, ready bool) []ui2.Element {
	view := &app.memory_search
	count := view.result.matches.len
	matches := view.visible_matches()
	visible_count := matches.len
	has_bulk := view.has_bulk_results()
	has_pager := has_bulk && !view.table.active()
	show_results := view.show_match_table()
	stack_actions := show_results && width < memory_search_actions_width
	action_y := status_y + if stack_actions { 31.0 } else { 0.0 }
	stack_pager := show_results && has_pager && width < memory_search_pager_width
	pager_y := action_y + if stack_pager { 31.0 } else { 0.0 }
	note := if view.merge.operation != .replace {
		if view.merge.cancelled {
			'Cancelling search combination…'
		} else {
			'Combining searches…'
		}
	} else if view.table.loading {
		if !view.table.customized() {
			'Cancelling result loading…'
		} else {
			'Loading all search results…'
		}
	} else if view.busy {
		'Searching mapped bytes…'
	} else if view.show_recent {
		'Recent searches'
	} else if view.selected_matches.len > 0 {
		'${view.selected_matches.len} selected'
	} else if view.note != '' {
		view.note
	} else if view.table.active() && view.table.text.trim_space() != '' {
		'${visible_count} filtered ${if visible_count == 1 { 'match' } else { 'matches' }}'
	} else if view.table.active() {
		'${visible_count} sorted ${if visible_count == 1 { 'match' } else { 'matches' }}'
	} else if app.format == '' {
		app.status
	} else if !view.has_code_types() {
		'Select at least one code type to search.'
	} else if !view.loaded_blocks && !view.file_bytes {
		'Select at least one memory region to search.'
	} else if (has_bulk || view.removed_matches.len > 0) && visible_count == 0 {
		'No visible matches on this page.'
	} else if (view.removed_matches.len > 0 || view.find_order.len > 0) && visible_count > 0 {
		'${visible_count} visible ${if visible_count == 1 { 'match' } else { 'matches' }}'
	} else if count > 0 {
		'${view.previous.len * memory_search_page_size + 1}–${view.previous.len * memory_search_page_size + count} matches'
	} else if view.selection_scope.len > 0 {
		'Searching is limited to the selected bytes.'
	} else if view.hide_search {
		''
	} else {
		'Leave addresses blank to search all mapped ranges.'
	}
	mut children := []ui2.Element{}
	list_y := pager_y + 32 + if show_results { memory_search_filter_height } else { 0.0 }
	list_frame := ui2.rect(12, list_y, width - 24, math.max(height - list_y - 12, 1))
	if view.show_recent {
		children << view.recent_searches(list_frame)
	} else if show_results {
		remove_x := width - if has_pager && !stack_pager { 268 } else { 144 }
		children << workspace_button('memory-search-make-selection', 'Select in Memory',
			ui2.rect(remove_x - 130, action_y, 124, 26), false, ready && view.selected_matches.len > 0)
		if view.merge.operation != .replace {
			children << workspace_button('memory-search-combine-cancel', 'Cancel Combine',
				ui2.rect(remove_x, action_y, 132, 26), false, !view.merge.cancelled)
		} else {
			children << workspace_button('memory-search-remove-selected', 'Remove selected',
				ui2.rect(remove_x, action_y, 132, 26), false, ready && view.selected_matches.len > 0)
		}
		if has_pager {
			children << workspace_button('memory-search-prev', 'Previous', ui2.rect(width - 132, pager_y, 66, 26),
				false, ready && view.previous.len > 0)
			children << workspace_button('memory-search-next', 'Next', ui2.rect(width - 60, pager_y, 48, 26),
				false, ready && view.result.next != '')
		}
		children << view.match_filter_controls(width, pager_y + 32, ready || view.table.loading)
		children << view.match_list(list_frame, matches)
	}
	reserved := if show_results && !stack_actions {
		if has_pager { 422 } else { 298 }
	} else {
		24
	}
	children << label(note, 12, status_y, width - reserved, 26, 12, muted, false)
	return children
}

fn (view &MemorySearchView) match_filter_controls(width f64, y f64, enabled bool) []ui2.Element {
	button_width := if view.table.loading { 106.0 } else { 71.0 }
	action := if view.table.loading {
		'memory-search-cancel-table-load'
	} else {
		'memory-search-clear-filter'
	}
	title := if view.table.loading { 'Cancel Loading' } else { 'Clear Filter' }
	return [
		ui2.Element{
			...ui2.text_field_with_change(memory_search_filter_id, 'Filter results', view.table.text,
				ui2.rect(12, y, width - button_width - 30, 28), ui2.BoxStyle{ bg: header_bg, radius: 5 },
				ui2.TextStyle{ color: text_fg, size: 13 }, ui2.keyboard_default)
			enabled:             enabled
			autocorrect:         false
			accessibility_label: 'Filter results'
			tooltip:             'Filter all results by address, bytes, value, label, or code unit'
		},
		workspace_button(action, title, ui2.rect(width - button_width - 12, y, button_width, 28),
			false, enabled && if view.table.loading {
				view.table.customized()
			} else {
				view.table.text != ''
			}),
	]
}
