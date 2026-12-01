module main

import math
import ui2

fn (mut app Workbench) annotation_panel(frame ui2.Rect) ui2.Element {
	min_height := if frame.width < 222 {
		515.0
	} else if frame.width < 410 {
		470.0
	} else if app.annotation_target().instruction {
		320.0
	} else {
		435.0
	}
	if app.selected >= 0 && frame.height < min_height {
		content := app.annotation_contents(ui2.rect(0, 0, frame.width, min_height))
		return ui2.scroll('annotation-controls-scroll', frame, panel_bg, [content])
	}
	return app.annotation_contents(frame)
}

struct AnnotationButton {
	id     string
	title  string
	width  f64
	active bool
}

fn (mut app Workbench) annotation_contents(frame ui2.Rect) ui2.Element {
	width := frame.width - 28
	if app.selected < 0 {
		return panel(frame, [label('Select a function to edit its annotations.', 14, 12, width,
			28, 14, muted, false)])
	}
	function := app.functions[app.selected]
	target := app.annotation_target()
	state := &app.annotations
	mut children := [label('${function.name}  ·  ${function.address}', 14, 9, width, 28, 16, text_fg, true)]
	mut x := 14.0
	mut y := 43.0
	for button in [
		AnnotationButton{ id: 'annotation-function', title: 'Function', width: 76, active: !target.instruction && !state.parameter_mode && !state.frame_mode },
		AnnotationButton{ id: 'annotation-instruction', title: 'Instruction', width: 87, active: target.instruction },
		AnnotationButton{ id: 'annotation-parameters', title: 'Parameters', width: 96, active: state.parameter_mode },
		AnnotationButton{ id: 'annotation-frame', title: 'Stack Frame', width: 99, active: state.frame_mode },
	] {
		if x > 14 && x + button.width + 14 > frame.width {
			x = 14
			y += 35
		}
		children << workspace_button(button.id, button.title, ui2.rect(x, y, button.width, 30),
			button.active, !state.busy)
		x += button.width + 6
	}
	y += 41
	if target.instruction {
		children << label('Instruction at ${target.address}', 14, y, width, 24, 13, text_fg, true)
		y += 27
	}
	if state.target != target {
		children << label('Loading annotations…', 14, y, width, 24, 13, muted, false)
		return panel(frame, children)
	}
	message := if state.error == '' { state.note } else { state.error }
	if !state.loaded || !state.current.has_project {
		if state.loaded {
			children << code_panel_note('annotation-project', 'Create a project to store annotations for this binary.',
				ui2.rect(14, y, width, 46), 13)
			y += 50
			children << workspace_button('annotation-init', 'Create Project',
				ui2.rect(14, y, 125, 32), true, !state.busy && !app.project_types.refreshing_project())
			y += 39
		}
		if message != '' {
			children << code_panel_note('annotation-project-result', message, ui2.rect(14,
				y, width, 68), 13)
		}
		return panel(frame, children)
	}
	if state.parameter_mode {
		children << app.parameter_controls(frame, y)
		return panel(frame, children)
	}
	if state.frame_mode {
		children << app.frame_controls(frame, y)
		return panel(frame, children)
	}
	ready := app.annotation_ready()
	if !target.instruction {
		can_rename := state.current.can_rename
		name_label := if can_rename {
			'Function name override'
		} else {
			'Function name (from import)'
		}
		children << label(name_label, 14, y, width, 22, 13, text_fg, true)
		children << ui2.Element{
			...ui2.text_field_with_change(annotation_name_id, 'Use recovered name',
				if can_rename { state.name } else { function.name }, ui2.rect(14, y + 25, width, 32),
				ui2.BoxStyle{ bg: header_bg, radius: 5 }, ui2.TextStyle{ color: text_fg, size: 14 },
				ui2.keyboard_default)
			accessibility_label: name_label
			enabled:             ready && can_rename
			autocorrect:         false
		}
		y += 66
		wide := width >= 255
		children << label('C signature override', 14, y, if wide { width - 122 } else { width },
			26, 13, text_fg, true)
		if !wide {
			y += 28
		}
		children << workspace_button('annotation-use-displayed-signature', 'Copy from Code',
			ui2.rect(if wide { width - 98 } else { 14 }, y, 112, 26), false,
			ready && app.displayed_signature != '' && app.displayed_signature != state.sig)
		y += 31
		children << ui2.Element{
			...ui2.text_area(annotation_signature_id, state.sig, ui2.rect(14, y, width, 60),
				ui2.BoxStyle{ bg: header_bg, radius: 5 }, ui2.TextStyle{
					color:       text_fg
					size:        13
					font_family: ui2.code_editor_font_family()
				})
			accessibility_label: 'C signature override'
			enabled:             ready
			autocorrect:         false
		}
		y += 71
	}
	comment_label := if target.instruction { 'Instruction comment' } else { 'Function comment' }
	children << label(comment_label, 14, y, width, 22, 13, text_fg, true)
	y += 25
	stack_actions := target.instruction && width < 238
	action_height := if stack_actions { 132.0 } else { 94.0 }
	height := math.max(40, math.min(320, frame.height - y - action_height))
	children << ui2.Element{
		...ui2.text_area(annotation_comment_id, state.comment, ui2.rect(14, y, width, height),
			ui2.BoxStyle{ bg: header_bg, radius: 5 }, ui2.TextStyle{ color: text_fg, size: 14 })
		accessibility_label: comment_label
		enabled:             ready
		autocorrect:         false
	}
	y += height + 12
	changed := annotation_changes(state.current, state.name, state.sig, state.comment).len > 0
	children << workspace_button('annotation-save', 'Save Changes', ui2.rect(14, y, 125,
		32), true, ready && changed)
	if target.instruction {
		code_x := if stack_actions { 14.0 } else { 147.0 }
		if stack_actions {
			y += 38
		}
		children << workspace_button('annotation-open-code', 'Show in Code', ui2.rect(code_x, y, 100,
			32), false, !state.busy)
		if width >= 441 {
			children << label('An empty comment clears it.', 258, y, width - 244, 32, 12, muted, false)
		}
	} else if width >= 382 {
		children << label('Empty fields clear saved overrides.', 150, y, width - 136, 32, 12, muted, false)
	}
	if message != '' {
		children << code_panel_note('annotation-save-result', message, ui2.rect(14, y + 38,
			width, math.max(24, frame.height - y - 43)), 13)
	}
	return panel(frame, children)
}
