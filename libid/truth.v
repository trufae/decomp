// Precision, recall, and evidence accounting from fd-libid/truth.rs.
module libid

import discover
import metadata
import strings

pub enum TruthClass {
	crt
	cxx
	third_party
	own_std
	own_code
}

pub fn (class TruthClass) name() string {
	return match class {
		.crt { 'crt' }
		.cxx { 'cxx' }
		.third_party { 'third-party' }
		.own_std { 'own std' }
		.own_code { 'own' }
	}
}

pub struct TruthFunction implements IClone {
pub:
	names []string
	class TruthClass
	known bool
}

pub struct Truth {
pub mut:
	functions []TruthFunction
}

pub fn is_std_name(name &string) bool {
	decoded := metadata.demangle(name)
	short := decoded.short.trim_left("`'")
	for prefix in ['std::', 'stdext::', 'Concurrency::', 'concurrency::', '__std_', '__crt_', '_Init_',
		'__acrt_', '__vcrt_', '__scrt_', '`std::'] {
		if short.starts_with(prefix) || decoded.short.starts_with(prefix) { return true }
	}
	return false
}

pub fn new_truth(program &discover.Program, names &[]NameSet, modules &DebugModules) Truth {
	mut out := Truth{}
	truth_into(program, names, modules, mut out)
	return out
}

fn truth_into(program &discover.Program, names &[]NameSet, modules &DebugModules, mut out Truth) {
	mut by_address := map[u64]int{}
	for i in 0 .. names.len { by_address[(*names)[i].address] = i }
	for function in program.functions {
		if function.import_thunk || function.address !in by_address {
			out.functions << TruthFunction{}
			continue
		}
		index := modules.module_at(function.address) or {
			out.functions << TruthFunction{}
			continue
		}
		class := module_class(&modules.modules[index])
		set := &(*names)[by_address[function.address]]
		if class in [.import_module, .linker] || set.names.len == 0 {
			out.functions << TruthFunction{}
			continue
		}
		truth_class := match class {
			.crt { TruthClass.crt }
			.cxx { TruthClass.cxx }
			.other_library { TruthClass.third_party }
			else {
				if is_std_name(&set.names[0]) { TruthClass.own_std } else { TruthClass.own_code }
			}
		}
		out.functions << TruthFunction{ names: set.names.clone(), class: truth_class, known: true }
	}
}

pub struct Counts {
pub mut:
	functions         u32
	bytes             u64
	right             u32
	wrong             u32
	right_bytes       u64
	spelling          u32
	signature         u32
	ambiguous_with    u32
	ambiguous_without u32
	unnamed           u32
}

pub struct Outcome {
pub mut:
	right u32
	wrong u32
}

pub struct WrongName {
pub:
	function int
	given    string
	truth    string
}

pub const info_buckets = [u32(0), 16, 20, 24, 32, 48, 64, 96, 128]!

pub struct Eval {
pub mut:
	by_class            [5]Counts
	named_without_truth u32
	wrong               []WrongName
	code_bytes          u64
	by_evidence         [3]Outcome
	by_info             [3][9]Outcome
}

pub fn (e &Eval) total() Counts {
	mut out := Counts{}
	for c in e.by_class {
		out.functions += c.functions
		out.bytes += c.bytes
		out.right += c.right
		out.wrong += c.wrong
		out.right_bytes += c.right_bytes
		out.spelling += c.spelling
		out.signature += c.signature
		out.ambiguous_with += c.ambiguous_with
		out.ambiguous_without += c.ambiguous_without
		out.unnamed += c.unnamed
	}
	return out
}

pub fn (e &Eval) precision() f64 {
	total := e.total()
	return if total.right + total.wrong == 0 {
		1.0
	} else {
		f64(total.right) / f64(total.right + total.wrong)
	}
}

fn count_row(name &string, c &Counts) string {
	recall := if c.functions == 0 { 0.0 } else { 100.0 * f64(c.right) / f64(c.functions) }
	return '${*name:-12} ${c.functions:9} ${c.bytes:9} ${c.right:8} ${c.wrong:6} ${c.ambiguous_with:7}/${c.ambiguous_without:-7} ${c.unnamed:8} ${recall:6.1f} %'
}

