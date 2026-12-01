// SPDX-License-Identifier: MIT
module pipeline

import strconv
import x86

pub struct ScalarSearch {
pub:
	minimum          string
	maximum          string
	signed           bool
	width            int
	function_address ?u64
	cursor           int
	limit            int = 100
}

pub struct ScalarHit {
pub:
	address          string
	function_address string
	function_name    string
	operand          int
	kind             string
	width            int
	hex              string
	signed           string
	unsigned         string
	text             string
}

pub struct ScalarPage {
pub:
	matches []ScalarHit
	total   int
}

fn scalar_bound(text &string, signed bool) !u64 {
	raw := text.trim_space()
	negative := raw.starts_with('-')
	offset := if negative || raw.starts_with('+') { 1 } else { 0 }
	value := raw[offset..]
	hex := value.starts_with('0x') || value.starts_with('0X')
	digits := if hex { value[2..] } else { value }
	base := if hex { 16 } else { 10 }
	message := if signed {
		'Enter a signed 64-bit decimal or hexadecimal value.'
	} else {
		'Enter an unsigned 64-bit decimal or hexadecimal value.'
	}
	magnitude := strconv.parse_uint(digits, base, 64) or { return error(message) }
	sign_bit := u64(1) << 63
	if negative {
		if !signed || magnitude > sign_bit { return error(message) }
		return u64(0) - magnitude
	}
	if signed && magnitude >= sign_bit { return error(message) }
	return magnitude
}

struct ScalarOperand {
	value u64
	width int
	kind  string
}

fn instruction_scalar(ins &x86.Instruction, op &x86.Operand) ?ScalarOperand {
	if op.kind == .imm && !op.is_relative {
		// An encoded imm8 such as ADD EAX, -1 represents a sign-extended value.
		width := if !ins.is_arm64 && op.is_signed && ins.operand_width > op.width {
			ins.operand_width
		} else {
			op.width
		}
		return ScalarOperand{ value: op.immediate, width: width, kind: 'immediate' }
	}
	if op.kind == .memory && !op.mem.has_constant_offset && !op.mem.has_absolute
		&& op.mem.displacement != 0 {
		return ScalarOperand{
			value: u64(op.mem.displacement)
			width: op.mem.address_width
			kind:  'displacement'
		}
	}
	return none
}

fn scalar_signed(value u64, width int) i64 {
	shift := 64 - width
	return i64(value << shift) >> shift
}

fn scalar_order(value u64, signed bool) u64 {
	return if signed { value ^ (u64(1) << 63) } else { value }
}

// Match decoded numeric values rather than the spelling chosen by the formatter.
// Only the requested page materializes the previews and value strings.
pub fn (s &Session) search_scalars(search &ScalarSearch) !ScalarPage {
	if search.cursor < 0 || search.limit < 1 || search.limit > 500 {
		return error('Invalid scalar search cursor or limit (1..500).')
	}
	if search.width < 0 || search.width > 64 {
		return error('Scalar width must be 0 (any) or between 1 and 64 bits.')
	}
	minimum := scalar_order(scalar_bound(&search.minimum, search.signed)!, search.signed)
	maximum := if search.maximum.trim_space() == '' {
		minimum
	} else {
		scalar_order(scalar_bound(&search.maximum, search.signed)!, search.signed)
	}
	if minimum > maximum { return error('Maximum must be at least the minimum.') }
	index := if entry := search.function_address {
		s.program.function_at(entry) or { return error('No function starts at 0x${entry:x}.') }
	} else {
		-1
	}
	first := if index < 0 { 0 } else { index }
	end := if index < 0 { s.program.functions.len } else { index + 1 }
	mut matches := []ScalarHit{cap: search.limit}
	mut total := 0
	for f in s.program.functions[first..end] {
		for block in f.blocks {
			for id in block.instructions {
				ins := &f.instructions[id]
				for operand, op in ins.operands {
					if !op.visible { continue }
					scalar := instruction_scalar(ins, &op) or { continue }
					width := scalar.width
					if width < 1 || width > 64 || (search.width > 0 && width != search.width) {
						continue
					}
					shift := 64 - width
					unsigned_value := (scalar.value << shift) >> shift
					signed_value := scalar_signed(scalar.value, width)
					value := if search.signed {
						scalar_order(u64(signed_value), true)
					} else {
						unsigned_value
					}
					if value < minimum || value > maximum { continue }
					total++
					if total <= search.cursor || matches.len >= search.limit { continue }
					matches << ScalarHit{
						address:          '0x${ins.address:x}'
						function_address: '0x${f.address:x}'
						function_name:    f.name.clone()
						operand:          operand
						kind:             scalar.kind.clone()
						width:            width
						hex:              '0x${unsigned_value:x}'
						signed:           signed_value.str()
						unsigned:         unsigned_value.str()
						text:             ins.text.clone()
					}
				}
			}
		}
	}
	return ScalarPage{ matches: matches, total: total }
}
