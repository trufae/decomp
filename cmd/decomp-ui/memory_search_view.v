module main

import math
import ui2

const memory_search_row_height = 31.0
const memory_search_narrow_width = 420.0

fn memory_search_field(id string, hint string, title string, value string, frame ui2.Rect, enabled bool) ui2.Element {
	return ui2.Element{
		...ui2.text_field_with_change_and_submit(id, 'memory-search-run', hint, value, frame,
			ui2.BoxStyle{ bg: header_bg, radius: 5 }, ui2.TextStyle{ color: text_fg, size: 13 }, ui2.keyboard_default)
		enabled:             enabled
		autocorrect:         false
		accessibility_label: title
	}
}

fn memory_search_preview(hex string) string {
	mut groups := []string{cap: 24}
	for i := 0; i + 1 < hex.len && i < 48; i += 2 {
		groups << hex[i..i + 2]
	}
	preview := groups.join(' ')
	return if hex.len > 48 { '${preview} …' } else { preview }
}

fn (view &MemorySearchView) match_list(frame ui2.Rect) ui2.Element {
	mut rows := []ui2.Element{cap: view.result.matches.len}
	hex_x := if frame.width >= 390 { 170.0 } else { 146.0 }
	for index, hit in view.result.matches {
		preview := memory_search_preview(hit.hex)
		rows << ui2.Element{
			...ui2.button_view('memory-search-hit:${index}', ui2.rect(0, f64(index) * memory_search_row_height,
				frame.width, memory_search_row_height), ui2.BoxStyle{
				bg: if index % 2 == 0 { workspace_bg } else { panel_bg }
			}, [
				memory_mono(hit.address, ui2.rect(10, 0, hex_x - 17, memory_search_row_height), accent, .left, true),
				memory_mono(preview, ui2.rect(hex_x, 0, frame.width - hex_x - 10, memory_search_row_height), text_fg, .left, false),
			])
			enabled:             !view.busy
			accessibility_label: '${hit.address}, ${hit.length} bytes, ${preview}. Open in Memory.'
			tooltip:             'Open ${hit.address} in Memory'
		}
	}
	return ui2.scroll_persistent(memory_search_list_id, frame, workspace_bg, rows)
}

fn (app &Workbench) memory_search_panel(frame ui2.Rect) ui2.Element {
	minimum := 330.0 + if frame.width < memory_search_narrow_width { 34.0 } else { 0.0 } +
		memory_search_options_height(app.memory_search.encoding)
	if frame.height < minimum {
		return ui2.scroll_with_mode('memory-search-panel-scroll', frame, workspace_bg, .vertical_only, [
			app.memory_search_contents(ui2.rect(0, 0, frame.width, minimum)),
		])
	}
	return app.memory_search_contents(frame)
}

fn memory_search_options_height(encoding MemorySearchEncoding) f64 {
	if encoding == .decimal || encoding.text() { return 70 }
	if encoding.numeric() || encoding == .hex { return 35 }
	return 0
}

fn (app &Workbench) memory_search_contents(frame ui2.Rect) ui2.Element {
	view := &app.memory_search
	ready := app.format != '' && !view.busy
	pattern_hint := match view.encoding {
		.hex { 'Hex groups, e.g. 1234 8? .' }
		.binary { 'Binary bytes, e.g. 01111111 01??01.1' }
		.decimal { 'Decimal integers, e.g. 42 120' }
		.float, .double { 'Floating-point values, e.g. 3.14 -0.0' }
		else {
			if view.escape_sequences { 'Text, e.g. Line\\n' } else { 'Literal text' }
		}
	}
	range_width := (frame.width - 31) / 2
	narrow := frame.width < memory_search_narrow_width
	offset := if narrow { 34.0 } else { 0.0 }
	alignment_y := 171 + offset
	options_y := alignment_y + 35
	status_y := 211 + offset + memory_search_options_height(view.encoding)
	count := view.result.matches.len
	note := if view.busy {
		'Searching mapped bytes…'
	} else if view.note != '' {
		view.note
	} else if app.format == '' {
		app.status
	} else if count > 0 {
		'${view.previous.len * memory_search_page_size + 1}–${view.previous.len * memory_search_page_size + count} matches'
	} else {
		'Leave addresses blank to search all mapped ranges.'
	}
	mut children := [
		label('Search Memory', 12, 6, frame.width - 24, 27, 15, text_fg, true),
		workspace_button('memory-search-hex', 'Hex', ui2.rect(12, 40, 46, 28), view.encoding == .hex, ready),
		workspace_button('memory-search-binary', 'Binary', ui2.rect(64, 40, 59, 28), view.encoding == .binary, ready),
		workspace_button('memory-search-text', 'Text', ui2.rect(129, 40, 58, 28), view.encoding.text(), ready),
		memory_search_field(memory_search_pattern_id, pattern_hint, 'Byte pattern', view.pattern,
			ui2.rect(12, 76 + offset, frame.width - 97, 32), ready),
		workspace_button('memory-search-run', 'Search', ui2.rect(frame.width - 78, 76 + offset, 66, 32), true,
			ready && view.pattern != ''),
		label('Start address', 12, 112 + offset, range_width, 19, 12, muted, false),
		label('End address (exclusive)', 19 + range_width, 112 + offset, range_width, 19, 12, muted, false),
		memory_search_field(memory_search_start_id, 'Optional', 'Start address', view.start,
			ui2.rect(12, 134 + offset, range_width, 29), ready),
		memory_search_field(memory_search_end_id, 'Optional', 'Exclusive end address', view.end,
			ui2.rect(19 + range_width, 134 + offset, range_width, 29), ready),
		label('Alignment (bytes)', 12, alignment_y, 115, 28, 12, muted, false),
		memory_search_field(memory_search_alignment_id, '1', 'Byte alignment', view.alignment,
			ui2.rect(128, alignment_y, 100, 28), ready),
	]
	format_x := if narrow { 12.0 } else { 193.0 }
	format_y := 40 + offset
	children << [
		workspace_button('memory-search-decimal', 'Decimal', ui2.rect(format_x, format_y, 78, 28),
			view.encoding == .decimal, ready),
		workspace_button('memory-search-float', 'Float', ui2.rect(format_x + 84, format_y, 55, 28),
			view.encoding == .float, ready),
		workspace_button('memory-search-double', 'Double', ui2.rect(format_x + 145, format_y, 68, 28),
			view.encoding == .double, ready),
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
	if count > 0 {
		children << workspace_button('memory-search-prev', 'Previous', ui2.rect(frame.width - 132, status_y, 66, 26),
			false, ready && view.previous.len > 0)
		children << workspace_button('memory-search-next', 'Next', ui2.rect(frame.width - 60, status_y, 48, 26),
			false, ready && view.result.next != '')
		children << view.match_list(ui2.rect(12, status_y + 32, frame.width - 24, math.max(frame.height - status_y - 44, 1)))
	}
	children << label(note, 12, status_y, frame.width - if count > 0 { 152 } else { 24 }, 26, 12, muted, false)
	return panel(frame, children)
}
