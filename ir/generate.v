// Copyright (c) 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
// Compiler-shaped register-form test programs from fd-opt/src/gen.rs.
module ir

pub enum GenerateShape {
	stress
	lifted
}

pub struct GenerateConfig {
pub:
	shape                  GenerateShape
	blocks                 int = 8
	instructions_per_block int = 6
	abi                    Abi
}

struct GeneratePlan implements IClone {
mut:
	kind    int // 0 exit, 1 jump, 2 branch, 3 switch, 4 absorbed
	target  int
	other   int
	targets []int
}

struct GenerateRegion {
	lo   int
	hi   int
	exit int
}

struct FunctionGenerator {
mut:
	f       Function
	rng     EquivRng
	shape   GenerateShape
	block   int
	address u64
}

fn structured_plan(mut plan []GeneratePlan, mut rng EquivRng) {
	count := plan.len
	if count < 2 { return }
	epilogue := count - 1
	mut work := [GenerateRegion{0, epilogue, epilogue}]
	for work.len > 0 {
		r := work.pop()
		n := r.hi - r.lo
		if n == 1 {
			plan[r.lo] = GeneratePlan{ kind: 1, target: r.exit }
			continue
		}
		roll := rng.below(100)
		sequence := if n > 6 { 55 } else { 30 }
		if roll < sequence {
			mid := r.lo + 1 + rng.below(n - 1)
			work << GenerateRegion{r.lo, mid, mid}
			work << GenerateRegion{mid, r.hi, r.exit}
		} else if roll < sequence + 15 {
			plan[r.lo] = GeneratePlan{
				kind:   2
				target: if rng.chance(5) {
					epilogue
				} else {
					r.exit
				}
				other:  r.lo + 1
			}
			work << GenerateRegion{r.lo + 1, r.hi, r.exit}
		} else if roll < sequence + 27 && n >= 3 {
			mid := r.lo + 2 + rng.below(n - 2)
			plan[r.lo] = GeneratePlan{ kind: 2, target: mid, other: r.lo + 1 }
			work << GenerateRegion{r.lo + 1, mid, r.exit}
			work << GenerateRegion{mid, r.hi, r.exit}
		} else if roll < sequence + 35 {
			plan[r.lo] = GeneratePlan{ kind: 2, target: r.exit, other: r.lo + 1 }
			work << GenerateRegion{r.lo + 1, r.hi, r.lo}
		} else if n >= 5 {
			arms := 2 + rng.below(if n - 1 < 6 { n - 2 } else { 5 })
			mut starts := [r.lo + 1]
			for _ in 1 .. arms {
				start := r.lo + 2 + rng.below(n - 2)
				if start !in starts { starts << start }
			}
			starts.sort()
			for index, start in starts {
				work << GenerateRegion{start, if index + 1 < starts.len {
					starts[index + 1]
				} else {
					r.hi
				}, r.exit}
			}
			plan[r.lo] = GeneratePlan{ kind: 3, targets: starts, target: r.exit }
		} else {
			mid := r.lo + 1 + rng.below(n - 1)
			work << GenerateRegion{r.lo, mid, mid}
			work << GenerateRegion{mid, r.hi, r.exit}
		}
	}
	mut preds := []int{len: count}
	for item in &plan {
		if item.kind in [1, 2, 3] { preds[item.target]++ }
		if item.kind == 2 { preds[item.other]++ }
		for target in item.targets { preds[target]++ }
	}
	for block in 0 .. count {
		for plan[block].kind == 1 {
			target := plan[block].target
			if target == block || target == 0 || preds[target] != 1 { break }
			plan[block] = plan[target].clone()
			plan[target] = GeneratePlan{ kind: 4 }
		}
	}
}

