// SPDX-License-Identifier: MIT
module ir

#include <math.h>

fn C.fmaf(x f32, y f32, z f32) f32

fn float_fma32(x f32, y f32, z f32) f32 {
	// f64 FMA followed by a cast can double-round; use the float-width operation.
	return C.fmaf(x, y, z)
}