pub fn (e &Eval) table() string {
	mut out := strings.new_builder(1024)
	out.writeln('class        functions   bytes      right  wrong  cand(+truth/-)  unnamed  recall')
	classes := ['crt', 'cxx', 'third-party', 'own std', 'own']
	for i, name in classes { out.writeln(count_row(&name, &e.by_class[i])) }
	total := e.total()
	all := 'all'
	out.writeln(count_row(&all, &total))
	out.writeln('by evidence (right/wrong): code ${e.by_evidence[0].right}/${e.by_evidence[0].wrong}, calls ${e.by_evidence[1].right}/${e.by_evidence[1].wrong}, unchecked ${e.by_evidence[2].right}/${e.by_evidence[2].wrong}; of the right, ${total.spelling} by another spelling, ${total.signature} under another signature')
	share := if e.code_bytes == 0 {
		0.0
	} else {
		100.0 * f64(total.right_bytes) / f64(e.code_bytes)
	}
	out.writeln('precision ${100.0 * e.precision():.2f} % (${total.right} right of ${total.right + total.wrong} named); named code ${share:.2f} % of the functions bytes; ${e.named_without_truth} named without a PDB name')
	for i, name in ['code', 'calls', 'unchecked'] {
		out.write_string('${name:9} by bytes not masked:')
		for k, bound in info_buckets {
			out.write_string(' ${bound}+:${e.by_info[i][k].right}/${e.by_info[i][k].wrong}')
		}
		out.writeln('')
	}
	return out.str()
}

fn plain_c(name &string) bool {
	if name.starts_with('?') { return false }
	for i in 0 .. name.len {
		c := (*name)[i]
		if !c.is_alnum() && c != `_` { return false }
	}
	return true
}

pub fn same_function(a &string, b &string) bool {
	if plain_c(a) && plain_c(b) && a.replace('_', '').to_lower() == b.replace('_', '').to_lower() {
		return true
	}
	return (a.contains('__ptr64') || b.contains('__ptr64')) && a.replace(' __ptr64', '').replace(' ', '') == b.replace(' __ptr64', '').replace(' ', '')
}

fn same_qualified_name(a &string, b &string) bool {
	if !a.starts_with('?') || !b.starts_with('?') { return false }
	x := metadata.demangle(a)
	y := metadata.demangle(b)
	return x.scheme == 'msvc' && y.scheme == 'msvc' && x.short.len > 0 && x.short == y.short
}

pub fn code_size(function &discover.Function) u64 {
	mut size := u64(0)
	for block in function.blocks {
		if block.end_address >= block.address { size += block.end_address - block.address }
	}
	return size
}

pub fn evaluate(program &discover.Program, files &[]SigFile, matches &Matches, truth &Truth, sigs &ProgramSigs) Eval {
	mut out := Eval{}
	evaluate_into(program, files, matches, truth, sigs, mut out)
	return out
}

fn evaluate_into(program &discover.Program, files &[]SigFile, matches &Matches, truth &Truth, sigs &ProgramSigs, mut out Eval) {
	for id in 0 .. program.functions.len {
		if id >= truth.functions.len || !truth.functions[id].known {
			if _ := matches.named_function(id) { out.named_without_truth++ }
			continue
		}
		fact := &truth.functions[id]
		bytes := code_size(&program.functions[id])
		class := int(fact.class)
		out.code_bytes += bytes
		out.by_class[class].functions++
		out.by_class[class].bytes += bytes
		if named := matches.named_function(id) {
			if named.file < 0 || named.file >= files.len { continue }
			file := &(*files)[named.file]
			entry := file.entry(named.entry) or { continue }
			given := file.name(entry.name)
			evidence := int(named.evidence)
			info := if id < sigs.sigs.len { info_bytes(&sigs.sigs[id]) } else { u32(0) }
			mut bucket := 0
			for k, bound in info_buckets { if info >= bound { bucket = k } }
			mut kind := 0
			for name in fact.names {
				if name == given {
					kind = 1
					break
				}
			}
			if kind == 0 {
				for name in fact.names {
					if same_function(&name, &given) {
						kind = 2
						break
					}
				}
			}
			if kind == 0 {
				for name in fact.names {
					if same_qualified_name(&name, &given) {
						kind = 3
						break
					}
				}
			}
			if kind > 0 {
				out.by_class[class].right++
				out.by_class[class].right_bytes += bytes
				if kind == 2 { out.by_class[class].spelling++ }
				if kind == 3 { out.by_class[class].signature++ }
				out.by_evidence[evidence].right++
				out.by_info[evidence][bucket].right++
			} else {
				out.by_class[class].wrong++
				out.by_evidence[evidence].wrong++
				out.by_info[evidence][bucket].wrong++
				out.wrong << WrongName{
					function: id
					given:    given.clone()
					truth:    if fact.names.len > 0 {
						fact.names[0].clone()
					} else {
						''
					}
				}
			}
		} else if index := matches.candidate_list_index(id) {
			mut with_truth := false
			for candidate in matches.lists[index].names {
				if candidate.text in fact.names {
					with_truth = true
					break
				}
			}
			if with_truth {
				out.by_class[class].ambiguous_with++
			} else {
				out.by_class[class].ambiguous_without++
			}
		} else {
			out.by_class[class].unnamed++
		}
	}
}
