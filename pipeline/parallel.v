module pipeline

import arrays.parallel

pub struct Outcome {
pub:
	index  int
	result Result
	error  string
}

// The session is borrowed and immutable for the complete joined map. Each worker
// owns its function-local IR and output. amap preserves the input address order.
pub fn (s &Session) decompile_many(indices &[]int, jobs int) []Outcome {
	return parallel.amap(*indices, fn [s] (index int) Outcome {
		result := s.decompile(index) or { return Outcome{ index: index, error: err.msg() } }
		return Outcome{ index: index, result: result }
	}, workers: jobs)
}
