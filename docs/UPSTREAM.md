# Provenance

The project is a V translation/adaptation of
[DimitriFourny/fast-decomp](https://github.com/DimitriFourny/fast-decomp), pinned
for this port to `b64727aded1f6bcd60d866de425a349978522f7b`.
The original MIT notice is retained in the repository's `LICENSE`.

The architecture, binary-analysis conventions, explicit unknown semantics,
project model, C type representation and many instruction/ABI algorithms were
adapted into native V modules. The CLI's demonstration fixture is copied from
upstream `crates/fd-cli/tests/project_fixture.c`. Library declaration data is
preserved under `libdata/data` with its separate attribution notices. The V
module map and substantive differences are documented in `PORTING.md`.

The decoder dependency is Zydis 4.1.1 at
`a2278f1d254e492f6a6b39f6cb5d1f5d515659dc`, with Zycore at
`0b2432ced0884fd152b471d97ecf0258ff4d859f`. The generated amalgamation and a small
adapter live in `thirdparty/zydis`; that directory contains both MIT notices and
the reproducible generator. All decompiler logic outside instruction decoding
is implemented in V. The emitted C helper prelude and native C test oracles are
separate from that production dependency.

The V compiler used to validate ownership support is
`vlang/v` at `bcc7f9b287e07a8f2dbaaeed4b01c659445840a4`. The CI workflow pins
that source revision and always enables the ownership checker for the
application and its V tests.
