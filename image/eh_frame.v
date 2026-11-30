// Checked CIE/FDE range extraction. Call-frame instructions are not executed.
module image

struct Cie {
	encoding      u8
	lsda_encoding u8 = 0xff
	sized         bool
}

fn eh_frame_start(img &Image, va u64) ?u64 {
	span := img.file_span(va)?
	if span.size < 4 || img.data[span.offset] != 1 { return none }
	encoding := img.data[span.offset + 1]
	mut cursor := Cursor{ pos: u64(span.offset + 4) }
	return eh_encoded(img, mut cursor, u64(span.offset + span.size), encoding, va + 4, va) or { return none }
}

struct EhPointer {
	raw   u64
	value u64
}

fn eh_encoded(img &Image, mut cursor Cursor, end u64, encoding u8, field_va u64, datarel u64) !u64 {
	pointer := eh_pointer(img, mut cursor, end, encoding, field_va, datarel)!
	return pointer.value
}

fn eh_pointer(img &Image, mut cursor Cursor, end u64, encoding u8, field_va u64, datarel u64) !EhPointer {
	if encoding == 0xff { return error('omitted EH pointer') }
	mut base := u64(0)
	match encoding & 0x70 {
		0 {}
		0x10 { base = field_va }
		0x30 { base = datarel }
		0x50 {
			padding := (u64(0) - field_va) & 7
			cursor.pos = checked_add(cursor.pos, padding)!
		}
		else { return error('unsupported EH pointer base') }
	}
	mut raw := u64(0)
	width := match encoding & 15 {
		0, 4, 12 { 8 }
		2, 10 { 2 }
		3, 11 { 4 }
		1, 9 { 0 }
		else { return error('unsupported EH pointer encoding') }
	}
	if cursor.pos > end || u64(width) > end - cursor.pos { return error('truncated EH pointer') }
	match encoding & 15 {
		0, 4, 12 { raw = read64(&img.data, cursor.pos)! }
		1 { raw = uleb(&img.data, mut cursor, end)! }
		2 { raw = u64(read16(&img.data, cursor.pos)!) }
		3 { raw = u64(read32(&img.data, cursor.pos)!) }
		9 { raw = u64(sleb(&img.data, mut cursor, end)!) }
		10 { raw = u64(i64(i16(read16(&img.data, cursor.pos)!))) }
		11 { raw = u64(i64(i32(read32(&img.data, cursor.pos)!))) }
		else {}
	}
	cursor.pos += u64(width)
	value := base + raw
	if encoding & 0x80 != 0 && raw != 0 {
		resolved := img.read_pointer(value) or { return error('unmapped indirect EH pointer') }
		return EhPointer{ raw: raw, value: resolved }
	}
	return EhPointer{ raw: raw, value: value }
}

fn eh_cie(img &Image, start u64, body u64, end u64, table_start u64, table_va u64) !Cie {
	mut cursor := Cursor{ pos: body + 4 }
	if cursor.pos >= end { return error('truncated CIE') }
	version := img.data[int(cursor.pos)]
	cursor.pos++
	if version !in [u8(1), 3, 4] { return error('unsupported CIE version') }
	augmentation := cstring(&img.data, cursor.pos, end - cursor.pos)!
	cursor.pos += u64(augmentation.len) + 1
	if version == 4 {
		if end - cursor.pos < 2 || img.data[int(cursor.pos)] != 8 || img.data[int(cursor.pos + 1)] != 0 {
			return error('unsupported CIE address size')
		}
		cursor.pos += 2
	}
	mut aug_start := 0
	if augmentation.starts_with('eh') {
		cursor.pos += 8
		aug_start = 2
	}
	_ = uleb(&img.data, mut cursor, end)!
	_ = sleb(&img.data, mut cursor, end)!
	if version == 1 { cursor.pos++ } else { _ = uleb(&img.data, mut cursor, end)! }
	if cursor.pos > end { return error('truncated CIE fields') }
	if augmentation.len <= aug_start || augmentation[aug_start] != `z` { return Cie{} }
	aug_size := uleb(&img.data, mut cursor, end)!
	if aug_size > end - cursor.pos { return error('truncated CIE augmentation') }
	aug_end := cursor.pos + aug_size
	mut encoding := u8(0)
	mut lsda := u8(0xff)
	for i in aug_start + 1 .. augmentation.len {
		letter := augmentation[i]
		if letter in [`R`, `L`, `P`] && cursor.pos >= aug_end {
			return error('truncated CIE augmentation field')
		}
		match letter {
			`R` {
				encoding = img.data[int(cursor.pos)]
				cursor.pos++
			}
			`L` {
				lsda = img.data[int(cursor.pos)]
				cursor.pos++
			}
			`P` {
				pe := img.data[int(cursor.pos)]
				cursor.pos++
				_ = eh_encoded(img, mut cursor, aug_end, pe & 0x7f, table_va + cursor.pos - table_start, img.image_base)!
			}
			`S`, `B`, `G` {}
			else { break }
		}
	}
	_ = start
	return Cie{ encoding: encoding, lsda_encoding: lsda, sized: true }
}

