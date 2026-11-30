// Copyright (c) 2026 fast-decomp contributors and V decomp contributors. MIT license.
// The fixed FDLIBSIG v1 hash; changing this changes the on-disk signature format.
module libid

pub struct Hasher {
mut:
	state u64
	word  u64
pub mut:
	len u64
}

fn mix(value u64) u64 {
	mut x := value
	x ^= x >> 30
	x *= u64(0xbf58476d1ce4e5b9)
	x ^= x >> 27
	x *= u64(0x94d049bb133111eb)
	return x ^ (x >> 31)
}

pub fn new_hasher(seed u64) Hasher { return Hasher{ state: mix(seed ^ u64(0x6a09e667f3bcc908)) } }

pub fn (mut h Hasher) byte(value u8) {
	h.word |= u64(value) << (8 * (h.len & 7))
	h.len++
	if h.len & 7 == 0 {
		h.state = mix(h.state ^ h.word) + h.len
		h.word = 0
	}
}

pub fn (mut h Hasher) bytes(data &[]u8) {
	for value in data { h.byte(value) }
}

pub fn (mut h Hasher) u32(value u32) {
	for shift in 0 .. 4 { h.byte(u8(value >> (8 * shift))) }
}

pub fn (mut h Hasher) u64(value u64) {
	for shift in 0 .. 8 { h.byte(u8(value >> (8 * shift))) }
}

pub fn (mut h Hasher) text(value &string) {
	h.u32(u32(value.len))
	for i in 0 .. value.len { h.byte((*value)[i]) }
}

pub fn (h &Hasher) finish() u64 { return mix(h.state ^ h.word ^ mix(h.len)) }

pub fn name_hash(name &string) u64 {
	mut h := new_hasher(3)
	h.text(name)
	return h.finish()
}
