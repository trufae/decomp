// Native V translation of rustc-demangle 0.1.28 (MIT), Alex Crichton and contributors.
// See thirdparty/licenses/rustc-demangle-MIT.txt.
module metadata

fn (mut p RustPrinter) typ() ! {
	if p.eat(`w`) { p.push('#[rustc_splat] ')! }
	tag := p.next()!
	if basic := rust_basic_type(tag) {
		p.push(basic)!
		return
	}
	p.enter()!
	defer { p.depth-- }
	match tag {
		`R`, `Q` {
			p.push('&')!
			if p.eat(`L`) {
				index := p.integer62()!
				if index != 0 {
					p.lifetime(index)!
					p.push(' ')!
				}
			}
			if tag == `Q` { p.push('mut ')! }
			p.typ()!
		}
		`P`, `O` {
			p.push(if tag == `P` { '*const ' } else { '*mut ' })!
			p.typ()!
		}
		`A`, `S` {
			p.push('[')!
			p.typ()!
			if tag == `A` {
				p.push('; ')!
				p.constant(true)!
			}
			p.push(']')!
		}
		`T` {
			p.push('(')!
			mut count := 0
			for !p.eat(`E`) {
				if count > 0 { p.push(', ')! }
				p.typ()!
				count++
			}
			if count == 1 { p.push(',')! }
			p.push(')')!
		}
		`F` {
			bound := p.binder()!
			defer { p.lifetimes -= bound }
			uns := p.eat(`U`)
			mut abi := ''
			if p.eat(`K`) {
				abi = if p.eat(`C`) { 'C' } else { p.ident()! }
				if abi.len == 0 { return error('missing Rust ABI') }
			}
			if uns { p.push('unsafe ')! }
			if abi.len > 0 { p.push('extern "' + abi.replace('_', '-') + '" ')! }
			p.push('fn(')!
			mut count := 0
			for !p.eat(`E`) {
				if count > 0 { p.push(', ')! }
				p.typ()!
				count++
			}
			p.push(')')!
			if !p.eat(`u`) {
				p.push(' -> ')!
				p.typ()!
			}
		}
		`D` {
			p.push('dyn ')!
			bound := p.binder()!
			mut count := 0
			for !p.eat(`E`) {
				if count > 0 { p.push(' + ')! }
				p.dynamic_trait() or {
					p.lifetimes -= bound
					return err
				}
				count++
			}
			p.lifetimes -= bound
			p.expect(`L`)!
			index := p.integer62()!
			if index != 0 {
				p.push(' + ')!
				p.lifetime(index)!
			}
		}
		`B` {
			target := p.backref()!
			if !p.skip {
				saved := p.pos
				p.pos = target
				p.typ() or {
					p.pos = saved
					return err
				}
				p.pos = saved
			}
		}
		`W` {
			p.typ()!
			p.push(' is ')!
			p.pattern()!
		}
		else {
			p.pos--
			p.path(false)!
		}
	}
}

fn (mut p RustPrinter) open_generics() !bool {
	p.enter()!
	defer { p.depth-- }
	if p.eat(`B`) {
		target := p.backref()!
		if p.skip { return false }
		saved := p.pos
		p.pos = target
		open := p.open_generics() or {
			p.pos = saved
			return err
		}
		p.pos = saved
		return open
	}
	if p.eat(`I`) {
		p.path(false)!
		p.push('<')!
		mut count := 0
		for !p.eat(`E`) {
			if count > 0 { p.push(', ')! }
			p.generic_arg()!
			count++
		}
		return true
	}
	p.path(false)!
	return false
}

fn (mut p RustPrinter) dynamic_trait() ! {
	mut open := p.open_generics()!
	for p.eat(`p`) {
		if !open {
			p.push('<')!
			open = true
		} else {
			p.push(', ')!
		}
		name := p.ident()!
		p.push(name)!
		p.push(' = ')!
		if p.eat(`K`) { p.constant(false)! } else { p.typ()! }
	}
	if open { p.push('>')! }
}

fn (mut p RustPrinter) pattern() ! {
	p.enter()!
	defer { p.depth-- }
	tag := p.next()!
	match tag {
		`R` {
			p.constant(false)!
			p.push('..=')!
			p.constant(false)!
		}
		`O` {
			p.pattern()!
			for !p.eat(`E`) {
				p.push(' | ')!
				p.pattern()!
			}
		}
		`N` { p.push('!null')! }
		else { return error('invalid Rust pattern') }
	}
}
