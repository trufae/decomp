module main

fn test_symbol_browser_preserves_distinct_import_locations() {
	mut app := Workbench{
		format:    'elf'
		functions: [Function{ address: '0x401040' }]
		selected:  0
	}
	assert app.handle_symbol_event('workspace-symbols')
	mut request := ServiceRequest{}
	assert app.requests.try_pop(mut request) == .success
	assert request.op == 'symbols_page'
	app.receive_symbols_page(Update{
		symbol_results: ServiceSymbols{
			total:   2
			symbols: [
				WorkbenchSymbol{
					name:        'fixture_import'
					kind:        'import'
					slot:        '0x403000'
					slot_mapped: true
					stub:        '0x401040'
					stub_mapped: true
					library:     'fixture.so'
				},
				WorkbenchSymbol{ name: 'remote', kind: 'export', forwarder: 'other.remote' },
			]
		}
	})
	assert app.handle_symbol_event('symbols-open')
	assert app.page == .code && app.listing_site == '0x401040'
	assert app.handle_symbol_event('symbols-slot')
	assert app.page == .memory && app.memory.wanted? == 0x403000
	assert app.requests.try_pop(mut request) == .success && request.op == 'memory_map'
	assert app.handle_symbol_event('symbols-references')
	assert app.page == .references
	assert app.requests.try_pop(mut request) == .success
	assert request.op == 'references' && request.address == '0x403000'

	assert app.handle_symbol_event('workspace-symbols')
	assert app.handle_symbol_event('symbol-row:1')
	assert app.handle_symbol_event('symbols-open')
	assert app.page == .symbols
	assert app.requests.try_pop(mut request) != .success
	row := app.selected_symbol() or { panic('expected a selected forwarder') }
	assert row.detail_text().contains('Forwarded to other.remote')
}
