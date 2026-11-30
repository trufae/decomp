// Copyright (c) 2026 Dimitri Fourny and contributors.
// SPDX-License-Identifier: MIT
module analysis

fn type_compare_signed(a i64, b i64) int {
	return if a < b {
		-1
	} else if a > b {
		1
	} else {
		0
	}
}

fn type_compare_unsigned(a u64, b u64) int {
	return if a < b {
		-1
	} else if a > b {
		1
	} else {
		0
	}
}

fn type_field_key_compare(a &TypeFieldKey, b &TypeFieldKey) int {
	if a.base != b.base { return type_compare_signed(a.base, b.base) }
	if a.offset != b.offset { return type_compare_signed(a.offset, b.offset) }
	return type_compare_signed(a.value, b.value)
}

fn type_array_compare(a &ArrayAccess, b &ArrayAccess) int {
	if a.offset != b.offset { return type_compare_signed(a.offset, b.offset) }
	if a.stride != b.stride { return type_compare_unsigned(a.stride, b.stride) }
	return type_compare_signed(a.bits, b.bits)
}

fn type_access_compare(a &TypeAccess, b &TypeAccess) int {
	if a.root != b.root { return type_compare_signed(a.root, b.root) }
	if (a.stride == 0) != (b.stride == 0) { return if a.stride == 0 { -1 } else { 1 } }
	if a.offset != b.offset { return type_compare_signed(a.offset, b.offset) }
	if a.bits != b.bits { return type_compare_signed(a.bits, b.bits) }
	if a.write != b.write { return if a.write { 1 } else { -1 } }
	return type_compare_signed(a.value, b.value)
}

fn type_tagged_compare(a &TaggedValue, b &TaggedValue) int {
	if a.value != b.value { return type_compare_signed(a.value, b.value) }
	return type_compare_unsigned(a.tag, b.tag)
}

fn type_classed_compare(a &ClassedValue, b &ClassedValue) int {
	if a.value != b.value { return type_compare_signed(a.value, b.value) }
	return type_compare_signed(a.class_id, b.class_id)
}

fn type_step_compare(a &TypeStep, b &TypeStep) int {
	if a.root != b.root { return type_compare_signed(a.root, b.root) }
	return type_compare_unsigned(a.step, b.step)
}

fn type_merge_compare(a &TypeMerge, b &TypeMerge) int {
	if a.first != b.first { return type_compare_unsigned(a.first, b.first) }
	return type_compare_unsigned(a.second, b.second)
}

fn type_link_compare(a &TypeLink, b &TypeLink) int {
	if a.tag != b.tag { return type_compare_unsigned(a.tag, b.tag) }
	if a.callee != b.callee { return type_compare_unsigned(a.callee, b.callee) }
	return type_compare_signed(a.slot, b.slot)
}

fn type_pass_compare(a &ObjectPass, b &ObjectPass) int {
	if a.key.kind != b.key.kind { return type_compare_signed(int(a.key.kind), int(b.key.kind)) }
	if a.key.tag != b.key.tag { return type_compare_unsigned(a.key.tag, b.key.tag) }
	if a.key.offset != b.key.offset { return type_compare_signed(a.key.offset, b.key.offset) }
	if a.key.address != b.key.address { return type_compare_unsigned(a.key.address, b.key.address) }
	return type_compare_unsigned(a.callee, b.callee)
}

fn type_frame_object_compare(a &FrameObject, b &FrameObject) int {
	if a.offset != b.offset { return type_compare_signed(a.offset, b.offset) }
	return type_compare_signed(a.class_id, b.class_id)
}

fn type_fact_compare(a &FlowFact, b &FlowFact) int {
	if a.value != b.value { return type_compare_signed(a.value, b.value) }
	if a.kind != b.kind { return type_compare_signed(int(a.kind), int(b.kind)) }
	if a.object != b.object { return type_compare_signed(a.object, b.object) }
	if a.offset != b.offset { return type_compare_signed(a.offset, b.offset) }
	if a.slot != b.slot { return type_compare_signed(a.slot, b.slot) }
	if a.argument != b.argument { return type_compare_signed(a.argument, b.argument) }
	if a.callee != b.callee { return type_compare_unsigned(a.callee, b.callee) }
	if a.address != b.address { return type_compare_unsigned(a.address, b.address) }
	if a.constant != b.constant { return type_compare_unsigned(a.constant, b.constant) }
	if a.class_id != b.class_id { return type_compare_signed(a.class_id, b.class_id) }
	if a.reason != b.reason { return type_compare_signed(a.reason, b.reason) }
	return if a.writes == b.writes {
		0
	} else if a.writes {
		1
	} else {
		-1
	}
}
