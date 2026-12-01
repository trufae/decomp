module main

import math

fn (mut view MemorySearchView) record_highlight_page(matches []ServiceMemoryBytes) {
	for hit in matches {
		if range := hit.memory_range() {
			view.highlighted_bulk[hit.address] = range
		}
	}
	view.highlights_dirty = true
}

fn (view &MemorySearchView) has_highlight_results() bool {
	return view.highlighted_bulk.len > 0 || view.combined_rows.len > 0 || view.find_matches.len > 0
}

fn (mut view MemorySearchView) rebuild_highlight_ranges() {
	if !view.highlights_dirty { return }
	mut ranges := []MemorySelection{}
	for address, range in view.highlighted_bulk {
		if address !in view.removed_matches && address !in view.find_matches {
			ranges << range
		}
	}
	for hit in view.combined_rows {
		if hit.address in view.removed_matches || hit.address in view.find_matches { continue }
		if range := hit.memory_range() { ranges << range }
	}
	for address, hit in view.find_matches {
		if address in view.removed_matches { continue }
		if range := hit.memory_range() { ranges << range }
	}
	view.highlight_ranges = coalesce_memory_selections(mut ranges)
	view.highlights_dirty = false
}

fn (mut view MemorySearchView) memory_highlight_mask(page MemoryPage, file bool) []bool {
	if !view.show_highlights || page.length == 0 { return [] }
	view.rebuild_highlight_ranges()
	ranges := view.highlight_ranges
	// Locate the first interval in this address space that can meet the page.
	mut low := 0
	mut high := ranges.len
	for low < high {
		middle := low + (high - low) / 2
		range := ranges[middle]
		if (file && !range.file) || (range.file == file && range.end <= page.start) {
			low = middle + 1
		} else {
			high = middle
		}
	}
	page_end := page.start + u64(page.length)
	mut mask := []bool{}
	for i in low .. ranges.len {
		range := ranges[i]
		if range.file != file || range.start >= page_end { break }
		if mask.len == 0 { mask = []bool{len: page.length} }
		first := int(math.max(range.start, page.start) - page.start)
		last := int(math.min(range.end, page_end) - page.start)
		for index in first .. last {
			mask[index] = true
		}
	}
	return mask
}