// generate_function is deterministic for a seed/configuration and uses the same
// instruction-family distributions as the source. SIMD roots use scalar lanes.
pub fn generate_function(seed u64, config GenerateConfig) Function {
	count := if config.blocks < 1 { 1 } else { config.blocks }
	address := u64(0x400000) + (seed & 0xffff) * 0x100
	mut g := FunctionGenerator{
		f:       new_function('generated_${seed}', address, config.abi)
		rng:     EquivRng{ state: seed * u64(0x2545f4914f6cdd1d) ^ u64(0x12345678) }
		shape:   config.shape
		address: address
	}
	for block in 0 .. count { g.f.add_block(address + u64(block)) }
	mut plan := []GeneratePlan{len: if config.shape == .lifted { count } else { 0 }}
	if plan.len > 0 { structured_plan(mut plan, mut g.rng) }
	for block in 0 .. count {
		g.block = block
		if plan.len > 0 && plan[block].kind == 4 {
			g.f.set_term(block, Term{ kind: .invalid })
			continue
		}
		amount := if config.instructions_per_block < 0 { 0 } else { config.instructions_per_block }
		instructions := if config.shape == .stress {
			g.rng.below(amount * 2 + 1)
		} else {
			amount / 2 + g.rng.below(amount + 1)
		}
		for _ in 0 .. instructions {
			g.next_address()
			g.machine_instruction()
			if g.f.blocks[g.block].term.kind != .unset { break }
		}
		if g.f.blocks[g.block].term.kind == .unset {
			g.next_address()
			if config.shape == .lifted {
				ending := plan[block].clone()
				g.planned_terminator(&ending)
			} else {
				g.random_terminator(count, block)
			}
		}
	}
	return g.f
}

fn (mut g FunctionGenerator) next_address() { g.address += u64(1 + g.rng.below(7)) }

fn (mut g FunctionGenerator) emit(inst Inst) int {
	return g.f.append(g.block, Inst{ ...inst, address: g.address })
}

fn (mut g FunctionGenerator) number(bits int, value u64) int {
	return g.emit(Inst{ op: .constant, bits: bits, imm: value & width_mask(bits) })
}

fn (mut g FunctionGenerator) unary(op Op, bits int, a int) int {
	return g.emit(Inst{ op: op, bits: bits, a: a })
}

fn (mut g FunctionGenerator) binary(op Op, a int, b int) int {
	bits := if integer_comparison(op) || op in [.feq, .flt, .fle, .funordered] {
		1
	} else {
		g.f.insts[a].bits
	}
	return g.emit(Inst{ op: op, bits: bits, a: a, b: b })
}

fn (mut g FunctionGenerator) choose(items []int) int { return items[g.rng.below(items.len)] }

fn (mut g FunctionGenerator) gpr() int {
	regs := [0, 1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]
	return regs[g.rng.below(if g.rng.chance(60) { 4 } else { regs.len })]
}

fn (mut g FunctionGenerator) width() int {
	return if g.shape == .stress {
		g.choose([8, 16, 32, 64])
	} else {
		g.choose([64, 64, 64, 32, 32, 32, 32, 8, 16])
	}
}

fn (mut g FunctionGenerator) read(reg int, bits int) int {
	root_bits := if register_bits(reg) <= 64 { register_bits(reg) } else { 64 }
	root := g.emit(Inst{ op: .get_reg, bits: root_bits, reg: reg })
	return if bits == root_bits {
		root
	} else {
		g.unary(if bits < root_bits { Op.trunc } else { Op.zext }, bits, root)
	}
}

fn (mut g FunctionGenerator) write(reg int, value int) {
	bits := g.f.insts[value].bits
	root := if register_bits(reg) == 1 || bits == 64 {
		value
	} else if bits == 32 {
		g.unary(.zext, 64, value)
	} else {
		old := g.read(reg, 64)
		g.emit(Inst{ op: .insert, bits: 64, a: old, b: value })
	}
	g.emit(Inst{ op: .set_reg, bits: g.f.insts[root].bits, reg: reg, a: root })
}

fn (mut g FunctionGenerator) immediate(bits int) int { return g.number(bits, g.rng.edge()) }

fn (mut g FunctionGenerator) operand(bits int) int {
	return if g.rng.chance(35) {
		g.immediate(bits)
	} else {
		reg := g.gpr()
		g.read(reg, bits)
	}
}

