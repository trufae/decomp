# Library interface data

This module reads the original `fd-libdata` interface tables with native V code.
The table files and their provenance lines are retained unchanged from
fast-decomp commit `b64727aded1f6bcd60d866de425a349978522f7b`; see `NOTICE.md` for
their sources and notices.

`builtin(abi)` builds an owned, immutable-after-construction catalogue for SysV
AMD64, Windows x64, or Darwin ARM64. Lookup borrows the catalogue. Use
`lookup_index` to borrow a prototype directly from `catalogue.prototypes`, or
`lookup` to obtain an independent clone. Function and data declarations, scalar
type widths, typedefs, callback types, format/allocator flags, explicit noreturn
additions, and floating-point environment writers are decoded. Library names,
ELF versions, loader decorations, and aliases follow the upstream identity rules.
An unrelated DLL or soname never receives a declaration merely because its
symbol has the same spelling.

The bundled catalogue contains these distinct `(family, name)` declarations:

| ABI | Families | Functions | Data symbols |
| --- | ---: | ---: | ---: |
| SysV AMD64 | 2 | 2,855 | 32 |
| Windows x64 | 100 | 10,254 | 12 |
| Darwin ARM64 | 8 | 3,150 | 412 |

When a container supplies a library identity, that identity selects admissible
families. Without a library, known ELF version nodes select glibc or the C++
runtime; otherwise the first matching family in upstream source order wins.
Windows system DLL forwarding follows the upstream fallback among Windows C
and API families. C runtime aliases are tried only after direct lookup fails,
and only in C library families. The first source that declares a particular
family/name wins. Builds eagerly decode applicable prototypes, then lookups use
immutable indexes; there is no mutation or shared lazy cache on the lookup path.

The reader checks type-code bounds and nesting, typedef cycles, header indexes,
prototype row shape, ABI names, library rules, and flag parameter indexes.
Malformed applicable declarations return an error containing the source file
and line. Unit tests decode all three bundled catalogues and check family
collisions, unknown-library rejection, ABI widths, callbacks, aliases,
fortified prototypes, and malformed declarations.

Record and constant tables remain available in `data/`; their record layouts and
constant-expression presentation API are not decoded by this module yet. Types
passed by value remain explicitly classified as records or arrays, with no
invented scalar calling convention. Swift declarations retain a `swift` flag and
must not be treated as platform C calls. Darwin ARM64 data is not a contract for
x86-64 Mach-O programs.

These declarations describe an import conditionally on the named library being
the expected library. They carry no memory-effect or library-authentication
claims. Static-runtime noreturn names are name evidence only; the implemented
Rust recognition currently accepts the bounded legacy plain-function encoding.
