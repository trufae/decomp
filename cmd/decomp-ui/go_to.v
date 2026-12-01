module main

import ui2

const go_to_input_id = 'go-to-query'

struct JumpLocation {
	address          string
	function_address string
	name             string
}

struct JumpResults {
	matches []JumpLocation
	total   int
}

struct GoToView {
mut:
	open      bool
	pending   bool
	query     string
	submitted string
	results   JumpResults
	selected  int
	note      string
}

fn (mut app Workbench) open_go_to() {
	if app.go_to.open || app.format == '' || app.annotations.busy || app.project_types.refreshing_project() {
		return
	}
	app.go_to = GoToView{ open: true, pending: app.go_to.pending }
	app.account_picker = ui2.SelectState{}
	app.model_picker = ui2.SelectState{}
	ui2.after(0.015, fn () { ui2.focus(go_to_input_id) })
}

fn (mut app Workbench) close_go_to() {
	app.go_to = GoToView{ pending: app.go_to.pending }
}

fn (mut app Workbench) edit_go_to(query string) {
	if query == app.go_to.query { return }
	app.go_to.query = query
	app.go_to.submitted = ''
	app.go_to.results = JumpResults{}
	app.go_to.selected = 0
	app.go_to.note = ''
}

fn (mut app Workbench) submit_go_to() {
	view := &app.go_to
	query := view.query.trim_space()
	if query == '' || view.pending { return }
	if view.submitted == query && view.results.matches.len > 0 {
		app.jump_to_location(view.results.matches[view.selected])
		return
	}
	app.go_to.pending = true
	app.go_to.submitted = query
	app.go_to.note = 'Finding location…'
	app.requests <- ServiceRequest{ op: 'go_to', name: query }
}

fn (mut app Workbench) receive_go_to(update Update) {
	app.go_to.pending = false
	if !app.go_to.open || app.go_to.submitted != update.query { return }
	if update.err != '' {
		app.go_to.note = update.err
		return
	}
	if update.jump_results.total == 1 && update.jump_results.matches.len == 1 {
		before := app.navigation_point()
		app.jump_to_location(update.jump_results.matches[0])
		app.history.record(before, app.navigation_point())
		return
	}
	app.go_to.results = update.jump_results
	app.go_to.selected = 0
	app.go_to.note = if update.jump_results.total > update.jump_results.matches.len {
		'Showing ${update.jump_results.matches.len} of ${update.jump_results.total} matching addresses.'
	} else {
		'Select one of ${update.jump_results.total} matching addresses.'
	}
	ui2.after(0.015, fn () { ui2.focus(go_to_input_id) })
}

fn (mut app Workbench) jump_to_location(location JumpLocation) {
	if location.function_address != '' {
		index := app.function_index(location.function_address)
		if index < 0 {
			app.go_to.note = 'The owning function is unavailable.'
			return
		}
		app.open_reference_location(index, location.address)
	} else {
		app.open_memory_at(location.address)
	}
	app.close_go_to()
}

fn (mut app Workbench) handle_go_to_event(event string) bool {
	if event == 'go-to-open' {
		app.open_go_to()
		return true
	}
	if !app.go_to.open { return false }
	match event {
		go_to_input_id { app.edit_go_to(ui2.text(go_to_input_id)) }
		'go-to-submit' { app.submit_go_to() }
		'go-to-close' { app.close_go_to() }
		else {
			if event.starts_with('go-to-match:') {
				index := event.all_after(':').int()
				if index >= 0 && index < app.go_to.results.matches.len {
					app.jump_to_location(app.go_to.results.matches[index])
				}
			}
		}
	}
	return true
}

fn (mut app Workbench) handle_go_to_key(event ui2.KeyEvent) bool {
	if event.alt || event.cmd || event.ctrl { return false }
	match event.code {
		.escape { app.close_go_to() }
		.tab { ui2.focus(go_to_input_id) }
		.up, .down {
			count := app.go_to.results.matches.len
			if count > 0 {
				delta := if event.code == .down { 1 } else { -1 }
				app.go_to.selected = (app.go_to.selected + delta + count) % count
				ui2.scroll_to_rect('go-to-results', 0, f64(app.go_to.selected) * go_to_row_height,
					1, go_to_row_height)
			}
		}
		.enter, .kp_enter { app.handle_workbench_event('go-to-submit') }
		else { return false }
	}
	return true
}