fn (mut g FunctionGenerator) address_value() int {
	stack := g.rng.chance(if g.shape == .lifted { 60 } else { 30 })
	reg := if stack { 4 } else { g.gpr() }
	base := g.read(reg, 64)
	displacement := u64(g.rng.below(32) * 8) - if stack { u64(0) } else { u64(64) }
	disp := g.number(64, displacement)
	mut addr := g.binary(.add, base, disp)
	if g.rng.chance(20) {
		index_reg := g.gpr()
		index := g.read(index_reg, 64)
		scale := g.number(8, u64(g.rng.below(4)))
		scaled := g.binary(.shl, index, scale)
		addr = g.binary(.add, addr, scaled)
	}
	return addr
}

fn (mut g FunctionGenerator) flags_sub(a int, b int) {
	bits := g.f.insts[a].bits
	keep := if g.shape == .lifted { 45 } else { 75 }
	zero := g.number(bits, 0)
	if g.rng.chance(keep) {
		zf := if g.rng.chance(50) {
			difference := g.binary(.sub, a, b)
			g.binary(.eq, difference, zero)
		} else {
			g.binary(.eq, a, b)
		}
		g.write(19, zf)
	}
	no_borrow := g.number(1, 0)
	if g.rng.chance(keep) {
		cf := if g.rng.chance(50) {
			g.binary(.ult, a, b)
		} else {
			g.emit(Inst{ op: .sub_borrow, bits: 1, a: a, b: b, c: no_borrow })
		}
		g.write(16, cf)
	}
	if g.rng.chance(keep) {
		difference := g.binary(.sub, a, b)
		sf := if g.rng.chance(50) {
			g.binary(.slt, difference, zero)
		} else {
			g.emit(Inst{ op: .extract, bits: 1, a: difference, imm: u64(bits - 1) })
		}
		g.write(20, sf)
	}
	if g.rng.chance(keep) {
		of := g.emit(Inst{ op: .sub_overflow, bits: 1, a: a, b: b, c: no_borrow })
		g.write(21, of)
	}
}

fn (mut g FunctionGenerator) flags_result(result int) {
	zero := g.number(g.f.insts[result].bits, 0)
	zf := g.binary(.eq, result, zero)
	sf := g.binary(.slt, result, zero)
	g.write(19, zf)
	g.write(20, sf)
	if g.rng.chance(70) {
		clear := g.number(1, 0)
		g.write(16, clear)
		g.write(21, clear)
	} else {
		undef := g.emit(Inst{ op: .undef, bits: 1 })
		g.write(16, undef)
	}
}

fn (mut g FunctionGenerator) condition() int {
	if g.rng.chance(if g.shape == .lifted { 80 } else { 30 }) {
		bits := g.width()
		reg := g.gpr()
		a := g.read(reg, bits)
		b := g.operand(bits)
		ccs := [Op.eq, .ne, .ult, .ule, .ugt, .uge, .slt, .sle, .sgt, .sge]
		first := g.binary(ccs[g.rng.below(ccs.len)], a, b)
		if !g.rng.chance(35) { return first }
		swap := g.rng.chance(50)
		second := g.binary(ccs[g.rng.below(ccs.len)], if swap { b } else { a }, if swap {
			a
		} else {
			b
		})
		ops := [Op.band, .bor, .bxor]
		return g.binary(ops[g.rng.below(ops.len)], first, second)
	}
	which := if g.shape == .lifted { g.choose([0, 1, 4, 5, 8, 9, 10, 13]) } else { g.rng.below(14) }
	z := g.read(19, 1)
	c := g.read(16, 1)
	s := g.read(20, 1)
	o := g.read(21, 1)
	return match which {
		0 { z }
		1 { g.unary(.bit_not, 1, z) }
		2 { c }
		3 {
			one := g.number(1, 1)
			g.binary(.bxor, c, one)
		}
		4, 5 {
			be := g.binary(.bor, c, z)
			if which == 4 { be } else { g.unary(.bit_not, 1, be) }
		}
		6 { g.binary(.bxor, s, o) }
		7 { g.binary(.eq, s, o) }
		8, 9 {
			lt := g.binary(.ne, s, o)
			le := g.binary(.bor, z, lt)
			if which == 8 { le } else { g.unary(.bit_not, 1, le) }
		}
		10 {
			nz := g.unary(.bit_not, 1, z)
			ge := g.binary(.eq, s, o)
			g.binary(.band, nz, ge)
		}
		11 { s }
		12 {
			ns := g.unary(.bit_not, 1, s)
			nz := g.unary(.bit_not, 1, z)
			g.binary(.band, nz, ns)
		}
		else { g.binary(.bor, z, s) }
	}
}

