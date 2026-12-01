module pipeline

import image

fn test_memory_refresh_compares_clipped_regex_matches_past_the_preview() {
	old := []u8{len: 66000, init: `a`}
	mut fresh := old.clone()
	fresh[65999] = `b`
	before := image.Image{ data: old }
	after := image.Image{ data: fresh }
	value := refresh_memory_match(&before, &after, &MemoryRefreshMatch{
		address:  'file:0x0'
		length:   66000
		encoding: 'regex'
	}) or { panic(err) }
	assert value.hex.len == 512 && value.hex == value.previous_hex
	assert value.value.ends_with('…') && value.changed && value.comparison > 0
}

fn test_memory_refresh_compares_numeric_values_with_original_format() {
	before := image.Image{ data: [u8(1), 0, 0, 0, 0, 0, 0, 0] }
	after := image.Image{ data: [u8(0), 0xff, 0, 0, 0, 0, 0, 0x80] }
	query := MemoryRefreshMatch{ address: 'file:0x0', length: 2, encoding: 'decimal', width: 16 }
	signed := refresh_memory_match(&before, &after, &query) or { panic(err) }
	assert signed.hex == '00ff' && signed.value == '-256' && signed.comparison < 0 && signed.changed
	unsigned := refresh_memory_match(&before, &after, &MemoryRefreshMatch{ ...query, unsigned: true }) or { panic(err) }
	assert unsigned.value == '65280' && unsigned.comparison > 0
	big := refresh_memory_match(&before, &after, &MemoryRefreshMatch{ ...query, byte_order: 'big' }) or { panic(err) }
	assert big.value == '255' && big.comparison < 0
	zero := refresh_memory_match(&before, &after, &MemoryRefreshMatch{
		address:  'file:0x4'
		length:   4
		encoding: 'float'
	}) or { panic(err) }
	assert zero.comparison == 0 && zero.changed && zero.value == '-0.0'
}
