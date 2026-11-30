# Port status and module map

This document records the scope of the V implementation against fast-decomp at
`b64727aded1f6bcd60d866de425a349978522f7b`. The V program is usable end to end,
but this version does **not** claim feature, output, or performance parity with
all 18 Rust crates. An upstream capability listed as missing below is not hidden
behind a successful command or represented as validated semantics.

| Upstream crate | V implementation | Scope and differences |
| --- | --- | --- |
| `fd-core` | `image`, `discover`, `ir` data models | Owned V aggregates and scalar IDs replace the Rust shared models. |
| `fd-image` | `image` | ELF64/PE64/Mach-O/fat, checked mappings, symbol/import/export and relocation readers, unwind/function hints. PDB/DWARF type and local-variable recovery is not implemented. |
| `fd-x86` | `x86`, `lift` | Zydis replaces iced-x86. The V lifter implements the documented scalar/SSE/AVX subset; unsupported effects remain explicit. |
| `fd-discover` | `discover` | Recursive discovery from loader hints and direct calls, conservative seeds, common jump tables with dynamic fallback. Some upstream thunk, exception, and indirect-target discovery passes remain unported. |
| `fd-ir` | `ir` | Register-form bitvector IR with owned arenas, dominator checks, scalar vector lanes, interpretation and explicit effects. It is a native V design rather than the upstream SSA representation. |
| `fd-opt` | `ir/optimize.v`, `analysis/stack.v` | Local propagation, constant folding, dead values, checked effects, exact local stack forwarding and ABI-aware dead flags. Full global SSA optimization, demand analysis, and all upstream loop transforms are not implemented. |
| `fd-analysis` | `analysis`, `pipeline` | Fixed-point read-before-write call summaries and conservative argument filtering. Whole-program object/field/type constraints, alias sets, and complete stack-argument/return classification are not ported. |
| `fd-structure` | `ir/cfg.v`, `ir/structure.v` | Proven simple diamonds, conditional returns, and loop shapes. General irreducible flow retains labels/gotos; no full region/AST system. |
| `fd-emit` | `ir/emit.v`, `ir/prelude.h` | Deterministic C-like output, bitvector helpers, explicit unknowns, annotated names and source addresses. Complete typed field/local rewriting and AST equivalence checking remain unported. |
| `fd-names` | `metadata` | Itanium/MSVC/Rust demangling and safe display identifiers. Full upstream runtime-string and engine-specific naming passes are not implemented. |
| `fd-data` | `pipeline/data.v`, `metadata` | Static ASCII strings, code/data references, pointer evidence, class/vtable metadata. Full constant-argument formatting, grouped global layout and data structure recovery remain unported. |
| `fd-classes` | `metadata/classes.v` | Itanium/MSVC RTTI, inheritance and virtual tables. Constructor/destructor inference, complete virtual-call typing and nonvirtual class grouping are not implemented. |
| `fd-libdata` | `libdata` | Native parser and owned catalogue for preserved upstream library declaration data; see the module README for integrated rows and lookup rules. |
| `fd-libid` | Not yet ported | Statically linked MSVC signature matching, `.libsig` build/merge/truth commands, and PDB-based signature generation are absent. |
| `fd-project` | `project` | Native versioned project, full binary identity, supported append-only annotations, C type/layout parser, signatures, provenance and compaction. Upstream local/field subjects and its project-format migration are absent. |
| `fd-pipeline` | `pipeline` | Load/analyze/lift/verify/emit, deterministic parallel batches, export and resident reload. Exact incremental demand/dependency propagation and upstream cross-function shape inference are absent. |
| `fd-cli` | `cmd/decomp` | The documented command subset, JSON-lines project editing and MCP read tools. No acceptance of unknown flags or silently fabricated results for missing commands. |
| `fd-testkit` | `tests`, module tests and native oracle fixtures | Native instruction comparisons, owned before/after IR interpretation and end-to-end fixtures. The upstream 29-binary corpus and its printed-AST test system have not been run or reproduced. |

## Conservative boundaries

Candidate jump-table destinations are allowed to add control-flow paths only
when the actual runtime target equals that destination. Every candidate table
retains an unresolved fallback. The table scan is bounded and its diagnostic
marks the recovered destinations as likely.

Unresolved transfers and invalid blocks keep the full possible ABI argument
read set. Known callee summaries can narrow a call only when the value is not
read before a definition on any recovered path. Partial GPR writes do not kill
the incoming full register. SIMD lane roots are mapped back to the decoder's
register banks for this analysis.

Function parameter and return types are incomplete. Unknown external calls keep
candidate integer and scalar vector arguments and explicit volatile clobbers.
Floating call return registers are not silently identified with RAX. Structures
passed by value, stack parameters, custom calling conventions and x87 results
require further ABI work. A user assertion supplies presentation information;
the machine IR still keeps its original widths and effects.

This implementation has no `-gc none` guarantee and no performance equivalence
claim. Its default ownership-enabled build, module tests, native differential
checks, and integration tests are the supported validation path.
