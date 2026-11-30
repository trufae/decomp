// SPDX-License-Identifier: MIT
// fd-discover/x86_tables.rs: bounded arena of symbolic scalar values.
module discover

import x86

enum NodeKind {
	symbol
	constant
	zext
	sext
	add
	sum
	shl
	load
}

struct TableView {
	valid bool
	table u64
	index int = -1
	shift int
}

struct ValueNode {
	kind    NodeKind
	a       int = -1
	b       int = -1
	value   u64
	bits    int
	size    int
	address u64
	serial  int
	view    TableView
}

struct TermValue {
	value int
	shift int
}

struct Affine {
mut:
	constant u64
	terms    [2]TermValue
	len      int
}

struct ValueBound {
	max     u64
	guarded bool
}

struct BoundFact {
	value int
	bound ValueBound
}

struct ValueSlot {
	address Affine
	size    int
	value   int
}

struct MemoryValue {
	valid bool
	value int = -1
	view  TableView
}

struct Compare {
	valid    bool
	value    int
	constant u64
	width    int
}

enum FactKind {
	unknown
	zero_extended
	constant
}

struct RegFact {
	kind  FactKind
	value u64
	bits  int
}

struct TableMachine {
mut:
	nodes     []ValueNode
	regs      [16]int = [16]int{init: -1}
	initial   [16]int = [16]int{init: -1}
	facts     []BoundFact
	slots     []ValueSlot
	flags     Compare
	serial    int
	overflow  bool
	reg_facts [16]RegFact
	win64     bool
	returned  []int
}

fn (m &TableMachine) node(value int) ValueNode {
	if value < 0 || value >= m.nodes.len { return ValueNode{ serial: -1 } }
	return m.nodes[value]
}

fn (mut m TableMachine) push(node ValueNode) int {
	if m.nodes.len >= 4096 {
		m.overflow = true
		return 0
	}
	m.nodes << node
	return m.nodes.len - 1
}

fn (mut m TableMachine) fresh() int {
	m.serial++
	return m.push(ValueNode{ serial: m.serial })
}

fn (mut m TableMachine) intern(node ValueNode) int {
	for i, old in m.nodes { if old == node { return i } }
	return m.push(node)
}

fn (mut m TableMachine) constant(value u64) int {
	return m.intern(ValueNode{ kind: .constant, value: value })
}

fn (mut m TableMachine) zext(bits int, value int) int {
	if bits >= 64 { return value }
	n := m.node(value)
	if n.kind == .constant { return m.constant(n.value & low_mask(bits)) }
	if n.kind == .zext {
		if n.bits <= bits { return value }
		return m.zext(bits, n.a)
	}
	if n.kind == .sext && n.bits >= bits { return m.zext(bits, n.a) }
	if n.kind == .load && n.size * 8 <= bits { return value }
	return m.intern(ValueNode{ kind: .zext, a: value, bits: bits })
}

fn (mut m TableMachine) sext(bits int, value int) int {
	if bits >= 64 { return value }
	if bits <= 0 { return m.constant(0) }
	n := m.node(value)
	if n.kind == .constant { return m.constant(u64(i64(n.value << (64 - bits)) >> (64 - bits))) }
	if (n.kind == .zext && n.bits < bits) || (n.kind == .load && n.size * 8 < bits) { return value }
	return m.intern(ValueNode{ kind: .sext, a: value, bits: bits })
}

fn (mut m TableMachine) add_const(value int, constant u64) int {
	if constant == 0 { return value }
	n := m.node(value)
	if n.kind == .constant { return m.constant(n.value + constant) }
	if n.kind == .add { return m.add_const(n.a, n.value + constant) }
	return m.intern(ValueNode{ kind: .add, a: value, value: constant })
}

fn (mut m TableMachine) add(a int, b int) int {
	x := m.node(a)
	y := m.node(b)
	if x.kind == .constant { return m.add_const(b, x.value) }
	if y.kind == .constant { return m.add_const(a, y.value) }
	if x.kind == .add {
		sum := m.add(x.a, b)
		return m.add_const(sum, x.value)
	}
	if y.kind == .add {
		sum := m.add(a, y.a)
		return m.add_const(sum, y.value)
	}
	return m.intern(ValueNode{
		kind: .sum
		a:    if a < b { a } else { b }
		b:    if a < b {
			b
		} else {
			a
		}
	})
}

fn (mut m TableMachine) shl(value int, shift int) int {
	if shift == 0 { return value }
	if shift >= 64 { return m.constant(0) }
	n := m.node(value)
	if n.kind == .constant { return m.constant(n.value << shift) }
	if n.kind == .add {
		base := m.shl(n.a, shift)
		return m.add_const(base, n.value << shift)
	}
	if n.kind == .shl { return m.shl(n.a, n.bits + shift) }
	return m.intern(ValueNode{ kind: .shl, a: value, bits: shift })
}

