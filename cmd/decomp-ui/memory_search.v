module main

import strconv
import ui2

const memory_search_pattern_id = 'memory-search-pattern'
const memory_search_start_id = 'memory-search-start'
const memory_search_end_id = 'memory-search-end'
const memory_search_alignment_id = 'memory-search-alignment'
const memory_search_list_id = 'memory-search-results'
const memory_search_page_size = 100

enum MemorySearchEncoding {
	hex
	binary
	utf8
	utf16le
	decimal
	float
	double
}

fn (encoding MemorySearchEncoding) numeric() bool {
	return encoding in [.decimal, .float, .double]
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

struct MemorySearchView {
mut:
	pattern    string
	encoding   MemorySearchEncoding
	start      string
	end        string
	alignment  string
	width      int = 32
	unsigned   bool
	byte_order string = 'little'
	resume     string
	previous   []string
	result     ServiceMemorySearch
	move       MemorySearchMove
	busy       bool
	note       string
}

fn (mut view MemorySearchView) clear_results() {
	view.result = ServiceMemorySearch{}
	view.previous.clear()
	view.resume = ''
	view.note = ''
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
		op:         'search_memory'
		pattern:    app.memory_search.pattern
		encoding:   app.memory_search.encoding.str()
		address:    app.memory_search.start
		end:        app.memory_search.end
		resume:     resume
		limit:      memory_search_page_size
		alignment:  alignment
		width:      app.memory_search.width
		unsigned:   app.memory_search.unsigned
		byte_order: app.memory_search.byte_order
	}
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
		'memory-search-hex', 'memory-search-binary', 'memory-search-utf8', 'memory-search-utf16le',
		'memory-search-decimal', 'memory-search-float', 'memory-search-double',
		'memory-search-little', 'memory-search-big', 'memory-search-unsigned' {
			match event {
				memory_search_pattern_id { app.memory_search.pattern = ui2.text(event) }
				memory_search_start_id { app.memory_search.start = ui2.text(event) }
				memory_search_end_id { app.memory_search.end = ui2.text(event) }
				memory_search_alignment_id { app.memory_search.alignment = ui2.text(event) }
				'memory-search-hex' { app.memory_search.encoding = .hex }
				'memory-search-binary' { app.memory_search.encoding = .binary }
				'memory-search-utf8' { app.memory_search.encoding = .utf8 }
				'memory-search-decimal' { app.memory_search.encoding = .decimal }
				'memory-search-float' { app.memory_search.encoding = .float }
				'memory-search-double' { app.memory_search.encoding = .double }
				'memory-search-little' { app.memory_search.byte_order = 'little' }
				'memory-search-big' { app.memory_search.byte_order = 'big' }
				'memory-search-unsigned' {
					app.memory_search.unsigned = !app.memory_search.unsigned
				}
				else { app.memory_search.encoding = .utf16le }
			}
			app.memory_search.clear_results()
		}
		'memory-search-run' { app.request_memory_search(.first) }
		'memory-search-prev' { app.request_memory_search(.previous) }
		'memory-search-next' { app.request_memory_search(.next) }
		else {
			if event.starts_with('memory-search-width:') {
				app.memory_search.width = event.all_after(':').int()
				app.memory_search.clear_results()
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
