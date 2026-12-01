module main

import os
import ui2

const annotation_name_id = 'annotation-name'
const annotation_signature_id = 'annotation-signature'
const annotation_comment_id = 'annotation-comment'

struct ServiceAnnotationFields {
	name        string
	sig         string
	comment     string
	has_project bool
	can_rename  bool
}

struct AnnotationTarget {
	address     string
	instruction bool
}

struct AnnotationView {
mut:
	instruction    string
	parameter_mode bool
	parameter      ParameterEditor
	frame_mode     bool
	frame          FrameEditor
	pending        bool
	target         AnnotationTarget
	current        ServiceAnnotationFields
	loaded         bool
	name           string
	sig            string
	comment        string
	error          string
	note           string
	busy           bool
	results        chan AnnotationWrite = chan AnnotationWrite{cap: 1}
}

struct AnnotationWrite {
	note  string
	error string
}

fn (app &Workbench) annotation_target() AnnotationTarget {
	if app.selected < 0 {
		return AnnotationTarget{}
	}
	if app.annotations.instruction != '' {
		return AnnotationTarget{ address: app.annotations.instruction, instruction: true }
	}
	return AnnotationTarget{ address: app.functions[app.selected].address }
}

fn (mut app Workbench) request_annotations() {
	if app.page != .annotations || app.selected < 0 || app.annotations.pending {
		return
	}
	target := app.annotation_target()
	if app.annotations.target != target {
		app.annotations.pending = true
		op := if target.instruction { 'line_annotations' } else { 'function_annotations' }
		app.requests <- ServiceRequest{ op: op, address: target.address }
	}
}

fn (mut app Workbench) receive_annotations(update Update) {
	app.annotations.pending = false
	if app.annotation_target() != update.annotation_target {
		app.request_annotations()
		return
	}
	app.annotations.target = update.annotation_target
	app.annotations.loaded = update.err == ''
	app.annotations.current = update.annotations
	app.annotations.name = update.annotations.name
	app.annotations.sig = update.annotations.sig
	app.annotations.comment = update.annotations.comment
	app.annotations.error = update.err
}

fn (app &Workbench) annotation_ready() bool {
	return app.selected >= 0 && app.annotations.target == app.annotation_target()
		&& app.annotations.current.has_project && !app.annotations.busy && !app.project_types.refreshing_project()
}

fn annotation_field_args(key string, saved string, value string) []string {
	if value == saved {
		return []
	}
	return if value == '' { ['--clear-${key}'] } else { ['--${key}', value] }
}

fn annotation_changes(current ServiceAnnotationFields, draft_name string, draft_sig string, comment string) []string {
	mut args := []string{}
	if current.can_rename {
		args << annotation_field_args('name', current.name, draft_name.trim_space())
	}
	args << annotation_field_args('sig', current.sig.trim_space(), draft_sig.trim_space())
	args << annotation_field_args('comment', current.comment, comment)
	return args
}

// AppKit reports UTF-16 positions. The comment, block, and edge rows do not
// start with the instruction address column and cannot acquire a line comment.
fn listing_instruction_at(text string, location int) ?string {
	caret := ui2.code_editor_selection_from_native(text, location, 0).caret
	mut offset := 0
	for line in text.split('\n') {
		offset += line.runes().len + 1
		if caret >= offset {
			continue
		}
		if !line.starts_with('  0x') {
			return none
		}
		address := line[2..].all_before('  ')
		if address.len == 2 {
			return none
		}
		for byte in address[2..] {
			if byte !in `0` .. `9` + 1 && byte !in `a` .. `f` + 1 {
				return none
			}
		}
		return address
	}
	return none
}

fn (mut app Workbench) show_annotations(instruction string) {
	app.page = .annotations
	app.annotations.instruction = instruction
	app.annotations.parameter_mode = false
	app.annotations.frame_mode = false
	if instruction != '' {
		app.listing_site = instruction
	}
	if !app.annotations.loaded {
		app.annotations.target = AnnotationTarget{}
	}
	app.request_annotations()
}