fn (mut g FunctionGenerator) machine_instruction() {
	roll := g.rng.below(100)
	kind := if g.shape == .lifted {
		if roll < 18 {
			0
		} else if roll < 32 {
			1
		} else if roll < 42 {
			2
		} else if roll < 58 {
			3
		} else if roll < 68 {
			4
		} else if roll < 73 {
			5
		} else if roll < 77 {
			6
		} else if roll < 81 {
			7
		} else if roll < 85 {
			8
		} else if roll < 89 {
			9
		} else if roll < 93 {
			10
		} else if roll < 95 {
			11
		} else if roll == 95 {
			12
		} else if roll == 96 {
			13
		} else if roll == 97 {
			14
		} else if roll == 98 {
			15
		} else {
			16
		}
	} else {
		if roll < 8 {
			0
		} else if roll < 14 {
			1
		} else if roll < 20 {
			2
		} else if roll < 32 {
			3
		} else if roll < 42 {
			4
		} else if roll < 50 {
			5
		} else if roll < 54 {
			6
		} else if roll < 59 {
			7
		} else if roll < 65 {
			8
		} else if roll < 67 {
			9
		} else if roll < 71 {
			10
		} else if roll < 76 {
			11
		} else if roll < 80 {
			12
		} else if roll < 83 {
			13
		} else if roll < 87 {
			14
		} else if roll < 90 {
			15
		} else if roll < 93 {
			16
		} else if roll == 93 {
			17
		} else if roll == 94 {
			0
		} else if roll == 95 {
			18
		} else if roll == 96 {
			19
		} else if roll == 97 {
			20
		} else if roll == 98 {
			21
		} else {
			22
		}
	}
	match kind {
		0 {
			bits := g.width()
			value := g.operand(bits)
			reg := g.gpr()
			g.write(reg, value)
		}
		1 {
			bits := g.width()
			addr := g.address_value()
			value := g.unary(.load, bits, addr)
			dst := g.gpr()
			g.write(dst, value)
		}
		2 {
			bits := g.width()
			value := g.operand(bits)
			addr := g.address_value()
			g.emit(Inst{ op: .store, bits: bits, a: addr, b: value })
		}
		3 { g.alu() }
		4 {
			bits := g.width()
			reg := g.gpr()
			a := g.read(reg, bits)
			if g.rng.chance(25) {
				b := if g.rng.chance(60) { a } else { g.operand(bits) }
				masked := g.binary(.band, a, b)
				g.flags_result(masked)
			} else {
				b := g.operand(bits)
				g.flags_sub(a, b)
			}
		}
		5 {
			cond := g.condition()
			dst := g.gpr()
			if g.rng.chance(50) {
				value := g.unary(.zext, 8, cond)
				g.write(dst, value)
			} else {
				bits := g.choose([32, 64])
				old := g.read(dst, bits)
				new := g.operand(bits)
				chosen := g.emit(Inst{ op: .select, bits: bits, a: cond, b: new, c: old })
				g.write(dst, chosen)
			}
		}
		6 {
			base_reg := g.gpr()
			base := g.read(base_reg, 64)
			index_reg := if g.rng.chance(40) { base_reg } else { g.gpr() }
			index := g.read(index_reg, 64)
			scale := g.number(8, u64(g.rng.below(4)))
			scaled := g.binary(.shl, index, scale)
			mut value := g.binary(.add, base, scaled)
			if g.rng.chance(50) {
				disp := g.immediate(64)
				value = g.binary(.add, value, disp)
			}
			dst := g.gpr()
			g.write(dst, value)
		}
		7 {
			from := g.choose([8, 16, 32])
			to := if from == 32 { 64 } else { g.choose([32, 64]) }
			src := g.gpr()
			narrow := g.read(src, from)
			value := g.unary(if g.rng.chance(50) { Op.zext } else { Op.sext }, to, narrow)
			dst := g.gpr()
			g.write(dst, value)
		}
		8 { g.shift() }
		9 {
			sp := g.read(4, 64)
			eight := g.number(64, 8)
			if g.rng.chance(50) {
				lower := g.binary(.sub, sp, eight)
				g.write(4, lower)
				reg := g.gpr()
				value := g.read(reg, 64)
				addr := g.read(4, 64)
				g.emit(Inst{ op: .store, bits: 64, a: addr, b: value })
			} else {
				value := g.unary(.load, 64, sp)
				reg := g.gpr()
				g.write(reg, value)
				again := g.read(4, 64)
				higher := g.binary(.add, again, eight)
				g.write(4, higher)
			}
		}
		10 { g.call() }
		11 { g.magic_division() }
		12 { g.wide_division() }
		13 { g.float_instruction() }
		14 { g.vector_instruction() }
		15 {
			bits := g.choose([32, 64])
			src := g.gpr()
			dst := g.gpr()
			value := g.read(src, bits)
			ops := [Op.clz, .ctz, .popcount, .bswap, .bit_not, .neg]
			op := ops[g.rng.below(ops.len)]
			result := g.unary(op, bits, value)
			g.write(dst, result)
			if op == .neg && g.rng.chance(50) {
				zero := g.number(bits, 0)
				g.flags_sub(zero, value)
			}
		}
		16 {
			bits := g.choose([32, 64])
			src := g.gpr()
			dst := g.gpr()
			a := g.read(src, bits)
			b := g.operand(bits)
			ops := [Op.mul, .mul, .mul_hi_u, .mul_hi_s]
			result := g.binary(ops[g.rng.below(ops.len)], a, b)
			g.write(dst, result)
		}
		17 { g.unknown_effect() }
		18 { g.undefined_value() }
		19 { g.plain_division() }
		20 { g.carry_chain() }
		21 { g.division_pair() }
		else {
			src := g.gpr()
			dst := g.gpr()
			root := g.read(src, 64)
			high := g.emit(Inst{ op: .extract, bits: 8, a: root, imm: 8 })
			value := if g.rng.chance(50) {
				other := g.operand(8)
				g.binary(.add, high, other)
			} else {
				high
			}
			if g.rng.chance(50) {
				old := g.read(dst, 64)
				merged := g.emit(Inst{ op: .insert, bits: 64, a: old, b: value, imm: 8 })
				g.write(dst, merged)
			} else {
				g.write(dst, value)
			}
		}
	}
}

