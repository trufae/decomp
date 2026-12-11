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

## radare2

Build the native core plugin against the installed radare2 headers and libraries.
The plugin embeds the V decompiler and reads the binary from radare2's open
I/O descriptor.

```sh
make radare2
make radare2-install
r2 -A ./program
```

In radare2, run `pd:vd @ main` or seek anywhere within a function and use one
of these commands:

| Command | Output |
| --- | --- |
| `pd:vd` | C-like pseudocode |
| `pd:vdj` | radare2 CodeMeta JSON with pseudocode byte ranges and instruction offsets |
| `pd:vdo` | Pseudocode with instruction offsets |
| `pd:vda` | Pseudocode alongside disassembly |
| `pd:vd*` | radare2 comment commands |
| `pd:vd?` | Plugin help |

Set `e cmd.pdc=pd:vd` to use Decomp through `pdc` and the visual decompiler
panel. The text views use radare2's palette according to `scr.color`. The
plugin supports x86-64 and ARM64 ELF, PE, and Mach-O files, including the
active slice of a universal binary, and flat raw inputs opened with the
matching 64-bit radare2 architecture. Each view shows the selected function
and uses radare2's known function entries as boundaries during discovery.
The plugin reuses analysis across seeks and refreshes it when the descriptor
bytes or function entries change. CodeMeta offsets follow radare2's current
virtual or physical address space. The plugin skips Decomp project files,
debug information and signature databases.

Run `make radare2-test` to verify the commands in radare2 without installing
the plugin.

## Documentation

- [CLI reference](docs/usage.txt)
- [Desktop and platform guide](docs/platform.md)
- [Supported instructions](SUPPORTED_INSTRUCTIONS.md)
- [Porting status](docs/PORTING.md) and [validation](docs/VALIDATION.md)

Decompilation is experimental; the output is pseudocode, not guaranteed recompilable C.

## License

[MIT](LICENSE). See [upstream attribution](docs/UPSTREAM.md), [Zydis](thirdparty/zydis/README.md) and [library data notices](libdata/NOTICE.md).
