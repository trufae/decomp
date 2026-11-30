// Source order is the upstream fd-libdata priority order.
module libdata

// builtin decodes the shipped interface tables once for the selected ABI.
pub fn builtin(abi Abi) !Catalogue {
	sources := [
		Source{ name: 'data/open-decomp/abi-typedefs.txt', text: $embed_file('data/open-decomp/abi-typedefs.txt').to_string() },
		Source{ name: 'data/glibc/glibc.txt', text: $embed_file('data/glibc/glibc.txt').to_string() },
		Source{ name: 'data/open-decomp/glibc.txt', text: $embed_file('data/open-decomp/glibc.txt').to_string() },
		Source{ name: 'data/open-decomp/c-extras.txt', text: $embed_file('data/open-decomp/c-extras.txt').to_string() },
		Source{ name: 'data/open-decomp/c.txt', text: $embed_file('data/open-decomp/c.txt').to_string() },
		Source{ name: 'data/open-decomp/posix.txt', text: $embed_file('data/open-decomp/posix.txt').to_string() },
		Source{ name: 'data/open-decomp/darwin.txt', text: $embed_file('data/open-decomp/darwin.txt').to_string() },
		Source{ name: 'data/open-decomp/corefoundation.txt', text: $embed_file('data/open-decomp/corefoundation.txt').to_string() },
		Source{ name: 'data/mingw/crt.txt', text: $embed_file('data/mingw/crt.txt').to_string() },
		Source{ name: 'data/mingw/api.txt', text: $embed_file('data/mingw/api.txt').to_string() },
		Source{ name: 'data/mingw/api-winhttp.txt', text: $embed_file('data/mingw/api-winhttp.txt').to_string() },
		Source{ name: 'data/mingw/dlls.txt', text: $embed_file('data/mingw/dlls.txt').to_string() },
		Source{ name: 'data/open-decomp/cxx.txt', text: $embed_file('data/open-decomp/cxx.txt').to_string() },
		Source{ name: 'data/open-decomp/curated.txt', text: $embed_file('data/open-decomp/curated.txt').to_string() },
		Source{ name: 'data/open-decomp/types-sysv-amd64.txt', text: $embed_file('data/open-decomp/types-sysv-amd64.txt').to_string() },
		Source{ name: 'data/open-decomp/types-darwin-arm64.txt', text: $embed_file('data/open-decomp/types-darwin-arm64.txt').to_string() },
		Source{ name: 'data/open-decomp/types-win64.txt', text: $embed_file('data/open-decomp/types-win64.txt').to_string() },
		Source{ name: 'data/open-decomp/constants.txt', text: $embed_file('data/open-decomp/constants.txt').to_string() },
		Source{ name: 'data/open-decomp/fp-env-writers.txt', text: $embed_file('data/open-decomp/fp-env-writers.txt').to_string() },
		Source{ name: 'data/noreturn.txt', text: $embed_file('data/noreturn.txt').to_string() },
	]
	return from_sources(abi, &sources)
}
