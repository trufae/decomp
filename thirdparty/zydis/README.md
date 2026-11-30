# Zydis decoder dependency

`Zydis.c` and `Zydis.h` are generated using the upstream amalgamation script from
[Zydis 4.1.1](https://github.com/zyantific/zydis/tree/v4.1.1), commit
`a2278f1d254e492f6a6b39f6cb5d1f5d515659dc`, with its pinned Zycore submodule
`0b2432ced0884fd152b471d97ecf0258ff4d859f`.

The two dependencies are MIT licensed; both license notices are retained here.
The generator omits the unused `Encoder.c`, `EncoderData.c` and `Segment.c`
translation units. Source-location comments are normalized to `zydis-4.1.1/`
instead of the generation machine's absolute path. No decoder logic is changed.

Zydis replaces the Rust original's iced-x86 decoder. It only decodes instructions
and supplies operand/access metadata and assembly text. The decompiler's loading,
discovery, analysis and output code is V. The encoder and instruction-segment APIs
are disabled at compilation. The V C backend builds `Zydis.o` locally as needed.
No network access or separately installed shared library is required.

`decomp_adapter.h` is our small adapter. It uses automatic storage, retains no V
pointers and copies output to fixed-size buffers. The V wrapper borrows the input
array and returns an owning `Instruction`; it does not expose C pointers.

To regenerate the vendor files, check out the two pinned revisions and run
`python3 generate.py /path/to/zydis`. The script verifies both revisions before
generating the files. V register enumeration values in `x86/register_enum.v`
follow the pinned upstream `include/Zydis/Generated/EnumRegister.h`.