fn (mut g FunctionGenerator) alu() {
	bits := g.width()
	dst := g.gpr()
	a := g.read(dst, bits)
	b := if g.rng.chance(8) { a } else { g.operand(bits) }
	ops := [Op.add, .add, .sub, .sub, .band, .bor, .bxor, .bxor]
	op := ops[g.rng.below(ops.len)]
	result := g.binary(op, a, b)
	g.write(dst, result)
	if !g.rng.chance(40) { return }
	if op == .sub {
		g.flags_sub(a, b)
	} else if op == .add {
		zero := g.number(bits, 0)
		zf := g.binary(.eq, result, zero)
		g.write(19, zf)
		carry := g.number(1, 0)
		cf := g.emit(Inst{ op: .add_carry, bits: 1, a: a, b: b, c: carry })
		of := g.emit(Inst{ op: .add_overflow, bits: 1, a: a, b: b, c: carry })
		g.write(16, cf)
		g.write(21, of)
	} else {
		g.flags_result(result)
	}
}

fn (mut g FunctionGenerator) shift() {
	bits := g.choose([32, 64])
	dst := g.gpr()
	value := g.read(dst, bits)
	ops := [Op.shl, .lshr, .ashr, .rol, .ror]
	op := ops[g.rng.below(ops.len)]
	count := if g.rng.chance(70) {
		g.number(8, u64(g.rng.below(bits + 2)))
	} else {
		reg := g.gpr()
		raw := g.read(reg, 8)
		mask := g.number(8, u64(bits - 1))
		g.binary(.band, raw, mask)
	}
	result := g.binary(op, value, count)
	g.write(dst, result)
	if g.rng.chance(20) { g.flags_result(result) }
}

