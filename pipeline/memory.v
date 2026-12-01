// SPDX-License-Identifier: MIT
module pipeline

import strings

pub const memory_read_limit = 65536

pub struct MemoryMapping {
pub:
	start       string
	end         string
	permissions string
	file_offset u64
	file_size   u64
	zero_fill   u64
	relro       bool
}

pub struct MemoryBytes {
pub:
	address string
	length  int
	hex     string
}

pub fn (s &Session) memory_map() []MemoryMapping {
	mut rows := []MemoryMapping{cap: s.img.mappings.len}
	for mapping in s.img.mappings {
		read := if mapping.readable { 'r' } else { '-' }
		write := if mapping.writable { 'w' } else { '-' }
		execute := if mapping.executable { 'x' } else { '-' }
		rows << MemoryMapping{
			start:       '0x${mapping.va:x}'
			end:         '0x${mapping.va + mapping.size:x}'
			permissions: read + write + execute
			file_offset: mapping.file_offset
			file_size:   mapping.file_size
			zero_fill:   mapping.size - mapping.file_size
			relro:       mapping.relro
		}
	}
	return rows
}

fn (s &Session) read_memory(address u64, length int) ![]u8 {
	if length < 1 || length > memory_read_limit {
		return error('memory read length must be between 1 and ${memory_read_limit} bytes')
	}
	return s.img.bytes_at(address, u64(length))
}

pub fn (s &Session) memory_bytes(address u64, length int) !MemoryBytes {
	bytes := s.read_memory(address, length)!
	return MemoryBytes{ address: '0x${address:x}', length: bytes.len, hex: bytes.hex() }
}

pub fn (s &Session) memory_dump(address u64, length int) !string {
	bytes := s.read_memory(address, length)!
	mut out := strings.new_builder(bytes.len * 5)
	for start := 0; start < bytes.len; start += 16 {
		end := if start + 16 < bytes.len { start + 16 } else { bytes.len }
		out.write_string('0x${address + u64(start):016x}  ')
		for i in start .. end { out.write_string('${bytes[i]:02x} ') }
		for _ in end .. start + 16 { out.write_string('   ') }
		out.write_string(' |')
		for i in start .. end {
			byte := bytes[i]
			out.write_u8(if byte >= 0x20 && byte <= 0x7e { byte } else { `.` })
		}
		out.writeln('|')
	}
	return out.str()
}
