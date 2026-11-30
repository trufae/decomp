// Copyright (c) 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
// fd-opt/src/simplify/width.rs: scalar slices, inserts, concatenation, narrowing.
module ir

fn slice_rewrite(f &Function, inst Inst, source int, lo int, width int) Inst {
	mut src := source
	mut at := lo
	for _ in 0 .. f.insts.len {
		i := f.insts[src]
		end := at + width
		match i.op {
			.trunc { src = i.a }
			.extract {
				at += int(i.imm)
				src = i.a
			}
			.zext, .sext {
				inner := f.insts[i.a].bits
				if end <= inner {
					src = i.a
				} else if at >= inner && i.op == .zext {
					return as_constant(inst, 0)
				} else if at == 0 {
					return rewrite_unary(inst, i.op, i.a)
				} else {
					break
				}
			}
			.concat {
				split := f.insts[i.b].bits
				if end <= split {
					src = i.b
				} else if at >= split {
					at -= split
					src = i.a
				} else {
					break
				}
			}
			.insert {
				start := int(i.imm)
				len := f.insts[i.b].bits
				if at >= start && end <= start + len {
					at -= start
					src = i.b
				} else if end <= start || at >= start + len {
					src = i.a
				} else {
					break
				}
			}
			.shl, .lshr, .ashr {
				count := konst(f, i.b) or { break }
				if count > 0x7fffffff { break }
				shift := int(count)
				if i.op == .shl {
					if at >= shift {
						at -= shift
						src = i.a
					} else if end <= shift {
						return as_constant(inst, 0)
					} else {
						break
					}
				} else if shift <= i.bits && end <= i.bits - shift {
					at += shift
					src = i.a
				} else if i.op == .lshr && u64(at) + count >= u64(i.bits) {
					return as_constant(inst, 0)
				} else {
					break
				}
			}
			.band, .bor, .bxor {
				constant := konst(f, i.b) or { break }
				field := (constant >> at) & width_mask(width)
				if field == 0 && i.op == .band { return as_constant(inst, 0) }
				transparent := if i.op == .band { field == width_mask(width) } else { field == 0 }
				if !transparent { break }
				src = i.a
			}
			else { break }
		}
	}
	whole := f.insts[src].bits
	if src == source && at == lo {
		if inst.op == .extract && lo == 0 {
			return if width == whole {
				as_copy(inst, src)
			} else {
				rewrite_unary(inst, .trunc, src)
			}
		}
		return inst
	}
	if at == 0 && width == whole { return as_copy(inst, src) }
	if at == 0 { return rewrite_unary(inst, .trunc, src) }
	return Inst{ ...rewrite_unary(inst, .extract, src), imm: u64(at) }
}

fn narrow_operand(f &Function, value int, width int) ?int {
	i := f.insts[value]
	if i.op == .constant { return -1 }
	if i.op in [.zext, .sext] && f.insts[i.a].bits == width { return i.a }
	return none
}

