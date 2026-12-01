module main

import strconv
import ui2

const memory_search_pattern_id = 'memory-search-pattern'
const memory_search_start_id = 'memory-search-start'
const memory_search_end_id = 'memory-search-end'
const memory_search_alignment_id = 'memory-search-alignment'
const memory_search_list_id = 'memory-search-results'
const memory_search_preview_id = 'memory-search-pattern-preview'
const memory_search_page_size = 100

enum MemorySearchEncoding {
	hex
	binary
	ascii
	utf8
	utf16le
	utf16be
	decimal
	float
	double
}

fn (encoding MemorySearchEncoding) numeric() bool {
	return encoding in [.decimal, .float, .double]
}

fn (encoding MemorySearchEncoding) text() bool {
	return encoding in [.ascii, .utf8, .utf16le, .utf16be]
}

enum MemorySearchMove {
	first
	previous
	next
}

struct ServiceMemorySearch {
	matches []ServiceMemoryBytes
	next    string
}

struct ServiceMemoryPattern {
	bytes string
	mask  string
}

struct MemorySearchView {
mut:
	pattern           string
	encoding          MemorySearchEncoding
	text_encoding     MemorySearchEncoding = .utf8
	ignore_case       bool
	escape_sequences  bool
	start             string
	end               string
	alignment         string
	width             int = 32
	unsigned          bool
	byte_order        string = 'little'
	hex_byte_order    string = 'big'
	resume            string
	previous          []string
	result            ServiceMemorySearch
	move              MemorySearchMove
	busy              bool
	note              string
	preview           ServiceMemoryPattern
	preview_error     string
	preview_revision  int
	preview_requested int
	preview_busy      bool
}

fn (mut view MemorySearchView) clear_results() {
	view.result = ServiceMemorySearch{}
	view.previous.clear()
	view.resume = ''
	view.note = ''
}

fn (mut view MemorySearchView) clear_preview() {
	view.preview_revision++
	view.preview = ServiceMemoryPattern{}
	view.preview_error = ''
}

fn (view &MemorySearchView) pattern_request() ServiceRequest {
	return ServiceRequest{
		pattern:          view.pattern
		encoding:         view.encoding.str()
		width:            view.width
		unsigned:         view.unsigned
		byte_order:       view.selected_byte_order()
		ignore_case:      view.ignore_case
		escape_sequences: view.escape_sequences
	}
}

fn (mut app Workbench) request_memory_pattern_preview() {
	view := &app.memory_search
	if app.format == '' || view.pattern == '' || view.busy || view.preview_busy
		|| view.preview_revision == view.preview_requested {
		return
	}
	request := ServiceRequest{
		...view.pattern_request()
		op:     'preview_memory_pattern'
		cursor: view.preview_revision
	}
	// Keep at most one preview in the service queue and send the latest edit when it returns.
	if app.requests.try_push(request) == .success {
		app.memory_search.preview_requested = request.cursor
		app.memory_search.preview_busy = true
	}
}

fn (mut view MemorySearchView) receive_pattern_preview(update Update) {
	view.preview_busy = false
	if update.cursor != view.preview_revision { return }
	view.preview = update.memory_pattern
	view.preview_error = update.err
}

fn (mut app Workbench) request_memory_search(move MemorySearchMove) {
	if app.format == '' || app.memory_search.busy || app.memory_search.pattern == '' { return }
	alignment_text := app.memory_search.alignment.trim_space()
	alignment := if alignment_text == '' {
		1
	} else {
		value := strconv.parse_uint(alignment_text, 10, 31) or {
			app.memory_search.note = 'Enter a positive decimal byte alignment.'
			return
		}
		if value == 0 {
			app.memory_search.note = 'Enter a positive decimal byte alignment.'
			return
		}
		int(value)
	}
	resume := match move {
		.first { '' }
		.previous {
			if app.memory_search.previous.len == 0 { return }
			app.memory_search.previous.last()
		}
		.next {
			if app.memory_search.result.next == '' { return }
			app.memory_search.result.next
		}
	}
	app.memory_search.busy = true
	app.memory_search.move = move
	app.requests <- ServiceRequest{
		...app.memory_search.pattern_request()
		op:        'search_memory'
		address:   app.memory_search.start
		end:       app.memory_search.end
		resume:    resume
		limit:     memory_search_page_size
		alignment: alignment
	}
}

