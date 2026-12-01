module main

import encoding.utf8
import ui2

const memory_search_filter_id = 'memory-search-filter'

struct MemorySearchFilter {
mut:
	text     string
	loading  bool
	complete bool
	bulk     []ServiceMemoryBytes
	rows     []ServiceMemoryBytes
}

fn (filter &MemorySearchFilter) active() bool {
	return !filter.loading && filter.text.trim_space() != ''
}

fn (view &MemorySearchView) has_bulk_results() bool {
	return view.result.matches.len > 0 || view.previous.len > 0 || view.result.next != ''
}

fn (view &MemorySearchView) show_match_table() bool {
	return !view.show_recent && (view.has_bulk_results() || view.filter.text != ''
		|| view.find_order.any(it !in view.removed_matches))
}

fn (hit &ServiceMemoryBytes) matches_result_filter(needle string, hex_needle string) bool {
	return needle == '' || hit.address.contains(needle) || hit.hex.contains(hex_needle)
		|| utf8.to_lower(hit.value).contains(needle) || utf8.to_lower(hit.context.label).contains(needle)
		|| utf8.to_lower(hit.context.unit).contains(needle)
}

fn (mut view MemorySearchView) refresh_match_filter() {
	if !view.filter.active() { return }
	needle := utf8.to_lower(view.filter.text.trim_space())
	bulk := if view.combined {
		view.combined_rows
	} else if view.filter.complete {
		view.filter.bulk
	} else {
		view.result.matches
	}
	view.filter.rows = view.matches_with_directions(bulk, needle)
	view.keep_visible_match_selection()
}

fn (mut view MemorySearchView) keep_visible_match_selection() {
	if view.selected_matches.len == 0 { return }
	mut selected := map[string]bool{}
	for row in view.visible_matches() {
		if row.address in view.selected_matches {
			selected[row.address] = true
		}
	}
	view.selected_matches = selected
}

fn (mut app Workbench) edit_memory_match_filter(text string) {
	mut view := &app.memory_search
	if view.filter.text == text { return }
	view.filter.text = text
	view.note = ''
	ui2.scroll_to_offset(memory_search_list_id, 0)
	if view.filter.loading { return }
	if !view.filter.active() {
		view.filter.rows = []
		view.keep_visible_match_selection()
		return
	}
	if !view.combined && !view.filter.complete && (view.result.next != '' || view.previous.len > 0) {
		if saved := view.bulk_request {
			view.filter.loading = true
			view.busy = true
			app.request_memory_replay_page(saved, '')
			return
		}
	}
	view.refresh_match_filter()
}

fn (mut app Workbench) receive_memory_filter_page(update Update) {
	mut view := &app.memory_search
	if update.err != '' || view.filter.text.trim_space() == '' {
		view.filter = MemorySearchFilter{}
		view.busy = false
		view.note = update.err
		return
	}
	view.filter.bulk << update.memory_search.matches
	if update.memory_search.next != '' {
		if saved := view.bulk_request {
			app.request_memory_replay_page(saved, update.memory_search.next)
			return
		}
	}
	view.filter.loading = false
	view.filter.complete = true
	view.busy = false
	view.highlighted_bulk.clear()
	view.highlights_dirty = true
	view.refresh_match_filter()
}
