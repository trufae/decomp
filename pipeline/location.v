module pipeline

import discover
import project
import strconv

const location_match_limit = 40

pub struct LocationMatch {
pub:
	address          string
	function_address string
	name             string
}

pub struct LocationMatches {
pub:
	matches []LocationMatch
	total   int
}

struct InstructionSlot {
	block    int
	position int
}

fn disassembly_instruction(f &discover.Function, address u64) ?InstructionSlot {
	for index, block in f.blocks {
		if address < block.address || address >= block.end_address { continue }
		for position, id in block.instructions {
			if f.instructions[id].address == address {
				return InstructionSlot{ block: index, position: position }
			}
		}
	}
	return none
}

fn disassembly_has_address(f &discover.Function, address u64) bool {
	return disassembly_instruction(f, address) != none
}

fn (s &Session) instruction_owner(address u64) ?int {
	if !s.img.is_executable(address) { return none }
	if index := s.program.function_at(address) {
		if disassembly_has_address(&s.program.functions[index], address) { return index }
	}
	for index in 0 .. s.program.functions.len {
		if disassembly_has_address(&s.program.functions[index], address) { return index }
	}
	return none
}

fn (s &Session) location_at(address u64, name &string) !LocationMatch {
	_ := s.img.mapping_at(address) or { return error('Address 0x${address:x} is unmapped.') }
	if index := s.instruction_owner(address) {
		f := &s.program.functions[index]
		return LocationMatch{
			address:          '0x${address:x}'
			function_address: '0x${f.address:x}'
			name:             if name.len > 0 {
				name.clone()
			} else {
				f.name.clone()
			}
		}
	}
	return LocationMatch{ address: '0x${address:x}', name: name.clone() }
}

// Resolve mapped addresses and exact symbol names. A byte inside an
// instruction still refers to that exact byte in Memory.
pub fn (s &Session) resolve_location(input &string) !LocationMatches {
	query := input.trim_space()
	if query == '' { return error('Enter an address or symbol name.') }
	hexadecimal := query.starts_with('0x') || query.starts_with('0X')
	if hexadecimal || query.bytes().all(it.is_digit()) {
		address := strconv.parse_uint(query, if hexadecimal { 0 } else { 10 }, 64) or {
			return error('Invalid address ${query}.')
		}
		empty := ''
		return LocationMatches{ matches: [s.location_at(address, &empty)!], total: 1 }
	}
	mut builder := SymbolPageBuilder{ exact: query.clone(), limit: location_match_limit }
	for f in s.program.functions {
		if !f.matches_name(&query) { continue }
		address := '0x${f.address:x}'
		builder.add(&SymbolBrowserRow{ address: address, mapped: s.img.mapping_at(f.address) != none, name: query.clone() }, &address)
	}
	all := ''
	s.symbol_definitions(&all, mut builder)
	s.symbol_imports(mut builder)
	s.symbol_exports(mut builder)
	if builder.total == 0 { return error('No mapped symbol named ${query}.') }
	mut matches := []LocationMatch{cap: builder.rows.len}
	for row in builder.rows {
		address := row.navigation_address()
		matches << s.location_at(project.parse_address(&address)!, &row.name)!
	}
	return LocationMatches{ matches: matches, total: builder.total }
}
