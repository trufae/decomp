// fd-classes/infer.rs Evaluation: visible hierarchy precision and evidence counts.
module metadata

pub struct ClassEvidenceCount {
pub mut:
	correct  u64
	inferred u64
}

pub struct ClassEvaluation {
pub mut:
	truth                u64
	truth_direct_visible u64
	visible              u64
	truth_all            u64
	inferred             u64
	correct              u64
	strict               u64
	ancestor             u64
	wrong                u64
	by_evidence          [5]ClassEvidenceCount
}

struct ClassVisibleEdge {
	derived int
	base    int
	offset  i64
}

struct ClassVisibleWork {
	class  int
	offset i64
	depth  int
}

pub fn (e ClassEvaluation) precision() f64 {
	return if e.inferred == 0 { 0.0 } else { f64(e.correct) / f64(e.inferred) }
}

pub fn (e ClassEvaluation) recall() f64 {
	return if e.visible == 0 { 0.0 } else { f64(e.correct) / f64(e.visible) }
}

// Compare models built from the same image; IDs of classes with tables are stable
// whether use_rtti is enabled or disabled.
pub fn compare_classes(truth &Index, inferred &Index) ClassEvaluation {
	mut e := ClassEvaluation{}
	n := if truth.classes.len < inferred.classes.len {
		truth.classes.len
	} else {
		inferred.classes.len
	}
	mut visible := []ClassVisibleEdge{}
	for c, ty in truth.classes {
		if ty.hierarchy != 'rtti' { continue }
		e.truth_all += u64(ty.bases.len)
		if ty.vtables.len == 0 || c >= n { continue }
		mut work := []ClassVisibleWork{}
		for b in ty.bases {
			if b.is_virtual || !b.offset_known || b.class < 0 { continue }
			e.truth++
			if truth.classes[b.class].vtables.len > 0 { e.truth_direct_visible++ }
			work << ClassVisibleWork{b.class, b.offset, 0}
		}
		for work.len > 0 {
			b := work.pop()
			if truth.classes[b.class].vtables.len > 0 {
				edge := ClassVisibleEdge{c, b.class, b.offset}
				if b.class < n && edge !in visible { visible << edge }
				continue
			}
			if b.depth >= 32 { continue }
			for g in truth.classes[b.class].bases {
				if g.is_virtual || !g.offset_known || g.class < 0 { continue }
				value := ClassValue{ kind: .constant, offset: b.offset }.plus(g.offset)
				if value.kind != .unknown {
					work << ClassVisibleWork{g.class, value.offset, b.depth + 1}
				}
			}
		}
	}
	e.visible = u64(visible.len)
	for c in 0 .. n {
		if truth.classes[c].hierarchy != 'rtti' { continue }
		for b in inferred.classes[c].bases {
			if b.status != 'likely' { continue }
			e.inferred++
			if !b.offset_known {
				e.wrong++
				continue
			}
			right := ClassVisibleEdge{c, b.class, b.offset} in visible
			if right {
				e.correct++
				for t in truth.classes[c].bases {
					if t.class == b.class && t.offset_known && t.offset == b.offset {
						e.strict++
						break
					}
				}
			} else if _ := truth.class_base_offset(c, b.class) {
				e.ancestor++
			} else {
				e.wrong++
			}
			for k in 0 .. 5 {
				if b.evidence & (u8(1) << k) != 0 {
					e.by_evidence[k].inferred++
					if right { e.by_evidence[k].correct++ }
				}
			}
		}
	}
	return e
}
