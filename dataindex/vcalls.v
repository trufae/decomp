// Copyright (c) 2026 Dimitri Fourny and V decomp contributors. MIT license.
module dataindex

pub struct VirtualSite {
pub:
	function int
	site     u64
	class_id int = -1
	offset   i64
	slot     u32
	resolved u64
	args     u16
}

pub struct VirtualIndex implements IClone {
pub:
	sites   []VirtualSite
	by_slot []VirtualSite
}

pub fn virtual_index(lists &[][]VirtualSite) VirtualIndex {
	mut sites := []VirtualSite{}
	for list in *lists { sites << list }
	sites.sort_with_compare(fn (a &VirtualSite, b &VirtualSite) int {
		if a.function != b.function { return a.function - b.function }
		return if a.site < b.site {
			-1
		} else if a.site > b.site {
			1
		} else {
			0
		}
	})
	mut by_slot := sites.filter(it.class_id >= 0)
	by_slot.sort_with_compare(fn (a &VirtualSite, b &VirtualSite) int {
		if a.class_id != b.class_id { return a.class_id - b.class_id }
		if a.offset != b.offset { return if a.offset < b.offset { -1 } else { 1 } }
		if a.slot != b.slot { return if a.slot < b.slot { -1 } else { 1 } }
		if a.function != b.function { return a.function - b.function }
		return if a.site < b.site {
			-1
		} else if a.site > b.site {
			1
		} else {
			0
		}
	})
	return VirtualIndex{ sites: sites, by_slot: by_slot }
}

pub fn (index &VirtualIndex) of_function(function int) []VirtualSite {
	mut lo := 0
	mut hi := index.sites.len
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if index.sites[mid].function < function { lo = mid + 1 } else { hi = mid }
	}
	mut end := lo
	for end < index.sites.len && index.sites[end].function == function { end++ }
	return index.sites[lo..end].clone()
}

fn slot_compare(site VirtualSite, class_id int, offset i64, slot u32) int {
	if site.class_id != class_id { return site.class_id - class_id }
	if site.offset != offset { return if site.offset < offset { -1 } else { 1 } }
	return if site.slot < slot {
		-1
	} else if site.slot > slot {
		1
	} else {
		0
	}
}

pub fn (index &VirtualIndex) at_slot(class_id int, offset i64, slot u32) []VirtualSite {
	mut lo := 0
	mut hi := index.by_slot.len
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if slot_compare(index.by_slot[mid], class_id, offset, slot) < 0 {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	mut end := lo
	for end < index.by_slot.len && slot_compare(index.by_slot[end], class_id, offset, slot) == 0 {
		end++
	}
	return index.by_slot[lo..end].clone()
}