fn (mut g FunctionGenerator) call() {
	direct := g.rng.chance(75)
	address := u64(0x500000 + g.rng.below(64) * 0x40)
	indirect := if direct {
		-1
	} else {
		reg := g.gpr()
		g.read(reg, 64)
	}
	no_return := g.shape == .stress && g.rng.chance(6)
	mut writes := [0, 70]
	mut clobbers := []int{}
	volatile_roots := caller_saved_registers(g.f.abi)
	roll := g.rng.below(10)
	if roll < 2 {
		writes.clear()
		for reg in volatile_roots {
			which := g.rng.below(3)
			if which == 0 {
				writes << reg
			} else if which == 1 {
				clobbers << reg
			}
		}
	} else if roll == 2 {
		writes = volatile_roots.clone()
	} else {
		for reg in volatile_roots { if reg !in writes { clobbers << reg } }
	}
	mut args := []int{}
	roots := candidate_argument_registers(g.f.abi)
	for reg in roots { args << g.read(reg, 64) }
	memory := if g.rng.chance(15) { g.rng.below(2) } else { 2 }
	site := g.f.add_call(CallSite{
		target:        if direct { address } else { u64(0) }
		indirect:      indirect
		args:          args
		arg_regs:      roots
		writes:        writes
		clobbers:      clobbers
		effects_known: true
		no_return:     no_return
		reads_memory:  memory > 0
		writes_memory: memory == 2
	})
	g.emit(Inst{ op: .call, bits: 64, imm: u64(site) })
	if no_return { g.f.set_term(g.block, Term{ kind: .unreachable }) }
}

fn (mut g FunctionGenerator) unknown_effect() {
	mut reads := []int{}
	mut writes := []int{}
	for _ in 0 .. g.rng.below(4) {
		reg := g.gpr()
		if reg !in reads { reads << reg }
	}
	for _ in 0 .. g.rng.below(4) {
		reg := if g.rng.chance(30) { g.choose([16, 19, 20, 21]) } else { g.gpr() }
		if reg !in writes { writes << reg }
	}
	memory := g.rng.below(3)
	site := g.f.add_effect(EffectSite{ name: if g.rng.chance(50) { 'unlifted' } else { 'syscall' }, reads: reads, writes: writes, reads_memory: memory > 0, writes_memory: memory == 2 })
	g.emit(Inst{ op: .unknown, bits: 0, imm: u64(site) })
}

fn (mut g FunctionGenerator) undefined_value() {
	if g.rng.chance(20) {
		reg := g.gpr()
		value := g.emit(Inst{ op: .undef, bits: 64, reg: reg, undef_kind: .clobber })
		dst := if g.rng.chance(80) { reg } else { g.gpr() }
		g.write(dst, value)
	} else if g.rng.chance(50) {
		value := g.emit(Inst{ op: .undef, bits: 1 })
		reg := g.choose([16, 19, 20, 21])
		g.write(reg, value)
	} else {
		value := g.emit(Inst{ op: .undef, bits: 64 })
		reg := g.gpr()
		g.write(reg, value)
	}
}

