module main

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
