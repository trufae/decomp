module main

import encoding.hex

fn memory_test_ranges() []ServiceMemoryMapping {
	return [
		ServiceMemoryMapping{
			start:       '0x401000'
			end:         '0x401005'
			permissions: 'r-x'
			file_offset: 0x1000
			file_size:   5
		},
		ServiceMemoryMapping{
			start:       '0x402000'
			end:         '0x402130'
			permissions: 'rw-'
			file_offset: 0x2000
			file_size:   8
			zero_fill:   0x128
		},
	]
}

fn test_memory_pages_preserve_an_exact_address_across_async_reads() {
	mut app := Workbench{ format: 'elf' }
	app.open_memory_at('0x40200a')
	assert app.page == .memory
	mut request := ServiceRequest{}
	assert app.requests.try_pop(mut request) == .success
	assert request.op == 'memory_map'
	app.receive_memory_map(Update{
		memory_map: ServiceMemoryMap{ mappings: memory_test_ranges() }
	})
	assert app.requests.try_pop(mut request) == .success
	assert request.op == 'bytes' && request.address == '0x402000' && request.length == 256
	assert app.memory.selection == 0x40200a

	app.open_memory_at('0x402120')
	assert app.requests.try_pop(mut request) != .success
	app.receive_memory_bytes(Update{
		memory_bytes: ServiceMemoryBytes{ address: '0x402000', length: 256, hex: '00'.repeat(256) }
	})
	assert app.requests.try_pop(mut request) == .success
	assert request.address == '0x402100' && request.length == 48
	assert app.memory.selection == 0x402120
	app.receive_memory_bytes(Update{
		memory_bytes: ServiceMemoryBytes{ address: '0x402100', length: 48, hex: '00'.repeat(48) }
	})
	assert memory_selection_status(&app.memory) == '0x402120  ·  00  ·  Zero-fill'
	assert app.memory.page_neighbor(true) == none
	assert app.memory.page_neighbor(false)? == 0x402000
}

fn test_memory_page_navigation_skips_unmapped_gaps() {
	mut app := Workbench{ format: 'elf' }
	app.receive_memory_map(Update{
		memory_map: ServiceMemoryMap{ mappings: memory_test_ranges() }
	})
	mut request := ServiceRequest{}
	assert app.requests.try_pop(mut request) == .success
	assert request.address == '0x401000' && request.length == 5
	app.receive_memory_bytes(Update{
		memory_bytes: ServiceMemoryBytes{ address: '0x401000', length: 5, hex: 'b801000000' }
	})
	assert app.memory.page_neighbor(true)? == 0x402000
	app.inspect_memory(0x40100a)
	assert app.memory.note == 'Address 0x40100a is unmapped.'
	assert app.memory.bytes.len == 5
	assert app.requests.try_pop(mut request) != .success
}

fn test_memory_and_reference_navigation_share_the_selected_byte_address() {
	mut app := Workbench{ format: 'elf' }
	app.open_memory_at('0x402003')
	mut request := ServiceRequest{}
	assert app.requests.try_pop(mut request) == .success
	app.receive_memory_map(Update{
		memory_map: ServiceMemoryMap{ mappings: memory_test_ranges() }
	})
	assert app.requests.try_pop(mut request) == .success
	app.receive_memory_bytes(Update{
		memory_bytes: ServiceMemoryBytes{
			address: '0x402000'
			length:  256
			hex:     hex.encode('DECOMP!'.bytes()) + '00'.repeat(249)
		}
	})
	assert memory_selection_status(&app.memory) == '0x402003  ·  4f  ·  File offset 0x2003'
	assert app.handle_memory_event('memory-byte:0')
	assert app.handle_memory_event('memory-references')
	assert app.page == .references
	assert app.requests.try_pop(mut request) == .success
	assert request.op == 'references' && request.address == '0x402000' && request.scope == 'to'
	app.receive_reference_sites(Update{
		references: ServiceReferences{
			total:      1
			references: [ReferenceSite{ address: '0x401000', target_address: '0x402000', kind: 'read' }]
		}
	})
	assert app.handle_reference_event('reference-row:0')
	assert app.handle_reference_event('reference-open-target')
	assert app.page == .memory
	assert app.memory.selection == 0x402000 && app.memory.bytes.len == 256
	assert app.requests.try_pop(mut request) != .success
}
