# decomp

An experimental V port of [fast-decomp](https://github.com/DimitriFourny/fast-decomp),
an x86-64 static decompiler. It loads an executable, discovers functions, lifts
instructions to a checked intermediate representation, and prints C-like
pseudocode. The implementation uses **V ownership mode** for its application
code, with owning aggregates, explicit borrows, and independent clones where
needed.

The upstream reference is commit
[`b64727aded1f6bcd60d866de425a349978522f7b`](https://github.com/DimitriFourny/fast-decomp/tree/b64727aded1f6bcd60d866de425a349978522f7b).
This port has its own IR and conservative output pipeline. Its current coverage
and the upstream features still to be ported are listed in
[PORTING.md](docs/PORTING.md). Upstream performance numbers and corpus results do
not describe this implementation.

## Build

Requirements: a recent V compiler with aggregate ownership support, a C compiler,
and Make. Tests additionally use Python 3, a C++ compiler, and `strip`. Linux
x86-64 is the tested host. The pinned compiler revision is
[`bcc7f9b287e07a8f2dbaaeed4b01c659445840a4`](https://github.com/vlang/v/commit/bcc7f9b287e07a8f2dbaaeed4b01c659445840a4).

```sh
git clone https://github.com/vlang/decomp
cd decomp
make V=/path/to/v/v
./bin/decomp --help
```

If V is on `PATH`, `make` is sufficient. The build uses
`v -ownership -prod -cc cc -o bin/decomp cmd/decomp`. The application rejects a
build that omits ownership mode. V's default garbage collector stays enabled;
the ownership checker also handles owned cleanup in application code. See
[OWNERSHIP.md](docs/OWNERSHIP.md) for the distinction and the concrete borrowing
boundaries.

The instruction decoder is the vendored MIT-licensed **Zydis 4.1.1** C library.
V implements the loaders, discovery, IR, lifting, analyses, metadata, project
handling, services, and emitter. Zydis supplies instruction lengths, operands,
register effects, and assembly text. Its adapter retains no V pointers. The
decoder builds locally; an installed decoder library or a Rust toolchain is not
required. [Dependency provenance](thirdparty/zydis/README.md) includes exact
revisions and regeneration instructions.

## Try it

```sh
mkdir -p build
cc -O2 -g tests/fixtures/project_fixture.c -o build/demo

./bin/decomp info build/demo
./bin/decomp functions build/demo --name list
./bin/decomp disasm build/demo --function list_sum
./bin/decomp ir build/demo --function list_sum --stage lifted
./bin/decomp decompile build/demo --function list_sum
./bin/decomp decompile build/demo --function list_weight --verify --json
./bin/decomp export build/demo --out build/demo-decomp --jobs 4
```

`--address 0x...` selects a function by its image virtual address. Addresses are
not file offsets and are not adjusted for a running process's ASLR slide. Names
can be original symbols, demangled names, generated C identifiers, or project
names. Ambiguous names require an address.

An export directory contains `functions/*.c`, `index.tsv`, `strings.tsv`, and
`fd_prelude.h`. `--single-file --out build/all.c` writes one combined file and
the helper prelude beside it. Output is deterministic across worker counts.
Export workers borrow one immutable session and own their function-local IR and
text; the writer emits results in address order in bounded batches.

## What is implemented

| Area | Current implementation |
| --- | --- |
| Images | Checked ELF64, PE64, and Mach-O/fat loading; sections/mappings, symbols, imports/exports, relocations, and function hints |
| Discovery | Entry points, symbols, unwind/function tables, direct calls, import stubs, conservative pointer/prologue seeds, and recursive CFG recovery |
| Switches | Absolute pointer and common signed relative jump-table patterns, with comparisons against the actual runtime target and an explicit unresolved fallback |
| Instructions | Integer arithmetic and flags, stack operations, bit manipulation, double-width division, and supported SSE/AVX moves, arithmetic, comparisons, shuffles, and conversions |
| IR | Owned arenas, scalar bitvectors/vector lanes, CFG and dominance verification, bounded interpretation, local propagation/folding, dead-value removal, and conservative stack forwarding |
| Output | Simple structured branches and loops, labels/gotos for remaining control flow, explicit loads/stores, calls, traps, and unknown effects |
| Names and classes | Itanium/MSVC/Rust name handling, Itanium/MSVC RTTI and class hierarchies, vtables, and conservative pointer-run evidence |
| Library interfaces | Preserved upstream declaration catalogues, library-aware lookup, imported prototypes, and conservative fixed-arity scalar argument selection |
| Projects | Binary identity checks, append-only function/global/line annotations, C declarations and layout, signature validation, retraction, and provenance-preserving compaction |
| Automation | Command-line JSON, a resident JSON-lines service with project edits/reload, and MCP read tools over stdio |

The precise instruction families and operand limitations are in
[SUPPORTED_INSTRUCTIONS.md](SUPPORTED_INSTRUCTIONS.md). The image reader can
inspect ARM64 Mach-O metadata; instruction discovery and decompilation are
x86-64 only.

## Reading the output

The text describes recovered machine operations. It is pseudocode, not the
original source or a promise that a translation unit recompiles. Integer values
retain their machine widths. Floating operations use bit patterns and helpers,
so a scalar floating result can appear as `uint64_t` rather than a guessed C
return type. Function signatures, incomplete argument lists, and uncertain
metadata remain marked as likely or asserted.

`__unknown(...)` is an instruction whose semantics are not implemented. Its
known register and memory effects remain visible. `__indirect_jump(...)` is an
unresolved transfer. `__clobbered_register(...)` represents a call result or
volatile register value that cannot be determined. These markers are part of
the result and should not be read as no-ops.

The analysis assumes static code, the selected platform ABI, ordinary memory,
and the default floating-point environment. It does not model concurrent
interference, arbitrary self-modification, unmasked FP exceptions, or a custom
calling convention. The default GC is part of the supported runtime setup.

## Projects and types

A project defaults to `BINARY.fdproj`. `--project DIR` selects another project;
`--no-project` ignores it. A project is bound to the executable's complete
SHA-256 and size. `--force` explicitly permits applying assertions to a different
binary and leaves that binding marked unverified.

```sh
./bin/decomp project init build/demo
./bin/decomp annotate build/demo types --decl \
  'struct node { int32_t key; int32_t flags; struct node *next; };'
./bin/decomp functions build/demo --name list_sum
```

Use the address printed by `functions` in the next command:

```sh
./bin/decomp annotate build/demo func 0xADDRESS \
  --name sum_keys \
  --sig 'int32_t sum_keys(struct node *list)' \
  --comment 'Sum the keys of the linked list'
./bin/decomp decompile build/demo --function sum_keys
./bin/decomp project check build/demo
./bin/decomp project compact build/demo
```

The type parser supports structures, unions, enumerations, typedefs, pointers,
function-pointer declarators, arrays, qualifiers, flexible array members,
explicit offsets/sizes, packing/alignment, and checked constant expressions.
Layouts distinguish LP64 and Windows LLP64. Constant expressions are bounded to
signed 64-bit arithmetic and reject overflow.

An asserted signature supplies parameter display names when its ABI placement
is understood; it never truncates a machine value to a narrower asserted type.
Line comments and global assertions are included with their addresses in the
function header. Field rewriting, local-variable annotations, and complete
typed expression recovery are not yet ported. Unsupported annotation keys are
rejected. Invalid declarations/signatures are checked before a write.

`--delete` retracts the supplied properties. With no supplied property it
retracts all properties of that subject. Records retain per-property `by` and
`note` provenance through compaction. Projects use a versioned native format;
an upstream Rust project's metadata file is not assumed compatible.

## Resident service

`serve` loads the image once, accepts one JSON request per line on stdin, and
writes one JSON response per line on stdout:

```sh
printf '%s\n' \
  '{"id":1,"op":"functions","name":"list"}' \
  '{"id":2,"op":"decompile","function":"list_sum"}' \
  '{"id":3,"op":"callers","function":"list_sum"}' \
  | ./bin/decomp serve build/demo
```

Read operations include `info`, `functions`, `disasm`, `ir`, `decompile`,
`imports`, `strings`, `xrefs`, `callers`, `callees`, `classes`, `class`, and `vtables`.
`functions` supports `cursor`/`limit`; text operations support
`offset`/`max_bytes`. `callers` and `callees` are direct, directional queries.

Project operations are `project_init`, `project_check`, `project_status`,
`annotate`, `reload`, and `changes_since`. For example:

```json
{"id":4,"op":"annotate","record":{"func":"0x1234","name":"read_packet"},"dry_run":true}
```

`annotate` accepts exactly one `record`, `records`, or `types`; `dry_run` validates
without writing. A successful write reloads the session and increments its
change token. `changes_since` conservatively returns all functions that may
have changed after a reload, rather than claiming exact incremental dependency
tracking. A failed validation leaves the token and files unchanged. This is a
supported subset of the upstream service, not a byte-compatible implementation
of every upstream operation.

`./bin/decomp mcp BINARY` exposes the read tools using JSON-RPC over stdio and
the MCP `2024-11-05` protocol. It reports tools through `tools/list` and accepts
`tools/call`. Diagnostic text goes to stderr.

## Verification

```sh
make check
make test
./bin/decomp selfcheck build/demo --jobs 4 --seeds 4
```

Every lifted function and optimized result is structurally checked. `--verify`
and `selfcheck` additionally compare bounded executions of the lifted and
simplified IR on deterministic input states. They compare the return value,
defined non-status registers, memory, and the ordered store trace. Arithmetic
status flags are not ABI results; DF remains observable. A comparison requiring
an external call model, unavailable memory, unknown instructions, undefined
values, or a longer execution budget is explicitly reported as **skipped**.

JSON results use `structurally_valid` and a separate `verification` object with
`runs`, `matched`, `skipped`, and `skip_reasons`. A skipped sample is not a passing
execution comparison. These checks are useful bug detectors; they are not a
proof, and they do not validate the full printed statement tree against an
independent interpreter.

The test suite includes loader corruption checks, real compiled/stripped ELF
and C++ RTTI fixtures, ownership move rejection, C type/layout checks, CFG and
jump-table regressions, IR tests, deterministic parallel output, project edits,
and MCP/session integration. Native x86 differential tests currently cover
**2,676 input cases across 151 selected instruction forms**, checked both before
and after optimization. Native suites skip forms unsupported by the host CPU;
their exact coverage is documented with the instruction table.

## License and attribution

MIT, preserving the upstream copyright notice. See [LICENSE](LICENSE),
[UPSTREAM.md](docs/UPSTREAM.md), the Zydis/Zycore licenses under
`thirdparty/zydis`, and [the library-data notice](libdata/NOTICE.md).
