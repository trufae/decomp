// This file must fail under -ownership. tests/run.py checks the diagnostic.
module main

struct Payload {
	bytes []u8
}

fn consume(payload Payload) int {
	return payload.bytes.len
}

fn main() {
	owned := Payload{ bytes: [u8(1), 2, 3] }
	println(consume(owned))
	println(owned.bytes.len)
}
