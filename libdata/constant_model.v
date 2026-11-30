// Copyright (c) 2026 Dimitri Fourny and V decomp contributors. MIT license.
module libdata

// A signed i128 bit pattern, stored without relying on a C extension.
pub struct ConstantValue {
pub:
	lo u64
	hi u64
}

pub fn (value ConstantValue) as_u64() ?u64 {
	if value.hi != 0 { return none }
	return value.lo
}

pub fn (value ConstantValue) as_i64() ?i64 {
	if (value.hi == 0 && value.lo <= u64(0x7fffffffffffffff)) || (value.hi == ~u64(0) && value.lo >= u64(0x8000000000000000)) {
		return i64(value.lo)
	}
	return none
}

pub fn (value ConstantValue) hex() string {
	if value.hi == 0 { return '0x${value.lo:x}' }
	return '0x${value.hi:x}${value.lo:016x}'
}

fn (value ConstantValue) masked(bits int) ConstantValue {
	if bits >= 128 { return value }
	if bits <= 0 { return ConstantValue{} }
	if bits < 64 { return ConstantValue{ lo: value.lo & ((u64(1) << bits) - 1) } }
	if bits == 64 { return ConstantValue{ lo: value.lo } }
	return ConstantValue{ lo: value.lo, hi: value.hi & ((u64(1) << (bits - 64)) - 1) }
}

fn (value ConstantValue) and(other ConstantValue) ConstantValue {
	return ConstantValue{ lo: value.lo & other.lo, hi: value.hi & other.hi }
}

fn (value ConstantValue) without(other ConstantValue) ConstantValue {
	return ConstantValue{ lo: value.lo & ~other.lo, hi: value.hi & ~other.hi }
}

fn (value ConstantValue) is_zero() bool { return value.lo == 0 && value.hi == 0 }

fn (value ConstantValue) ones() int {
	mut count := 0
	mut low := value.lo
	mut high := value.hi
	for low != 0 {
		low &= low - 1
		count++
	}
	for high != 0 {
		high &= high - 1
		count++
	}
	return count
}

pub struct NamedConstant implements IClone {
pub:
	name   string
	value  ConstantValue
	source string
	line   int
}

pub enum ConstantKind {
	values
	flags
	octal
}

pub struct ConstantField implements IClone {
pub:
	mask  string
	names []string
}

pub struct ConstantSet implements IClone {
pub:
	name   string
	kind   ConstantKind
	names  []string
	fields []ConstantField
	source string
	line   int
}

struct ConstantArgument implements IClone {
	param    int
	set_name string
	source   string
	line     int
}

pub struct ConstantSpelling implements IClone {
pub:
	name  string
	value ConstantValue
}