fn (m &TableMachine) affine_walk(value int, shift int, depth int, mut out Affine) bool {
	if depth > 128 { return false }
	n := m.node(value)
	match n.kind {
		.constant {
			if shift < 64 { out.constant += n.value << shift }
		}
		.add {
			if shift < 64 { out.constant += n.value << shift }
			return m.affine_walk(n.a, shift, depth + 1, mut out)
		}
		.sum {
			return m.affine_walk(n.a, shift, depth + 1, mut out) && m.affine_walk(n.b, shift, depth + 1, mut out)
		}
		.shl { return m.affine_walk(n.a, shift + n.bits, depth + 1, mut out) }
		else {
			if out.len == 2 || shift >= 64 { return false }
			out.terms[out.len] = TermValue{ value: value, shift: shift }
			out.len++
		}
	}
	return true
}

fn (m &TableMachine) affine(value int) ?Affine {
	mut out := Affine{}
	if !m.affine_walk(value, 0, 0, mut out) { return none }
	if out.len == 2 && (out.terms[0].value > out.terms[1].value || (out.terms[0].value == out.terms[1].value && out.terms[0].shift > out.terms[1].shift)) {
		t := out.terms[0]
		out.terms[0] = out.terms[1]
		out.terms[1] = t
	}
	return out
}

fn (m &TableMachine) structural_bound(value int, depth int) ?ValueBound {
	if depth > 128 { return none }
	n := m.node(value)
	match n.kind {
		.constant { return ValueBound{ max: n.value } }
		.zext {
			cap := low_mask(n.bits)
			if b := m.bound_depth(n.a, depth + 1) {
				if b.max <= cap { return b }
			}
			return ValueBound{ max: cap }
		}
		.sext {
			b := m.bound_depth(n.a, depth + 1)?
			if b.max <= low_mask(n.bits - 1) { return b }
		}
		.load {
			if n.size < 8 { return ValueBound{ max: low_mask(n.size * 8) } }
		}
		.add {
			if n.value < u64(1) << 63 {
				b := m.bound_depth(n.a, depth + 1)?
				if n.value <= ~u64(0) - b.max {
					return ValueBound{ max: b.max + n.value, guarded: b.guarded }
				}
			}
		}
		.shl {
			b := m.bound_depth(n.a, depth + 1)?
			if n.bits < 64 && b.max <= ~u64(0) >> n.bits {
				return ValueBound{ max: b.max << n.bits, guarded: b.guarded }
			}
		}
		else {}
	}
	return none
}

fn (m &TableMachine) bound_depth(value int, depth int) ?ValueBound {
	mut found := false
	mut best := ValueBound{}
	if structural := m.structural_bound(value, depth) {
		best = structural
		found = true
	}
	for fact in m.facts {
		if fact.value == value && (!found || fact.bound.max < best.max || (fact.bound.max == best.max && fact.bound.guarded)) {
			best = fact.bound
			found = true
		}
	}
	if found { return best }
	return none
}

fn (m &TableMachine) bound(value int) ?ValueBound { return m.bound_depth(value, 0) }

fn (mut m TableMachine) reg(root int) int {
	if root < 0 || root >= 16 { return m.fresh() }
	if m.regs[root] < 0 {
		value := m.fresh()
		m.initial[root] = value
		fact := m.reg_facts[root]
		m.regs[root] = match fact.kind {
			.constant { m.constant(fact.value) }
			.zero_extended { m.zext(fact.bits, value) }
			.unknown { value }
		}
	}
	return m.regs[root]
}

fn (mut m TableMachine) read(reg x86.Register) int {
	if !reg.is_gpr() || reg.low_bit() != 0 { return m.fresh() }
	value := m.reg(reg.root())
	return m.zext(reg.width(), value)
}

fn (mut m TableMachine) write(reg x86.Register, value int) {
	if !reg.is_gpr() { return }
	m.regs[reg.root()] = if reg.width() == 64 {
		value
	} else if reg.width() == 32 {
		m.zext(32, value)
	} else {
		m.fresh()
	}
}

fn (m &TableMachine) needs(value int, depth int) u32 {
	if depth > 32 { return 0 }
	n := m.node(value)
	return match n.kind {
		.symbol {
			mut out := u32(0)
			for reg in 0 .. 16 { if m.initial[reg] == value { out |= u32(1) << reg } }
			out
		}
		.constant { 0 }
		.sum { m.needs(n.a, depth + 1) | m.needs(n.b, depth + 1) }
		else { m.needs(n.a, depth + 1) }
	}
}