fn (view &MemorySearchView) selected_byte_order() string {
	return if view.encoding == .hex { view.hex_byte_order } else { view.byte_order }
}

fn (mut app Workbench) receive_memory_search(update Update) {
	if !app.memory_search.busy { return }
	app.memory_search.busy = false
	app.memory_search.note = update.err
	if update.err != '' { return }
	match app.memory_search.move {
		.first { app.memory_search.clear_results() }
		.previous { app.memory_search.resume = app.memory_search.previous.pop() }
		.next {
			app.memory_search.previous << app.memory_search.resume
			app.memory_search.resume = app.memory_search.result.next
		}
	}
	app.memory_search.result = update.memory_search
	if app.memory_search.result.matches.len == 0 {
		app.memory_search.note = 'No matching bytes in this range.'
	}
	ui2.scroll_to_offset(memory_search_list_id, 0)
}

fn (mut app Workbench) handle_memory_search_event(event string) bool {
	if event == 'workspace-memory-search' {
		app.page = .memory_search
		return true
	}
	if app.page != .memory_search || !event.starts_with('memory-search-') { return false }
	if app.memory_search.busy { return true }
	match event {
		memory_search_pattern_id, memory_search_start_id, memory_search_end_id,
		memory_search_alignment_id,
		'memory-search-hex', 'memory-search-binary', 'memory-search-text',
		'memory-search-ascii', 'memory-search-utf8', 'memory-search-utf16le',
		'memory-search-utf16be',
		'memory-search-ignore-case', 'memory-search-escape-sequences',
		'memory-search-decimal', 'memory-search-float', 'memory-search-double',
		'memory-search-little', 'memory-search-big', 'memory-search-unsigned' {
			match event {
				memory_search_pattern_id { app.memory_search.pattern = ui2.text(event) }
				memory_search_start_id { app.memory_search.start = ui2.text(event) }
				memory_search_end_id { app.memory_search.end = ui2.text(event) }
				memory_search_alignment_id { app.memory_search.alignment = ui2.text(event) }
				'memory-search-hex' { app.memory_search.encoding = .hex }
				'memory-search-binary' { app.memory_search.encoding = .binary }
				'memory-search-text' {
					app.memory_search.encoding = app.memory_search.text_encoding
				}
				'memory-search-ascii' { app.memory_search.encoding = .ascii }
				'memory-search-utf8' { app.memory_search.encoding = .utf8 }
				'memory-search-utf16le' { app.memory_search.encoding = .utf16le }
				'memory-search-utf16be' { app.memory_search.encoding = .utf16be }
				'memory-search-ignore-case' {
					app.memory_search.ignore_case = !app.memory_search.ignore_case
				}
				'memory-search-escape-sequences' {
					app.memory_search.escape_sequences = !app.memory_search.escape_sequences
				}
				'memory-search-decimal' { app.memory_search.encoding = .decimal }
				'memory-search-float' { app.memory_search.encoding = .float }
				'memory-search-double' { app.memory_search.encoding = .double }
				'memory-search-little', 'memory-search-big' {
					order := event.all_after_last('-')
					if app.memory_search.encoding == .hex {
						app.memory_search.hex_byte_order = order
					} else {
						app.memory_search.byte_order = order
					}
				}
				'memory-search-unsigned' {
					app.memory_search.unsigned = !app.memory_search.unsigned
				}
				else {}
			}
			if app.memory_search.encoding.text() {
				app.memory_search.text_encoding = app.memory_search.encoding
			}
			app.memory_search.clear_results()
			if event !in [memory_search_start_id, memory_search_end_id, memory_search_alignment_id] {
				app.memory_search.clear_preview()
			}
		}
		'memory-search-run' { app.request_memory_search(.first) }
		'memory-search-prev' { app.request_memory_search(.previous) }
		'memory-search-next' { app.request_memory_search(.next) }
		else {
			if event.starts_with('memory-search-width:') {
				app.memory_search.width = event.all_after(':').int()
				app.memory_search.clear_results()
				app.memory_search.clear_preview()
				return true
			}
			if !event.starts_with('memory-search-hit:') { return false }
			index := event.all_after(':').int()
			if index >= 0 && index < app.memory_search.result.matches.len {
				app.open_memory_at(app.memory_search.result.matches[index].address)
			}
		}
	}
	return true
}
