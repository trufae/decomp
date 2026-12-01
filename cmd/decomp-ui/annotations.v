module main

import os
import ui2

const annotation_name_id = 'annotation-name'
const annotation_comment_id = 'annotation-comment'

struct ServiceFunctionAnnotations {
	name        string
	comment     string
	has_project bool
	can_rename  bool
}

struct AnnotationView {
mut:
	pending string
	address string
	current ServiceFunctionAnnotations
	name    string
	comment string
	error   string
	note    string
	busy    bool
	results chan AnnotationWrite = chan AnnotationWrite{cap: 1}
}

struct AnnotationWrite {
	note  string
	error string
}

fn (mut app Workbench) request_function_annotations() {
	if app.page != .annotations || app.selected < 0 || app.annotations.pending != '' {
		return
	}
	address := app.functions[app.selected].address
	if app.annotations.address != address {
		app.annotations.pending = address
		app.requests <- ServiceRequest{ op: 'function_annotations', address: address }
	}
}

fn (mut app Workbench) receive_function_annotations(update Update) {
	app.annotations.pending = ''
	if app.selected < 0 || app.functions[app.selected].address != update.address {
		app.request_function_annotations()
		return
	}
	app.annotations.address = update.address
	app.annotations.current = update.annotations
	app.annotations.name = update.annotations.name
	app.annotations.comment = update.annotations.comment
	app.annotations.error = update.err
}

fn (app &Workbench) annotation_ready() bool {
	return app.selected >= 0 && app.annotations.address == app.functions[app.selected].address
		&& app.annotations.current.has_project && !app.annotations.busy
}

fn annotation_changes(current ServiceFunctionAnnotations, draft_name string, comment string) []string {
	mut args := []string{}
	name := draft_name.trim_space()
	if current.can_rename && name != current.name {
		if name == '' {
			args << '--clear-name'
		} else {
			args << ['--name', name]
		}
	}
	if comment != current.comment {
		if comment == '' {
			args << '--clear-comment'
		} else {
			args << ['--comment', comment]
		}
	}
	return args
}

fn (mut app Workbench) handle_annotation_event(event string) bool {
	if event in ['workspace-annotations', 'annotate-selection'] {
		app.page = .annotations
		if app.annotations.error != '' && !app.annotations.current.has_project {
			app.annotations.address = ''
		}
		app.request_function_annotations()
		return true
	}
	if app.page != .annotations {
		return false
	}
	match event {
		annotation_name_id, annotation_comment_id {
			if app.annotation_ready() {
				app.annotations.name = ui2.text(annotation_name_id)
				app.annotations.comment = ui2.text(annotation_comment_id)
				app.annotations.note = ''
				app.annotations.error = ''
			}
		}
		'annotation-init' {
			if app.selected >= 0 && app.annotations.address == app.functions[app.selected].address
				&& !app.annotations.current.has_project && !app.annotations.busy
				&& app.annotations.error == '' {
				app.write_annotations(['project', 'init', app.path], 'Project created.')
			}
		}
		'annotation-save' {
			if app.annotation_ready() {
				current := app.annotations.current
				changes := annotation_changes(current, ui2.text(annotation_name_id), ui2.text(annotation_comment_id))
				if changes.len > 0 {
					mut args := ['annotate', app.path, 'func', app.annotations.address]
					args << changes
					app.write_annotations(args, 'Function annotations saved.')
				}
			}
		}
		else { return false }
	}
	return true
}

fn (mut app Workbench) write_annotations(args []string, note string) {
	app.annotations.busy = true
	app.annotations.error = ''
	app.annotations.note = 'Saving project…'
	spawn save_function_annotations(app.cli, args, note, app.annotations.results)
}

fn save_function_annotations(cli string, args []string, note string, results chan AnnotationWrite) {
	run_parity_command(cli, args) or {
		results <- AnnotationWrite{ error: err.msg() }
		ui2.request_refresh()
		return
	}
	results <- AnnotationWrite{ note: note }
	ui2.request_refresh()
}

fn (mut app Workbench) collect_annotation_write() {
	mut result := AnnotationWrite{}
	if app.annotations.results.try_pop(mut result) != .success {
		return
	}
	app.annotations.busy = false
	app.annotations.error = result.error
	app.annotations.note = result.note
	if result.error != '' || !os.is_file(app.path) {
		return
	}
	address := app.functions[app.selected].address
	filter := app.filter
	app.open(app.path)
	app.restore_function = address
	app.filter = filter
	app.annotations.note = result.note
}
