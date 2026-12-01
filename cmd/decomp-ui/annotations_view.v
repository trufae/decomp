module main

import math
import ui2

fn (app &Workbench) annotation_panel(frame ui2.Rect) ui2.Element {
	width := frame.width - 28
	if app.selected < 0 {
		return panel(frame, [label('Select a function to edit its annotations.', 14, 12, width,
			28, 14, muted, false)])
	}
	function := app.functions[app.selected]
	mut children := [label('${function.name}  ·  ${function.address}', 14, 9, width, 28,
		16, text_fg, true)]
	state := &app.annotations
	if state.address != function.address {
		children << label('Loading function annotations…', 14, 47, width, 24, 13, muted, false)
	} else if !state.current.has_project {
		if state.error == '' {
			children << code_panel_note('annotation-project', 'Create a project to store annotations for this binary.',
				ui2.rect(14, 49, width, 52), 13)
			children << workspace_button('annotation-init', 'Create Project',
				ui2.rect(14, 107, 125, 32), true, !state.busy)
		}
	} else {
		ready := app.annotation_ready()
		can_rename := state.current.can_rename
		name_label := if can_rename {
			'Function name override'
		} else {
			'Function name (from import)'
		}
		children << label(name_label, 14, 43, width, 22, 13, text_fg, true)
		children << ui2.Element{
			...ui2.text_field_with_change(annotation_name_id, 'Use recovered name',
				if can_rename { state.name } else { function.name }, ui2.rect(14, 68, width, 32),
				ui2.BoxStyle{ bg: header_bg, radius: 5 }, ui2.TextStyle{ color: text_fg, size: 14 },
				ui2.keyboard_default)
			accessibility_label: name_label
			enabled:             ready && can_rename
			autocorrect:         false
		}
		children << label('Function comment', 14, 109, width, 22, 13, text_fg, true)
		height := math.max(40, math.min(320, frame.height - 228))
		children << ui2.Element{
			...ui2.text_area(annotation_comment_id, state.comment, ui2.rect(14, 134, width, height),
				ui2.BoxStyle{ bg: header_bg, radius: 5 }, ui2.TextStyle{ color: text_fg, size: 14 })
			accessibility_label: 'Function comment'
			enabled:             ready
			autocorrect:         false
		}
		y := 146 + height
		changed := annotation_changes(state.current, state.name, state.comment).len > 0
		children << workspace_button('annotation-save', 'Save Changes', ui2.rect(14, y, 125,
			32), true, ready && changed)
		if width >= 382 {
			children << label('Empty fields clear saved overrides.', 150, y, width - 136, 32, 12, muted, false)
		}
		message := if state.error == '' { state.note } else { state.error }
		if message != '' {
			children << code_panel_note('annotation-save-result', message, ui2.rect(14, y + 38,
				width, math.max(24, frame.height - y - 43)), 13)
		}
		return panel(frame, children)
	}
	message := if state.error == '' { state.note } else { state.error }
	if message != '' && state.address == function.address {
		children << code_panel_note('annotation-project-result', message, ui2.rect(14,
			if state.error == '' { 150 } else { 49 }, width, 68), 13)
	}
	return panel(frame, children)
}
