module main

import math
import os
import ui2

const translation_account_id = 'translation-account'
const compact_toolbar_width = 595.0

fn translation_preference_path() string {
	return os.join_path(os.home_dir(), '.decomp', 'translation-account')
}

fn (app &Workbench) selected_account() ?TranslationAccount {
	for account in app.accounts {
		if account.id() == app.account_id {
			return account
		}
	}
	return none
}

fn (mut app Workbench) refresh_accounts() {
	app.accounts = discover_translation_accounts(os.home_dir())
	if app.selected_account() == none {
		app.clear_translation()
	}
}

fn (app &Workbench) translation_account_picker() ui2.SelectConfig {
	bounds := ui2.bounds()
	width := math.max(bounds.width, 310)
	frame := if width < compact_toolbar_width {
		ui2.rect(14, 62, 182, 33)
	} else {
		ui2.rect(width - 196, 17, 182, 33)
	}
	return ui2.SelectConfig{
		id:                  translation_account_id
		frame:               frame
		window:              bounds
		options:             app.accounts.map(ui2.picker_option(it.id(), it.label()))
		selected:            if app.selected_account() == none {
			[]string{}
		} else {
			[app.account_id]
		}
		state:               app.account_picker
		placeholder:         'Translation account…'
		menu_width:          236
		accessibility_label: 'Translation account'
		theme:               ui2.ComponentTheme{
			background:       panel_bg
			foreground:       text_fg
			muted:            header_bg
			muted_foreground: muted
			border:           border
			primary:          selected_bg
		}
	}
}

fn (mut app Workbench) apply_account_step(step ui2.SelectStep) {
	app.account_picker = step.state
	if step.changed && step.selected.len > 0 {
		app.clear_translation()
		app.account_id = step.selected[0]
		path := translation_preference_path()
		os.mkdir_all(os.dir(path), mode: 0o700) or { return }
		os.write_file(path, app.account_id) or {}
	}
}

fn (mut app Workbench) clear_translation() {
	if app.translation.running {
		app.translation.cancel.close()
		app.translation.worker.wait()
	}
	app.translation = TranslationView{}
}

fn (mut app Workbench) translation_action() {
	if app.translation.running {
		app.clear_translation()
		return
	}
	if app.translation.showing || app.translation.document.text != '' {
		app.translation.showing = !app.translation.showing
		return
	}
	if app.pseudocode.text == '' {
		return
	}
	account := app.selected_account() or {
		app.refresh_accounts()
		if step := ui2.select_update(app.translation_account_picker(),
			ui2.select_toggle_action(translation_account_id)) {
			app.apply_account_step(step)
		}
		return
	}
	cancel := chan bool{}
	updates := chan TranslationResult{cap: 1}
	worker := spawn translate_function(account, app.pseudocode.text, updates, cancel)
	app.translation = TranslationView{
		showing: true
		running: true
		note:    'Translating with ${account.label()}…'
		cancel:  cancel
		updates: updates
		worker:  worker
	}
}

fn (mut app Workbench) collect_translation() {
	if !app.translation.running {
		return
	}
	mut result := TranslationResult{}
	if app.translation.updates.try_pop(mut result) == .success {
		app.translation.worker.wait()
		app.translation.running = false
		app.translation.document = result.document
		app.translation.note = if result.err == '' {
			''
		} else {
			'Translation failed.\n\n${result.err}'
		}
	}
}

fn (app &Workbench) decompiler_panel(id string, frame ui2.Rect) ui2.Element {
	caption := if app.translation.running {
		'Cancel'
	} else if app.translation.showing {
		'Original'
	} else if app.translation.document.text != '' {
		'Translation'
	} else {
		'Translate'
	}
	enabled := app.pseudocode.text != ''
	action := ui2.Element{
		...ui2.button('translate', caption, ui2.rect(frame.width - 85, 4, 78, 25), ui2.BoxStyle{
			bg:     if enabled { selected_bg } else { header_bg }
			radius: 4
		}, ui2.TextStyle{ color: if enabled { text_fg } else { muted }, size: 12, align: .center })
		enabled: enabled
	}
	if app.translation.showing {
		return code_panel('translation-${id}', 'Translation', frame, app.translation.document,
			app.translation.note, true, action)
	}
	note := if app.code_note != '' {
		app.code_note
	} else {
		'Select a function to view its pseudocode.'
	}
	return code_panel('code-${id}', 'Decompiler', frame, app.pseudocode, note, true, action)
}
