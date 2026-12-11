# decomp

An experimental x86-64 and ARM64 decompiler written in [V](https://github.com/vlang/v), based on [fast-decomp](https://github.com/DimitriFourny/fast-decomp).

<img width="1432" height="954" alt="Decomp desktop workbench" src="https://github.com/user-attachments/assets/c899e02e-d1ed-469a-bb6d-23512b2415b8" />

## Features

- ELF, PE and Mach-O binaries
- C-like pseudocode, disassembly, control flow graphs and cross-references
- SSA, type recovery, DWARF and PDB support
- Desktop workbench, CLI, JSON and MCP interfaces

## Build

```sh
make
```

Requires V, a C compiler, PCRE2 and zlib. See [toolchain notes](docs/OWNERSHIP.md) for compiler compatibility.

## Usage

```sh
./bin/decomp decompile ./program --function main
./bin/decomp --help
```

For the desktop workbench, install [ui](https://github.com/vlang/ui#requirements), then run:

```sh
make ui
./bin/decomp-ui ./program
```

## Documentation

- [CLI reference](docs/usage.txt)
- [Desktop and platform guide](docs/platform.md)
- [Supported instructions](SUPPORTED_INSTRUCTIONS.md)
- [Porting status](docs/PORTING.md) and [validation](docs/VALIDATION.md)

Decompilation is experimental; the output is pseudocode, not guaranteed recompilable C.

## License

[MIT](LICENSE). See [upstream attribution](docs/UPSTREAM.md), [Zydis](thirdparty/zydis/README.md) and [library data notices](libdata/NOTICE.md).
