// The original fd-libid signature files; provenance and notices are in ../libdata/NOTICE.md.
module libid

pub struct ShippedInfo {
pub:
	name   string
	family string
}

// -d no_msvc_signatures omits the derived Microsoft signatures from the executable.
pub fn shipped_info() []ShippedInfo {
	$if no_msvc_signatures ? {
		return []ShippedInfo{}
	}
	return [ShippedInfo{ name: 'msvc-ucrt-19.13.26213', family: 'msvc' },
		ShippedInfo{ name: 'msvc-ucrt-19.30.30795', family: 'msvc' },
		ShippedInfo{ name: 'msvc-ucrt-19.38.33145', family: 'msvc' },
		ShippedInfo{ name: 'msvc-vc-14.29', family: 'msvc' },
		ShippedInfo{ name: 'msvc-vc-14.38', family: 'msvc' },
		ShippedInfo{ name: 'msvc-vc-14.44', family: 'msvc' },
		ShippedInfo{ name: 'msvc-vc-14.50', family: 'msvc' }]
}

pub fn shipped_bytes(index int) ![]u8 {
	$if no_msvc_signatures ? {
		return error('this build omits the Microsoft signature data')
	} $else {
		return match index {
			0 { $embed_file('data/msvc/msvc-ucrt-19.13.26213.libsig').to_bytes() }
			1 { $embed_file('data/msvc/msvc-ucrt-19.30.30795.libsig').to_bytes() }
			2 { $embed_file('data/msvc/msvc-ucrt-19.38.33145.libsig').to_bytes() }
			3 { $embed_file('data/msvc/msvc-vc-14.29.libsig').to_bytes() }
			4 { $embed_file('data/msvc/msvc-vc-14.38.libsig').to_bytes() }
			5 { $embed_file('data/msvc/msvc-vc-14.44.libsig').to_bytes() }
			6 { $embed_file('data/msvc/msvc-vc-14.50.libsig').to_bytes() }
			else { return error('invalid shipped signature index') }
		}
	}
}

pub fn shipped_file(index int) !SigFile {
	bytes := shipped_bytes(index)!
	return parse(&bytes)
}
