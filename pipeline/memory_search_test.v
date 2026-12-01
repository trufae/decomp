module pipeline

import image

fn test_memory_search_preserves_overlapping_hits_across_pages() {
	s := Session{
		img: image.Image{
			data:     [u8(0xba), 0xba, 0xba, 0xba, 0xf5, 0x61]
			mappings: [
				image.Mapping{ va: 0x1000, size: 5, file_size: 5 },
				image.Mapping{ va: 0x1005, size: 1, file_size: 1, file_offset: 5 },
			]
		}
	}
	first := s.search_memory(&MemorySearch{ pattern: 'b? ?a', limit: 2 }) or { panic(err) }
	assert first.matches.map(it.address) == ['0x1000', '0x1001']
	assert first.next == '0x1002'
	second := s.search_memory(&MemorySearch{ pattern: 'b? ?a', limit: 2, resume: first.next }) or {
		panic(err)
	}
	assert second.matches.map(it.address) == ['0x1002']
	assert second.matches[0].hex == 'baba'
	assert second.next == ''
	crossing := s.search_memory(&MemorySearch{ pattern: 'f5 61', limit: 2 }) or { panic(err) }
	assert crossing.matches.len == 0
}

fn test_memory_search_zero_fill_and_utf16le() {
	s := Session{
		img: image.Image{
			data:     [u8(0x3e), 0xd8, 0xea, 0xdd, 0xf5]
			mappings: [image.Mapping{ va: 0x1000, size: 0x200000000, file_size: 5 }]
		}
	}
	text := s.search_memory(&MemorySearch{ pattern: '🧪', encoding: 'utf16le', limit: 2 }) or { panic(err) }
	assert text.matches.map(it.address) == ['0x1000']
	assert text.matches[0].hex == '3ed8eadd'
	boundary := s.search_memory(&MemorySearch{ pattern: 'f5 00 00', limit: 2 }) or { panic(err) }
	assert boundary.matches.map(it.address) == ['0x1004']
	assert boundary.matches[0].hex == 'f50000'
	tail := s.search_memory(&MemorySearch{ pattern: '00 00', start: '0x200000ffc', limit: 2 }) or { panic(err) }
	assert tail.matches.map(it.address) == ['0x200000ffc', '0x200000ffd']
	assert tail.next == '0x200000ffe'
}

fn test_binary_search_aligns_by_virtual_address_and_resumes_at_the_next_hit() {
	s := Session{
		img: image.Image{
			data:     [u8(0x83), 0x03, 0x83, 0x03, 0x87, 0x03, 0x8b, 0x03, 0x83, 0x03, 0x81, 0x03]
			mappings: [image.Mapping{ va: 0x1001, size: 12, file_size: 12 }]
		}
	}
	query := MemorySearch{ pattern: '1000??.1 11', encoding: 'binary', limit: 1, alignment: 3 }
	first := s.search_memory(&query) or { panic(err) }
	assert first.matches.map(it.address) == ['0x1005']
	assert first.matches[0].hex == '8703'
	assert first.next == '0x100b'
	next := s.search_memory(&MemorySearch{ ...query, resume: first.next }) or { panic(err) }
	assert next.matches.map(it.address) == ['0x100b']
	assert next.matches[0].hex == '8103'
	assert next.next == ''
}
