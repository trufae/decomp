// Copyright (c) 2026 Dimitri Fourny and contributors. SPDX-License-Identifier: MIT
// Exact fd-project/src/lib.rs quick_hash: four multiply/rotate lanes, padded
// final chunk (even for an exact multiple), then the source avalanche.
module project

import toml

pub fn quick_hash(data &[]u8) string {
	keys := [u64(0x9e3779b97f4a7c15), 0xc2b2ae3d27d4eb4f, 0x165667b19e3779f9, 0x27d4eb2f165667c5]!
	mut lanes := [keys[0] ^ u64(data.len), keys[1], keys[2], keys[3]]!
	for base := 0; base <= data.len; base += 32 {
		for lane in 0 .. 4 {
			mut word := u64(0)
			for byte in 0 .. 8 {
				index := base + lane * 8 + byte
				if index < data.len { word |= u64((*data)[index]) << (byte * 8) }
			}
			value := (lanes[lane] ^ word) * keys[lane]
			lanes[lane] = (value << 29) | (value >> 35)
		}
	}
	mut value := lanes[0] ^ ((lanes[1] << 17) | (lanes[1] >> 47)) ^ ((lanes[2] << 31) | (lanes[2] >> 33)) ^ ((lanes[3] << 47) | (lanes[3] >> 17))
	value ^= value >> 33
	value *= u64(0xff51afd7ed558ccd)
	value ^= value >> 33
	return '${value:016x}'
}

fn metadata_hash(doc &toml.Doc, key string, digits int, optional bool) !string {
	value := doc.value(key.clone())
	if value is toml.Null && optional { return '' }
	if value !is string { return error('project ${key} must be a hexadecimal string') }
	text := value.string()
	if text.len != digits { return error('project ${key} must have ${digits} hexadecimal digits') }
	for index in 0 .. text.len {
		if !text[index].is_hex_digit() {
			return error('project ${key} must have ${digits} hexadecimal digits')
		}
	}
	return text.to_lower()
}