fn simplify_width(mut f Function, id int, uses &[]int) Inst {
	i := f.insts[id]
	a := i.a
	w := i.bits
	if i.op in [.zext, .sext, .trunc, .extract] && f.insts[a].bits == w && (i.op != .extract || i.imm == 0) {
		return as_copy(i, a)
	}
	match i.op {
		.zext {
			if x := unary_source(f, a, .zext) { return rewrite_unary(i, .zext, x) }
			if x := unary_source(f, a, .trunc) {
				if f.insts[x].bits == w && known_bits(f, x).zero | width_mask(f.insts[a].bits) == ~u64(0) {
					return as_copy(i, x)
				}
			}
		}
		.sext {
			if x := unary_source(f, a, .sext) { return rewrite_unary(i, .sext, x) }
			if x := unary_source(f, a, .zext) { return rewrite_unary(i, .zext, x) }
			if known_bits(f, a).zero & (u64(1) << (f.insts[a].bits - 1)) != 0 {
				return rewrite_unary(i, .zext, a)
			}
		}
		.trunc, .extract {
			lo := if i.op == .extract { int(i.imm) } else { 0 }
			if i.op == .extract && lo == w && f.insts[a].bits == 2 * w {
				if left, right := binary_sources(f, a, .mul) {
					for extension in [Op.zext, .sext] {
						if x := unary_source(f, left, extension) {
							if f.insts[x].bits != w { continue }
							op := if extension == .zext { Op.mul_hi_u } else { Op.mul_hi_s }
							if y := unary_source(f, right, extension) {
								if f.insts[y].bits == w { return rewrite_binary(i, op, x, y) }
							}
							if constant := konst(f, right) {
								low := constant & width_mask(w)
								extended := if extension == .zext {
									low
								} else {
									u64(sign_extend(low, w)) & width_mask(2 * w)
								}
								if extended == constant {
									y := rewrite_constant(mut f, id, w, low)
									return rewrite_binary(i, op, x, y)
								}
							}
						}
					}
				}
			}
			slice := slice_rewrite(f, i, a, lo, w)
			if slice != i { return slice }
			if i.op == .extract && w == 1 && lo + 1 == f.insts[a].bits && lo > 0 {
				zero := rewrite_constant(mut f, id, f.insts[a].bits, 0)
				return rewrite_binary(i, .slt, a, zero)
			}
			inner := f.insts[a]
			if i.op == .trunc && a < uses.len && uses[a] == 1 && inner.op in [.add, .sub, .mul,
				.band, .bor, .bxor, .shl] {
				mut x := narrow_operand(f, inner.a, w) or { return i }
				if inner.op == .shl {
					if count := konst(f, inner.b) {
						if x >= 0 && count < u64(w) { return rewrite_binary(i, .shl, x, inner.b) }
					}
					return i
				}
				mut y := narrow_operand(f, inner.b, w) or { return i }
				if x < 0 && y < 0 { return i }
				if x < 0 { x = rewrite_constant(mut f, id, w, f.insts[inner.a].imm) }
				if y < 0 { y = rewrite_constant(mut f, id, w, f.insts[inner.b].imm) }
				return rewrite_binary(i, inner.op, x, y)
			}
		}
		.insert {
			part := i.b
			lo := int(i.imm)
			len := f.insts[part].bits
			if len == w { return as_copy(i, part) }
			p := f.insts[part]
			if ((p.op == .extract && p.imm == i.imm) || (p.op == .trunc && lo == 0)) && p.a == a {
				return as_copy(i, a)
			}
			base := f.insts[a]
			if base.op == .insert && int(base.imm) >= lo && int(base.imm) + f.insts[base.b].bits <= lo + len {
				return Inst{ ...i, a: base.a }
			}
			if lo == 0 {
				zero_above := (base.op == .zext && f.insts[base.a].bits <= len) || known_bits(f, a).zero | width_mask(len) == ~u64(0)
				if zero_above { return rewrite_unary(i, .zext, part) }
			} else if base.op == .zext && f.insts[base.a].bits == lo && lo + len == w {
				return rewrite_binary(i, .concat, part, base.a)
			}
		}
		.concat {
			low := i.b
			if is_const(f, a, 0) { return rewrite_unary(i, .zext, low) }
			if f.insts[a].bits == f.insts[low].bits {
				if x, shift := binary_constant(f, a, .ashr) {
					if x == low && shift >= u64(f.insts[low].bits - 1) {
						return rewrite_unary(i, .sext, low)
					}
				}
			}
			h := f.insts[a]
			l := f.insts[low]
			if h.op in [.trunc, .extract] && l.op in [.trunc, .extract] && h.a == l.a {
				hi_at := if h.op == .extract { int(h.imm) } else { 0 }
				lo_at := if l.op == .extract { int(l.imm) } else { 0 }
				if hi_at == lo_at + l.bits {
					if lo_at == 0 {
						return if w == f.insts[h.a].bits {
							as_copy(i, h.a)
						} else {
							rewrite_unary(i, .trunc, h.a)
						}
					}
					return Inst{ ...rewrite_unary(i, .extract, h.a), imm: u64(lo_at) }
				}
			}
		}
		else {}
	}
	return i
}
