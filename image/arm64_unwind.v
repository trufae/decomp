// SPDX-License-Identifier: MIT
module image

struct Arm64FrameDepth {
	bytes    i32
	prologue u32
	fragment bool
}

// Interpret fixed SP adjustments in the body unwind sequence. Dynamic SVE and
// custom context frames leave the depth unknown.
fn arm64_unwind_depth(codes &[]u8) ?Arm64FrameDepth {
	mut bytes := u64(0)
	mut prologue := u32(0)
	mut fragment := false
	mut pair := false
	mut pos := 0
	for pos < codes.len {
		op := (*codes)[pos]
		pos++
		if op == 0xe4 {
			if bytes > 0x7fffffff || bytes & 15 != 0 { return none }
			return Arm64FrameDepth{ bytes: i32(bytes), prologue: prologue, fragment: fragment && prologue == 0 }
		}
		if op == 0xe5 {
			if fragment { return none }
			fragment = true
			pair = false
			continue
		}
		if !fragment { prologue += 4 }
		previous_pair := pair
		pair = false
		match op {
			0x00...0x1f { bytes += u64(op & 31) * 16 }
			0x20...0x3f {
				pair = true
				bytes += u64(op & 31) * 8
			}
			0x40...0x7f {}
			0x80...0xbf { bytes += u64((op & 63) + 1) * 8 }
			0xc0...0xde {
				if pos >= codes.len { return none }
				operand := (*codes)[pos]
				pos++
				match op {
					0xc0...0xc7 { bytes += ((u64(op & 7) << 8) | u64(operand)) * 16 }
					0xc8...0xcb, 0xd8...0xd9 { pair = true }
					0xcc...0xcf, 0xda...0xdb {
						pair = true
						bytes += u64((operand & 63) + 1) * 8
					}
					0xd4...0xd5, 0xde { bytes += u64((operand & 31) + 1) * 8 }
					else {}
				}
			}
			0xe0 {
				if codes.len - pos < 3 { return none }
				bytes += ((u64((*codes)[pos]) << 16) | (u64((*codes)[pos + 1]) << 8) | u64((*codes)[pos + 2])) * 16
				pos += 3
			}
			0xe1, 0xe3, 0xfc {}
			0xe2 {
				if pos >= codes.len { return none }
				pos++
			}
			0xe6 {
				if !previous_pair { return none }
				pair = true
			}
			0xe7 {
				if codes.len - pos < 2 { return none }
				reg := (*codes)[pos]
				arg := (*codes)[pos + 1]
				pos += 2
				if reg & 0x80 != 0 || arg >> 6 == 3 { return none }
				pair = reg & 0x40 != 0
				if reg & 0x20 != 0 { bytes += u64((arg & 63) + 1) * 16 }
			}
			else { return none }
		}
	}
	return none
}
