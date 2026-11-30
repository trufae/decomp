// Copyright (c) 2026 Dimitri Fourny and V decomp contributors. MIT license.
// fd-emit/facts.rs and print/expr.rs: value-preserving enum spellings.
module ir

pub struct PresentedEnumValue implements IClone {
pub:
	value u64
	name  string
}

pub struct PresentedEnum implements IClone {
pub:
	values []PresentedEnumValue
	flags  bool
}

pub fn (enumeration &PresentedEnum) spell(value u64) ?string {
	if value > 0x7fffffff { return none }
	for entry in enumeration.values { if entry.value == value { return entry.name.clone() } }
	if !enumeration.flags || value == 0 { return none }
	mut rest := value
	mut parts := []string{}
	for i := enumeration.values.len - 1; i >= 0; i-- {
		entry := &enumeration.values[i]
		if entry.value > 0 && entry.value <= 0x7fffffff && rest & entry.value == entry.value {
			rest &= ~entry.value
			parts << entry.name.clone()
		}
	}
	if rest != 0 || parts.len < 2 { return none }
	parts.reverse_in_place()
	return '(' + parts.join(' | ') + ')'
}

fn enum_at(f &Function, address int, bits int, shown &Presentation) ?int {
	mut base := address
	mut offset := i64(0)
	for _ in 0 .. 8 {
		if base < 0 || base >= f.insts.len { return none }
		inst := f.insts[base]
		if inst.op in [.copy, .zext] {
			base = inst.a
			continue
		}
		if inst.op in [.add, .sub] && f.insts[inst.b].op == .constant {
			offset += if inst.op == .add {
				i64(f.insts[inst.b].imm)
			} else {
				-i64(f.insts[inst.b].imm)
			}
			base = inst.a
			continue
		}
		break
	}
	if offset < 0 || offset > 0xffffffff { return none }
	hint := shown.value_types[base] or { return none }
	if hint.structure < 0 || hint.structure >= shown.structures.len { return none }
	for field in shown.structures[hint.structure].fields {
		if field.offset == u32(offset) && field.bits == bits && field.enum_id >= 0 {
			return field.enum_id
		}
	}
	return none
}

fn enum_of(f &Function, value int, shown &Presentation) ?int {
	mut id := value
	for _ in 0 .. 8 {
		if id < 0 || id >= f.insts.len { return none }
		inst := f.insts[id]
		if inst.op in [.copy, .zext, .sext, .trunc] {
			id = inst.a
			continue
		}
		if inst.op == .entry_reg { return shown.enum_inputs[inst.reg] or { return none } }
		if inst.op == .load { return enum_at(f, inst.a, inst.bits, shown) }
		return none
	}
	return none
}

fn enum_constant(f &Function, typed int, value u64, shown &Presentation) ?string {
	id := enum_of(f, typed, shown)?
	if id < 0 || id >= shown.enums.len { return none }
	return shown.enums[id].spell(value)
}

fn enum_store(f &Function, address int, bits int, value int, shown &Presentation) ?string {
	id := enum_at(f, address, bits, shown)?
	if id < 0 || id >= shown.enums.len || value < 0 || value >= f.insts.len || f.insts[value].op != .constant {
		return none
	}
	return shown.enums[id].spell(f.insts[value].imm & width_mask(bits))
}
