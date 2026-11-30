module metadata

import math

fn source_reporters(sites &[]SourceSite, index &SourceCallIndex, texts &SourceTexts) []Reporter {
	mut out := []Reporter{}
	mut start := 0
	for start < sites.len {
		callee := sites[start].callee
		mut end := start + 1
		for end < sites.len && sites[end].callee == callee { end++ }
		if end - start >= 4 {
			calls := index.counts[source_callee_key(callee)] or { u32(0) }
			group := sites[start..end].clone()
			if reporter := source_classify(callee, calls, &group, texts) { out << reporter }
		}
		start = end
	}
	return out
}

fn source_classify(callee SourceCallee, calls u32, sites &[]SourceSite, texts &SourceTexts) ?Reporter {
	mut paths := [10]u32{}
	for site in sites {
		for k, arg in site.args { if _ := texts.path_id(arg) { paths[k]++ } }
	}
	mut file := 0
	for k in 1 .. 10 { if paths[k] > paths[file] { file = k } }
	count := paths[file]
	if count < 4 || u64(count) * 2 < u64(math.max(calls, count)) { return none }
	mut with_path := []int{}
	mut callers := map[int]bool{}
	for i, site in sites {
		if _ := texts.path_id(site.args[file]) {
			with_path << i
			callers[site.function] = true
		}
	}
	if callers.len < 2 { return none }
	n := u32(with_path.len)
	mut stats := [10]PositionStats{}
	for k in 0 .. 10 {
		mut values := map[u64]bool{}
		for i in with_path {
			arg := sites[i].args[k]
			if source_line_of(arg) > 0 { stats[k].lines++ }
			if arg.kind == .integer { values[arg.value] = true }
			if id := texts.text_id(arg) {
				stats[k].strings++
				values[u64(id) | (u64(1) << 63)] = true
				if texts.kinds[id].path { stats[k].paths++ }
				if texts.kinds[id].function { stats[k].functions++ }
			}
		}
		stats[k].distinct = u32(values.len)
	}
	mut roles := [10]SourceRole{}
	roles[file] = .file
	mut line := -1
	for k in 0 .. 10 {
		if k == file || u64(stats[k].lines) * 5 < u64(n) * 4 || (n >= 4 && stats[k].distinct < 2) {
			continue
		}
		if line < 0 || stats[k].distinct > stats[line].distinct || (stats[k].distinct == stats[line].distinct && stats[k].lines > stats[line].lines) {
			line = k
		}
	}
	if line >= 0 { roles[line] = .line }
	mut function := -1
	for k in 0 .. 10 {
		if roles[k] != .other || u64(stats[k].functions) * 5 < u64(n) * 4 || (n >= 4 && stats[k].distinct < 2) {
			continue
		}
		if function < 0 || stats[k].functions > stats[function].functions { function = k }
	}
	if function >= 0 { roles[function] = .function }
	for k in 0 .. 10 {
		if roles[k] == .other && u64(stats[k].strings) * 2 >= u64(n) { roles[k] = .message }
	}
	return Reporter{ callee: callee, calls: calls, sites: n, callers: u32(callers.len), file: file, line: line, function: function, roles: roles, stats: stats }
}
