module main

import math
import ui2

const go_to_row_height = 43.0

fn (app &Workbench) go_to_dialog(frame ui2.Rect) ui2.Element {
	view := &app.go_to
	width := math.max(270, math.min(560, frame.width - 28))
	list_height := math.min(math.max(0, frame.height - 174),
		math.min(258, f64(view.results.matches.len) * go_to_row_height))
	height := 139 + list_height
	note := if view.pending { 'Finding location…' } else { view.note }
	mut children := [
		label('Go To', 16, 9, width - 106, 29, 17, text_fg, true),
		workspace_button('go-to-close', 'Cancel', ui2.rect(width - 85, 11, 69, 27), false, true),
		ui2.Element{
			...ui2.text_field_with_change_and_submit(go_to_input_id, 'go-to-submit',
				'Hex or decimal address, or exact symbol', view.query, ui2.rect(16, 50, width - 101, 34),
				ui2.BoxStyle{ bg: header_bg, radius: 5 }, ui2.TextStyle{ color: text_fg, size: 14 }, ui2.keyboard_default)
			accessibility_label: 'Address or symbol'
			autocorrect:         false
		},
		workspace_button('go-to-submit', 'Go', ui2.rect(width - 75, 50, 59, 34), true,
			!view.pending && view.query.trim_space() != ''),
		code_panel_note('go-to-status', note, ui2.rect(16, 95, width - 32, 33), 13),
	]
	if view.results.matches.len > 0 {
		mut rows := []ui2.Element{cap: view.results.matches.len}
		for index, location in view.results.matches {
			kind := if location.function_address == '' { 'Memory' } else { 'Code' }
			caption := if location.name == '' {
				location.address
			} else {
				'${location.name}  ·  ${location.address}'
			}
			rows << ui2.Element{
				...ui2.button_view('go-to-match:${index}', ui2.rect(0, f64(index) * go_to_row_height,
					width - 32, go_to_row_height), ui2.BoxStyle{
					bg: if index == view.selected { selected_bg } else { header_bg }
				}, [
					label(caption, 9, 3, width - 54, 21, 13, text_fg, index == view.selected),
					label(kind, 9, 24, width - 54, 16, 11, muted, false),
				])
				accessibility_label: '${caption}, ${kind}'
			}
		}
		children << ui2.scroll('go-to-results', ui2.rect(16, 125, width - 32, list_height), header_bg, rows)
	}
	return ui2.modal_view(
		id:                'go-to-dialog'
		frame:             frame
		open:              true
		dismiss_action_id: 'go-to-close'
		content_width:     width
		content_height:    height
		overlay_box:       ui2.BoxStyle{ bg: 0x000000, opacity: 0.50 }
		content_box:       ui2.BoxStyle{ transparent: true }
		content:           panel(ui2.rect(0, 0, width, height), children)
	) or { panic(err) }
}
