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
	prepared := s.prepare(indices) or {
		mut failed := []Outcome{}
		for index in *indices { failed << Outcome{ index: index, error: err.msg() } }
		return failed
	}
	return s.decompile_many_prepared(indices, jobs, &prepared, true)
}

fn (s &Session) decompile_many_prepared(indices &[]int, jobs int, prepared &Prepared, headers bool) []Outcome {
	return parallel.amap(*indices, fn [s, prepared, headers] (index int) Outcome {
		result := s.decompile_prepared(index, prepared, headers) or { return Outcome{ index: index, error: err.msg() } }
		return Outcome{ index: index, result: result }
	}, workers: jobs)
}
