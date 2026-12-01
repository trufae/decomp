// SPDX-License-Identifier: MIT
module project

import os
import os.filelock
import time

const annotation_bytes_limit = 256 * 1024 * 1024

// The lock inode stays in the project, including when annotations are replaced
// or compacted. Writers acquire it before loading their destination snapshot.
pub fn lock_edits(path &string, preview bool) !filelock.FileLock {
	lock_path := os.join_path(*path, '.edit.lock')
	mut guard := filelock.new_file(lock_path.clone())
	if preview { return guard }
	if !os.is_file(os.join_path(*path, 'project.toml')) { return error('no project at ${*path}') }
	if !os.exists(lock_path) {
		mut file := os.open_append(lock_path)!
		file.close()
	}
	if !guard.wait_acquire(10 * time.second) {
		return error('project edit lock is unavailable: ${*path}')
	}
	return guard
}

// The caller holds the edit lock and loaded this snapshot under that lock.
// Validate the whole batch and publish the new log with a same-volume rename.
pub fn (mut p Project) append_transferred(records &[]Annotation, abi TargetAbi) ! {
	if records.len == 0 { return }
	mut lines := []string{cap: records.len}
	for record in *records {
		line := encode_record(&record)
		parsed := parse_record(&line)!
		p.apply(parsed)
		lines << line
	}
	p.validate_for_target(abi)!
	path := os.join_path(p.path, 'annotations.jsonl')
	if os.is_link(path) || os.is_dir(path) {
		return error('expected a regular annotation file: ${path}')
	}
	previous := read_bounded(path.clone(), annotation_bytes_limit, true)!
	separator := if previous.len == 0 || previous.ends_with('\n') { '' } else { '\n' }
	addition := separator + lines.join('\n') + '\n'
	if previous.len + addition.len > annotation_bytes_limit {
		return error('annotation log would exceed 256 MiB')
	}
	dir := os.join_path(p.path, '.annotations-${os.getpid()}-${time.now().unix_nano()}')
	os.mkdir(dir.clone(), mode: 0o700)!
	defer { os.rmdir(dir) or {} }
	file := os.join_path(dir, 'annotations.jsonl')
	defer { os.rm(file) or {} }
	os.write_file(file.clone(), previous + addition)!
	$if !windows {
		if stat := os.stat(path) { os.chmod(file.clone(), int(stat.mode & 0o777))! }
	}
	replace_annotation_log(&file, &path)!
}
