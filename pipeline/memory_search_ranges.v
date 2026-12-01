// SPDX-License-Identifier: MIT
module pipeline

import math

struct MemorySearchRegion {
	mapping int
	start   u64
	end     u64
}

fn (s &Session) memory_search_regions(selected []MemorySearchRange, lower u64, upper u64) ![]MemorySearchRegion {
	mut bounds := []MemorySearchRange{cap: selected.len}
	if selected.len == 0 {
		bounds << MemorySearchRange{ start: lower, end: upper }
	} else {
		mut sorted := selected.clone()
		sorted.sort(a.start < b.start)
		for selection in sorted {
			if selection.start >= selection.end {
				return error('Each memory selection range must have a start before its end.')
			}
			start := math.max(selection.start, lower)
			end := math.min(selection.end, upper)
			if start >= end { continue }
			if bounds.len > 0 && start <= bounds.last().end {
				previous := bounds.pop()
				bounds << MemorySearchRange{ start: previous.start, end: math.max(previous.end, end) }
			} else {
				bounds << MemorySearchRange{ start: start, end: end }
			}
		}
	}
	mut regions := []MemorySearchRegion{}
	mut first := 0
	for i, mapping in s.img.mappings {
		end := mapping.va + mapping.size
		for first < bounds.len && bounds[first].end <= mapping.va {
			first++
		}
		for j := first; j < bounds.len && bounds[j].start < end; j++ {
			regions << MemorySearchRegion{
				mapping: i
				start:   math.max(mapping.va, bounds[j].start)
				end:     math.min(end, bounds[j].end)
			}
		}
	}
	return regions
}
