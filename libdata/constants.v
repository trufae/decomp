// Copyright (c) 2026 Dimitri Fourny and V decomp contributors. MIT license.
// fd-libdata/constants.rs: exact values, masks, wider flags and octal modes.
module libdata

pub fn (cat &Catalogue) constant(name &string) ?ConstantValue {
	index := cat.constant_names[*name] or { return none }
	return cat.constants[index].value
}

pub fn (cat &Catalogue) constant_set_index(function &string, param int) ?int {
	if param < 0 { return none }
	args := cat.constant_arguments[*function] or { return none }
	for argument in args {
		if argument.param == param { return cat.constant_set_names[argument.set_name] }
	}
	return none
}

pub fn (cat &Catalogue) constant_set(function &string, param int) ?ConstantSet {
	index := cat.constant_set_index(function, param)?
	return cat.constant_sets[index].clone()
}

fn (cat &Catalogue) constant_word(name &string, bits int) ?ConstantValue {
	value := if name.starts_with('0x') {
		digits := name[2..].clone()
		parse_constant_value(&digits) or { return none }
	} else {
		cat.constant(name)?
	}
	return value.masked(bits)
}

// Includes all aliases of one value in source order, including field members.
pub fn (cat &Catalogue) constant_values(set int, bits int) []ConstantSpelling {
	mut values := []ConstantSpelling{}
	if set < 0 || set >= cat.constant_sets.len || bits <= 0 || bits > 128 { return values }
	cat.collect_constant_values(set, bits, false, mut values)
	return values
}

fn (cat &Catalogue) collect_constant_values(set int, bits int, flags bool, mut values []ConstantSpelling) {
	definition := &cat.constant_sets[set]
	if flags {
		for field in definition.fields {
			if _ := cat.constant_word(&field.mask, bits) { continue }
			for name in field.names {
				if value := cat.constant_word(&name, bits) {
					values << ConstantSpelling{ name: name.clone(), value: value }
				}
			}
		}
	}
	for name in definition.names {
		if value := cat.constant_word(&name, bits) {
			values << ConstantSpelling{ name: name.clone(), value: value }
		}
	}
	if !flags {
		for field in definition.fields {
			for name in field.names {
				if value := cat.constant_word(&name, bits) {
					values << ConstantSpelling{ name: name.clone(), value: value }
				}
			}
		}
	}
}

pub fn (cat &Catalogue) constant_names_for(function &string, param int, value u64, bits int) []string {
	mut result := []string{}
	index := cat.constant_set_index(function, param) or { return result }
	values := cat.constant_values(index, bits)
	word := ConstantValue{ lo: value }.masked(bits)
	for candidate in values { if candidate.value == word { result << candidate.name.clone() } }
	return result
}

pub fn (cat &Catalogue) constant_expression(function &string, param int, value u64, bits int) ?string {
	index := cat.constant_set_index(function, param)?
	return cat.set_expression(index, value, bits)
}

pub fn (cat &Catalogue) set_expression(set int, value u64, bits int) ?string {
	if set < 0 || set >= cat.constant_sets.len || bits <= 0 || bits > 128 { return none }
	definition := &cat.constant_sets[set]
	word := ConstantValue{ lo: value }.masked(bits)
	match definition.kind {
		.octal {
			if word.hi != 0 || word.lo < 8 || word.lo > 4095 { return none }
			return '0${word.lo:o}'
		}
		.values {
			values := cat.constant_values(set, bits)
			for candidate in values { if candidate.value == word { return candidate.name.clone() } }
			return none
		}
		.flags { return cat.flag_expression(set, word, bits) }
	}
}

fn (cat &Catalogue) flag_expression(set int, word ConstantValue, bits int) ?string {
	mut parts := []string{}
	if !cat.fill_flag_parts(set, word, bits, mut parts) { return none }
	return parts.join(' | ')
}

fn (cat &Catalogue) fill_flag_parts(set int, word ConstantValue, bits int, mut parts []string) bool {
	definition := &cat.constant_sets[set]
	mut rest := word
	mut named := false
	for field in definition.fields {
		mask := cat.constant_word(&field.mask, bits) or { continue }
		value := rest.and(mask)
		for name in field.names {
			candidate := cat.constant_word(&name, bits) or { continue }
			if candidate != value { continue }
			parts << name.clone()
			named = named || !value.is_zero()
			rest = rest.without(mask)
			break
		}
	}
	mut flags := []ConstantSpelling{}
	cat.collect_constant_values(set, bits, true, mut flags)
	if word.is_zero() && parts.len == 0 {
		for flag in flags {
			if flag.value.is_zero() {
				parts << flag.name.clone()
				return true
			}
		}
		return false
	}
	// A multi-bit name wins over any of its parts. Ties retain table order.
	mut width := bits
	for width > 0 {
		for flag in flags {
			if flag.value.ones() == width && rest.and(flag.value) == flag.value {
				parts << flag.name.clone()
				named = true
				rest = rest.without(flag.value)
			}
		}
		width--
	}
	if parts.len == 0 || (!named && !rest.is_zero()) { return false }
	if !rest.is_zero() { parts << rest.hex() }
	return true
}
