module main

import ui2

fn test_workbench_reports_unsupported_architecture_for_arm64() {
	mut app := Workbench{}
	app.updates <- Update{ kind: .opened, format: 'macho', architecture: 'aarch64' }
	app.collect_updates()
	assert app.format == 'macho'
	assert app.architecture == 'aarch64'
	assert app.status == 'Open an x86-64 binary to analyze functions.'
	assert app.listing_note == 'Disassembly requires an x86-64 binary.'
	assert app.code_note == 'Decompilation requires an x86-64 binary.'
	assert app.selected == -1
	assert app.requested == ''
	panel := app.function_panel(ui2.rect(0, 0, 270, 300))
	assert panel.children.any(it.text == 'Unsupported architecture')
}

fn test_supported_binary_can_have_an_empty_function_list() {
	mut app := Workbench{}
	app.updates <- Update{ kind: .opened, format: 'macho', architecture: 'x86_64' }
	app.collect_updates()
	assert app.status == 'No functions discovered for x86_64.'
	panel := app.function_panel(ui2.rect(0, 0, 270, 300))
	assert panel.children.any(it.text == 'No functions')
}