fn load_eh_frame(mut img Image, va u64, size u64) ! {
	span := img.file_span(va) or { return error('unmapped EH frame table') }
	start := u64(span.offset)
	end := start + min_u64(size, u64(span.size))
	mut pos := start
	mut cies := map[u64]Cie{}
	mut malformed := 0
	for pos <= end && end - pos >= 4 {
		record := pos
		length32 := read32(&img.data, pos)!
		pos += 4
		if length32 == 0 { continue }
		mut length := u64(length32)
		if length32 == 0xffffffff {
			if end - pos < 8 { return error('truncated extended EH record length') }
			length = read64(&img.data, pos)!
			pos += 8
		}
		if length < 4 || length > end - pos { return error('invalid EH record length') }
		body := pos
		record_end := pos + length
		id := u64(read32(&img.data, body)!)
		if id == 0 {
			if cie := eh_cie(&img, record, body, record_end, start, va) {
				cies[record] = cie
			} else {
				malformed++
			}
		} else if id <= body - start {
			cie_address := body - id
			if cie_address in cies {
				cie := cies[cie_address]
				mut cursor := Cursor{ pos: body + 4 }
				function := eh_encoded(&img, mut cursor, record_end, cie.encoding, va + cursor.pos - start, img.image_base) or {
					malformed++
					pos = record_end
					continue
				}
				range := eh_encoded(&img, mut cursor, record_end, cie.encoding & 15, va + cursor.pos - start, 0) or {
					malformed++
					pos = record_end
					continue
				}
				if function != 0 && range > 0 && range <= ~u64(0) - function {
					// The FDE augmentation ends before its call-frame instructions.
					// A zero raw relative LSDA pointer is null, despite its nonzero base.
					mut has_lsda := false
					mut instructions := cursor.pos
					if cie.sized {
						augmentation := uleb(&img.data, mut cursor, record_end) or {
							malformed++
							pos = record_end
							continue
						}
						if augmentation > record_end - cursor.pos {
							malformed++
							pos = record_end
							continue
						}
						instructions = cursor.pos + augmentation
						if cie.lsda_encoding != 0xff {
							if pointer := eh_pointer(&img, mut cursor, instructions, cie.lsda_encoding, va + cursor.pos - start, img.image_base) {
								has_lsda = pointer.raw != 0 && pointer.value != 0
							} else {
								malformed++
							}
						}
					}
					img.add_function(function, range, '', 'eh_frame')
					frame_at_start := instructions < record_end && img.data[int(instructions)] in [
						u8(0x0c),
						0x0d,
						0x0e,
						0x0f,
						0x12,
						0x13,
					]
					for i in 0 .. img.functions.len {
						if img.functions[i].address == function && img.functions[i].source == 'eh_frame' {
							img.functions[i].unwind_record = va + record - start
							img.functions[i].lsda = has_lsda
							img.functions[i].frame_at_start = frame_at_start
						}
					}
				}
			} else {
				malformed++
			}
		} else {
			malformed++
		}
		pos = record_end
	}
	if malformed > 0 {
		img.warnings << '${malformed} unsupported or malformed EH frame records were skipped'
	}
}
