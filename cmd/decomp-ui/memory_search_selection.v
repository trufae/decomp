module main

import math

fn (view &MemorySearchView) visible_match_addresses() []string {
	mut addresses := []string{cap: view.result.matches.len + 1}
	if view.find_match.address != '' {
		addresses << view.find_match.address
	}
	for hit in view.result.matches {
		if hit.address != view.find_match.address && hit.address !in view.removed_matches {
			addresses << hit.address
		}
	}
	return addresses
}

fn (mut view MemorySearchView) handle_match_selection(event string) bool {
	if view.show_recent { return false }
	match event {
		'memory-search-select-all' {
			addresses := view.visible_match_addresses()
			clear := view.selected_matches.len == addresses.len
			view.selected_matches.clear()
			if !clear {
				for address in addresses {
					view.selected_matches[address] = true
				}
			}
		}
		'memory-search-remove-selected' {
			if view.selected_matches.len == 0 { return true }
			for address, _ in view.selected_matches {
				view.removed_matches[address] = true
				if address == view.find_match.address {
					view.find_match = ServiceMemoryBytes{}
				}
			}
			view.selected_matches.clear()
			view.note = ''
		}
		else {
			if !event.starts_with('memory-search-select:') { return false }
			address := event.all_after(':')
			if address in view.selected_matches {
				view.selected_matches.delete(address)
			} else if address in view.visible_match_addresses() {
				view.selected_matches[address] = true
			}
		}
	}
	return true
}

fn (view &MemorySearchView) selected_match_ranges() []MemorySelection {
	mut hits := []MemorySelection{cap: view.selected_matches.len}
	for index, hit in [view.find_match, ...view.result.matches] {
		if hit.address !in view.selected_matches || hit.address in view.removed_matches { continue }
		if index > 0 && hit.address == view.find_match.address { continue }
		start := parse_memory_address(hit.address) or { continue }
		if hit.length <= 0 || u64(hit.length) > ~u64(0) - start { continue }
		hits << MemorySelection{ start: start, end: start + u64(hit.length) }
	}
	hits.sort(a.start < b.start)
	mut ranges := []MemorySelection{cap: hits.len}
	for hit in hits {
		if ranges.len > 0 && hit.start <= ranges.last().end {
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
	app.inspect_memory(ranges[0].start)
}
