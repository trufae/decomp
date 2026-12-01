module main

import os
import time
import ui2

const memory_search_navigation_preference = 'memory-search-navigation'
const memory_search_double_click_interval = u64(500 * time.millisecond)

struct MemorySearchNavigation {
mut:
	double_click bool
	focused      string
	last_click   u64
}

fn (mut nav MemorySearchNavigation) clear_focus() {
	nav.focused = ''
	nav.last_click = 0
}

fn (mut nav MemorySearchNavigation) activate(address string, repeated bool, now u64) bool {
	open := repeated && nav.focused == address
	nav.focused = address
	nav.last_click = now
	return open
}

fn (view &MemorySearchView) focused_match() string {
	address := view.navigation.focused
	return if address != '' && view.match_is_visible(address) { address } else { '' }
}

fn (app &Workbench) memory_search_key_action(event ui2.KeyEvent, focus string) string {
	if event.cmd || event.ctrl || event.alt || event.shift || event.repeat
		|| app.format == '' || app.memory_search.busy || app.go_to.open || app.function_tags.deleting
		|| app.account_picker.open || app.model_picker.open {
		return ''
	}
	if event.code == .s && app.page in [.code, .memory] && focus !in [filter_id, memory_address_id] {
		return 'workspace-memory-search'
	}
	if event.code in [.enter, .kp_enter] && app.page == .memory_search && app.memory_search.navigation.double_click
		&& !app.memory_search.show_recent {
		address := app.memory_search.focused_match()
		if address != '' && (focus == '' || focus == 'memory-search-hit:${address}') {
			return 'memory-search-open-match'
		}
	}
	return ''
}

fn (mut app Workbench) handle_memory_search_key(event ui2.KeyEvent) bool {
	if event.code !in [.s, .enter, .kp_enter] { return false }
	action := app.memory_search_key_action(event, ui2.focused_id())
	if action == '' || !app.handle_workbench_event(action) { return false }
	if action == 'workspace-memory-search' {
		app.memory_search.hide_search = false
		app.memory_search.show_recent = false
		ui2.after(0.015, focus_memory_search_pattern)
	}
	ui2.refresh()
	return true
}

fn focus_memory_search_pattern() {
	app := workbench
	if app.page == .memory_search && !app.memory_search.busy && !app.memory_search.hide_search
		&& !app.go_to.open && !app.account_picker.open && !app.model_picker.open {
		ui2.focus(memory_search_pattern_id)
	}
}

fn (mut app Workbench) load_memory_search_navigation() {
	path := os.join_path(app.preference_dir, memory_search_navigation_preference)
	setting := os.read_file(path) or { return }
	app.memory_search.navigation.double_click = setting.trim_space() == 'double-click'
}

fn (app &Workbench) save_memory_search_navigation() ! {
	if app.preference_dir == '' { return }
	os.mkdir_all(app.preference_dir, mode: 0o700)!
	path := os.join_path(app.preference_dir, memory_search_navigation_preference)
	setting := if app.memory_search.navigation.double_click {
		'double-click\n'
	} else {
		'single-click\n'
	}
	write_memory_search_file(path, setting)!
}

fn (mut app Workbench) handle_memory_search_navigation(event string) bool {
	mut view := &app.memory_search
	if event == 'memory-search-single-click' {
		view.navigation.double_click = !view.navigation.double_click
		view.navigation.clear_focus()
		app.save_memory_search_navigation() or {
			view.note = 'Could not save result navigation preference.'
		}
		return true
	}
	if event == 'memory-search-open-match' {
		if view.navigation.double_click && !view.show_recent {
			address := view.focused_match()
			if address != '' { app.open_memory_at(address) }
		}
		return true
	}
	if !event.starts_with('memory-search-hit:') { return false }
	address := event.all_after(':')
	if view.show_recent || !view.match_is_visible(address) { return true }
	if !view.navigation.double_click {
		app.open_memory_at(address)
		return true
	}
	now := time.sys_mono_now()
	repeated := $if macos {
		memory_search_native_double_click()
	} $else {
		view.navigation.last_click > 0 && now - view.navigation.last_click <= memory_search_double_click_interval
	}
	if view.navigation.activate(address, repeated, now) {
		app.open_memory_at(address)
	} else {
		ui2.dismiss_keyboard()
	}
	return true
}