fn (mut app Workbench) handle_annotation_event(event string) bool {
	if event == 'annotate-selection' || (event == 'workspace-annotations' && app.page != .annotations) {
		mut instruction := ''
		if app.page == .code && app.listing.text != '' {
			id := ui2.code_editor_text_id('listing-${app.generation}-${app.selected}')
			instruction = listing_instruction_at(app.listing.text, ui2.text_area_caret(id)) or { '' }
		}
		app.show_annotations(instruction)
		return true
	}
	if app.page != .annotations {
		return false
	}
	if app.annotations.parameter_mode && app.handle_parameter_event(event) {
		return true
	}
	if app.annotations.frame_mode && app.handle_frame_event(event) {
		return true
	}
	match event {
		'workspace-annotations' { app.request_annotations() }
		'annotation-function' { app.show_annotations('') }
		'annotation-parameters' {
			app.show_annotations('')
			app.annotations.parameter_mode = true
		}
		'annotation-frame' {
			app.show_annotations('')
			app.annotations.frame_mode = true
		}
		'annotation-instruction' {
			if app.selected >= 0 {
				address := if app.listing_site == '' {
					app.functions[app.selected].address
				} else {
					app.listing_site
				}
				app.show_annotations(address)
			}
		}
		'annotation-open-code' {
			app.open_reference_location(app.selected, app.annotations.instruction)
		}
		'annotation-use-displayed-signature' {
			if app.annotation_ready() && !app.annotations.target.instruction && app.displayed_signature != '' {
				app.annotations.sig = app.displayed_signature
				app.annotations.note = ''
				app.annotations.error = ''
			}
		}
		annotation_name_id, annotation_signature_id, annotation_comment_id {
			if app.annotation_ready() {
				if app.annotations.current.can_rename {
					app.annotations.name = ui2.text(annotation_name_id)
				}
				if !app.annotations.target.instruction {
					app.annotations.sig = ui2.text(annotation_signature_id)
				}
				app.annotations.comment = ui2.text(annotation_comment_id)
				app.annotations.note = ''
				app.annotations.error = ''
			}
		}
		'annotation-init' {
			if app.selected >= 0 && app.annotations.target == app.annotation_target()
				&& app.annotations.loaded && !app.annotations.current.has_project && !app.annotations.busy && !app.project_types.refreshing_project() {
				app.write_annotations(['project', 'init', app.path], 'Project created.')
			}
		}
		'annotation-save' {
			if app.annotation_ready() {
				current := app.annotations.current
				target := app.annotations.target
				sig := if target.instruction { '' } else { ui2.text(annotation_signature_id) }
				changes := annotation_changes(current, ui2.text(annotation_name_id), sig, ui2.text(annotation_comment_id))
				if changes.len > 0 {
					kind := if target.instruction { 'line' } else { 'func' }
					mut args := ['annotate', app.path, kind, target.address]
					args << changes
					app.write_annotations(args, if target.instruction {
						'Instruction comment saved.'
					} else {
						'Function annotations saved.'
					})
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
	if result.error != '' {
		return
	}
	app.reload_project()
	app.annotations.note = result.note
}

fn (mut app Workbench) reload_project() {
	if !os.is_file(app.path) {
		return
	}
	address := if app.selected >= 0 { app.functions[app.selected].address } else { '' }
	instruction := app.annotations.instruction
	parameter_mode := app.annotations.parameter_mode
	parameter_index := app.annotations.parameter.index
	frame_mode := app.annotations.frame_mode
	frame_key := app.annotations.frame.key
	frame_scroll := app.annotations.frame.scroll
	listing_site := app.listing_site
	filter := app.filter
	types := app.project_types
	app.open(app.path)
	app.restore_function = address
	app.filter = filter
	app.annotations.instruction = instruction
	app.annotations.parameter_mode = parameter_mode
	app.annotations.parameter.index = parameter_index
	app.annotations.frame_mode = frame_mode
	app.annotations.frame.key = frame_key
	app.annotations.frame.scroll = frame_scroll
	app.listing_site = listing_site
	app.project_types = types
}
