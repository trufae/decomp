// SPDX-License-Identifier: MIT
module ir

import math
import math.bits as fbits

pub fn eval_float_fma(width int, a u64, b u64, c u64) !u64 {
	if width == 32 {
		x := fbits.f32_from_bits(u32(a))
		y := fbits.f32_from_bits(u32(b))
		z := fbits.f32_from_bits(u32(c))
		return u64(fbits.f32_bits(float_fma32(x, y, z)))
	}
	if width == 64 {
		return fbits.f64_bits(math.fma(fbits.f64_from_bits(a), fbits.f64_from_bits(b), fbits.f64_from_bits(c)))
	}
	return error('fused arithmetic requires 32-bit or 64-bit operands')
}

pub fn eval_float_round(width int, a u64, mode int) !u64 {
	if width !in [32, 64] || mode !in [0, 1, 2, 3] {
		return error('unsupported floating rounding mode or width')
	}
	exponent := if width == 32 { u64(0x7f800000) } else { u64(0x7ff0000000000000) }
	fraction := if width == 32 { u64(0x007fffff) } else { u64(0x000fffffffffffff) }
	// Preserve the payload and sign; ROUND quiets a signalling NaN under P2.
	if a & exponent == exponent {
		if a & fraction == 0 { return a & width_mask(width) }
		return (a | (if width == 32 { u64(0x00400000) } else { u64(0x0008000000000000) })) & width_mask(width)
	}
	x := if width == 32 { f64(fbits.f32_from_bits(u32(a))) } else { fbits.f64_from_bits(a) }
	rounded := match mode {
		0 { math.round_to_even(x) }
		1 { math.floor(x) }
		2 { math.ceil(x) }
		else { math.trunc(x) }
	}
	return if width == 32 { u64(fbits.f32_bits(f32(rounded))) } else { fbits.f64_bits(rounded) }
}

// Floating operations consume and produce raw IEEE-754 bits. As in fast-decomp,
// these semantics assume the ABI's default round-to-nearest environment with
// masked exceptions and no DAZ/FTZ. NaN payloads depend on the host; the optimizer
// deliberately leaves floating operations unfurled for the emitted model.
pub fn eval_float(op Op, width int, a u64, b u64) !u64 {
	if width == 32 {
		x := fbits.f32_from_bits(u32(a))
		y := fbits.f32_from_bits(u32(b))
		return match op {
			.fadd { u64(fbits.f32_bits(x + y)) }
			.fsub { u64(fbits.f32_bits(x - y)) }
			.fmul { u64(fbits.f32_bits(x * y)) }
			.fdiv { u64(fbits.f32_bits(x / y)) }
			.fsqrt { u64(fbits.f32_bits(math.sqrtf(x))) }
			.feq { truth(x == y) }
			.flt { truth(x < y) }
			.fle { truth(x <= y) }
			.funordered { truth(x != x || y != y) }
			else { return error('not a floating operation') }
		}
	}
	if width == 64 {
		x := fbits.f64_from_bits(a)
		y := fbits.f64_from_bits(b)
		return match op {
			.fadd { fbits.f64_bits(x + y) }
			.fsub { fbits.f64_bits(x - y) }
			.fmul { fbits.f64_bits(x * y) }
			.fdiv { fbits.f64_bits(x / y) }
			.fsqrt { fbits.f64_bits(math.sqrt(x)) }
			.feq { truth(x == y) }
			.flt { truth(x < y) }
			.fle { truth(x <= y) }
			.funordered { truth(x != x || y != y) }
			else { return error('not a floating operation') }
		}
	}
	return error('floating operations require 32-bit or 64-bit operands')
}

pub fn eval_float_convert(op Op, result_width int, a u64, input_width int) !u64 {
	if input_width !in [32, 64] || result_width !in [32, 64] {
		return error('unsupported conversion width')
	}
	if op == .sitofp {
		x := sign_extend(a, input_width)
		return if result_width == 32 { u64(fbits.f32_bits(f32(x))) } else { fbits.f64_bits(f64(x)) }
	}
	x := if input_width == 32 { f64(fbits.f32_from_bits(u32(a))) } else { fbits.f64_from_bits(a) }
	if op == .fconvert {
		return if result_width == 32 { u64(fbits.f32_bits(f32(x))) } else { fbits.f64_bits(x) }
	}
	if op !in [.fptosi_trunc, .fptosi_round] { return error('not a floating conversion') }
	indefinite := u64(1) << (result_width - 1)
	if math.is_nan(x) || math.is_inf(x, 0) { return indefinite }
	rounded := if op == .fptosi_trunc { math.trunc(x) } else { math.round_to_even(x) }
	limit := if result_width == 32 { f64(2147483648.0) } else { f64(9223372036854775808.0) }
	if rounded < -limit || rounded >= limit { return indefinite }
	return u64(i64(rounded)) & width_mask(result_width)
}
