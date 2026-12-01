module main

import math

fn (mut view MemorySearchView) add_find_match(hit ServiceMemoryBytes) {
	if hit.address !in view.find_matches {
		view.find_order << hit.address
	}
	view.find_matches[hit.address] = hit
	view.removed_matches.delete(hit.address)
	view.highlights_dirty = true
	view.find_highlight = hit.address
	view.find_from = hit.address
	view.note = 'Found a match at ${hit.address}.'
	view.refresh_match_filter()
}

fn (view &MemorySearchView) match_is_visible(address string) bool {
	if view.filter.active() { return view.filter.rows.any(it.address == address) }
	return address !in view.removed_matches
		&& (address in view.find_matches || view.result.matches.any(it.address == address))
}

fn (view &MemorySearchView) visible_matches() []ServiceMemoryBytes {
	if view.filter.active() { return view.filter.rows }
	return view.matches_with_directions(view.result.matches, '')
}

fn (view &MemorySearchView) matches_with_directions(bulk []ServiceMemoryBytes, needle string) []ServiceMemoryBytes {
	hex_needle := needle.replace(' ', '')
	mut matches := []ServiceMemoryBytes{}
	if view.find_highlight != '' {
		hit := view.find_matches[view.find_highlight]
		if hit.matches_result_filter(needle, hex_needle) { matches << hit }
	}
	for i := view.find_order.len - 1; i >= 0; i-- {
		address := view.find_order[i]
		if address != view.find_highlight && address !in view.removed_matches {
			hit := view.find_matches[address]
			if hit.matches_result_filter(needle, hex_needle) { matches << hit }
		}
	}
	for hit in bulk {
		if hit.address !in view.find_matches && hit.address !in view.removed_matches
			&& hit.matches_result_filter(needle, hex_needle) {
			matches << hit
		}
	}
	return matches
}

fn (mut view MemorySearchView) handle_match_selection(event string) bool {
	if view.show_recent { return false }
	match event {
		'memory-search-select-all' {
			matches := view.visible_matches()
			clear := view.selected_matches.len == matches.len
			view.selected_matches.clear()
			if !clear {
				for hit in matches {
					view.selected_matches[hit.address] = true
				}
			}
		}
		'memory-search-remove-selected' {
			if view.selected_matches.len == 0 { return true }
			for address, _ in view.selected_matches {
				view.removed_matches[address] = true
				if address == view.find_highlight {
					view.find_highlight = ''
				}
			}
			view.selected_matches.clear()
			view.note = ''
			view.highlights_dirty = true
			view.refresh_match_filter()
		}
		else {
			if !event.starts_with('memory-search-select:') { return false }
			address := event.all_after(':')
			if address in view.selected_matches {
				view.selected_matches.delete(address)
			} else if view.match_is_visible(address) {
				view.selected_matches[address] = true
			}
		}
	}
	return true
}

fn (view &MemorySearchView) selected_match_ranges() []MemorySelection {
	mut hits := []MemorySelection{cap: view.selected_matches.len}
	for hit in view.visible_matches() {
		if hit.address !in view.selected_matches { continue }
		if range := hit.memory_range() { hits << range }
	}
	return coalesce_memory_selections(mut hits)
}

fn (hit &ServiceMemoryBytes) memory_range() ?MemorySelection {
	location := parse_memory_location(hit.address)?
	if hit.length <= 0 || u64(hit.length) > ~u64(0) - location.address { return none }
	return MemorySelection{
		start: location.address
		end:   location.address + u64(hit.length)
		file:  location.file
	}
}

fn coalesce_memory_selections(mut hits []MemorySelection) []MemorySelection {
	hits.sort_with_compare(fn (a &MemorySelection, b &MemorySelection) int {
		if a.file != b.file { return if a.file { 1 } else { -1 } }
		if a.start == b.start { return 0 }
		return if a.start < b.start { -1 } else { 1 }
	})
	mut ranges := []MemorySelection{cap: hits.len}
	for hit in hits {
		if ranges.len > 0 && hit.file == ranges.last().file && hit.start <= ranges.last().end {
			ranges[ranges.len - 1].end = math.max(ranges.last().end, hit.end)
		} else {
			ranges << hit
		}
	}
	return ranges
}

fn (mut app Workbench) select_memory_matches() {
	if app.memory_search.show_recent { return }
	ranges := app.memory_search.selected_match_ranges()
	if ranges.len == 0 { return }
	app.page = .memory
	app.memory.selection_anchor = none
	app.memory.match_selection = ranges
	app.inspect_memory_space(ranges[0].start, ranges[0].file)
}