fn (mut g FunctionGenerator) carry_chain() {
	lo_reg := g.gpr()
	hi_reg := g.gpr()
	a := g.read(lo_reg, 64)
	b := g.operand(64)
	add := g.rng.chance(50)
	no_carry := g.number(1, 0)
	low := g.binary(if add { Op.add } else { Op.sub }, a, b)
	carry := g.emit(Inst{ op: if add { Op.add_carry } else { Op.sub_borrow }, bits: 1, a: a, b: b, c: no_carry })
	g.write(lo_reg, low)
	g.write(16, carry)
	g.next_address()
	c := g.read(hi_reg, 64)
	d := g.operand(64)
	carry_in := g.read(16, 1)
	wide_carry := g.unary(.zext, 64, carry_in)
	partial := g.binary(if add { Op.add } else { Op.sub }, c, d)
	high := g.binary(if add { Op.add } else { Op.sub }, partial, wide_carry)
	carry_out := g.emit(Inst{ op: if add { Op.add_carry } else { Op.sub_borrow }, bits: 1, a: c, b: d, c: carry_in })
	g.write(hi_reg, high)
	g.write(16, carry_out)
}

fn (mut g FunctionGenerator) switch_term(selector int, targets &[]int, default_target int) {
	for index, target in *targets {
		number := g.number(g.f.insts[selector].bits, u64(index))
		cond := g.binary(.eq, selector, number)
		next := if index + 1 == targets.len {
			default_target
		} else {
			g.f.add_block(synthetic_address(&g.f))
		}
		g.f.set_term(g.block, Term{ kind: .branch, cond: cond, target: target, other: next })
		if index + 1 < targets.len { g.block = next }
	}
}

fn (mut g FunctionGenerator) planned_terminator(plan &GeneratePlan) {
	match plan.kind {
		1 { g.f.set_term(g.block, Term{ kind: .jump, target: plan.target }) }
		2 {
			cond := g.condition()
			g.f.set_term(g.block, Term{ kind: .branch, cond: cond, target: plan.target, other: plan.other })
		}
		3 {
			reg := g.gpr()
			selector := g.read(reg, 32)
			g.switch_term(selector, &plan.targets, plan.target)
		}
		else { g.exit_term() }
	}
}

fn (mut g FunctionGenerator) random_target(count int, index int) int {
	return if index + 1 < count && !g.rng.chance(18) {
		index + 1 + g.rng.below(if count - index - 1 < 6 { count - index - 1 } else { 6 })
	} else {
		g.rng.below(count)
	}
}

fn (mut g FunctionGenerator) random_terminator(count int, index int) {
	next := (index + 1) % count
	roll := g.rng.below(100)
	if index + 1 == count || roll >= 88 {
		g.exit_term()
		return
	}
	if roll < 28 {
		g.f.set_term(g.block, Term{ kind: .jump, target: next })
	} else if roll < 40 {
		target := g.random_target(count, index)
		g.f.set_term(g.block, Term{ kind: .jump, target: target })
	} else if roll < 82 {
		cond := g.condition()
		taken := g.random_target(count, index)
		other := if g.rng.chance(4) { taken } else { next }
		g.f.set_term(g.block, Term{ kind: .branch, cond: cond, target: taken, other: other })
	} else {
		reg := g.gpr()
		selector := g.read(reg, 32)
		mut targets := []int{}
		for _ in 0 .. 1 + g.rng.below(5) { targets << g.random_target(count, index) }
		g.switch_term(selector, &targets, next)
	}
}

fn (mut g FunctionGenerator) exit_term() {
	roll := g.rng.below(if g.shape == .lifted { 80 } else { 100 })
	if roll < 80 {
		sp := g.read(4, 64)
		size := g.number(64, 8)
		after := g.binary(.add, sp, size)
		g.write(4, after)
		result := g.read(0, 64)
		g.f.set_term(g.block, Term{ kind: .ret, value: result })
	} else if roll < 90 {
		target := u64(0x600000 + g.rng.below(16) * 0x100)
		g.f.set_term(g.block, Term{ kind: .tail_call, target_address: target })
	} else if roll < 95 {
		reg := g.gpr()
		target := g.read(reg, 64)
		g.f.set_term(g.block, Term{ kind: .indirect_jump, value: target })
	} else {
		g.f.set_term(g.block, Term{
			kind: if g.rng.chance(50) {
				TermKind.invalid
			} else {
				TermKind.trap
			}
		})
	}
}
