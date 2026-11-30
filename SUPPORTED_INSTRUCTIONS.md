# Instruction coverage and execution model

The decoder accepts x86-64 encodings supported by the vendored Zydis 4.1.1
decoder. The V lifter implements the families listed below. Decoding an
instruction does not imply that the lifter implements its semantics.

Data instructions outside these families remain explicit `unknown` effects with
the decoder's register and memory access sets. Optimization retains those
effects; the interpreter stops with an error if execution reaches one.
Unsupported control transfers remain unresolved, trapping, or dependent on an
undefined condition. This port does not claim complete instruction or analysis
parity with fast-decomp.

## Integer instructions

Unless a row specifies otherwise, the supported forms use general-purpose
registers, immediates, or ordinary memory operands at the instruction's legal
8-, 16-, 32-, or 64-bit width. Register slices, including AH/BH/CH/DH and the
zero extension of 32-bit writes, are represented explicitly.

| Family | Implemented mnemonics and restrictions |
| --- | --- |
| Data movement | `mov`, `movzx`, `movsx`, `movsxd`, `lea`; register-to-register `xchg` |
| Conditional movement | `cmovcc`, `setcc`, including condition-code aliases |
| Arithmetic | `add`, `adc`, `sub`, `sbb`, `cmp`, `inc`, `dec`, `neg` |
| Bitwise | `and`, `or`, `xor`, `test`, `not`; 32-/64-bit `bswap` |
| Multiplication | One-operand `mul`/`imul`, two- and three-operand `imul`; BMI2 `mulx` |
| Division | `div`, `idiv`, with the full AX, DX:AX, EDX:EAX, or RDX:RAX numerator and explicit divide-by-zero/quotient-overflow errors |
| Shifts and rotates | `shl`/`sal`, `shr`, `sar`, `rol`, `ror`, `rcl`, `rcr`, `shld`, `shrd`; BMI2 `shlx`, `shrx`, `sarx`, `rorx` |
| Bit scans and counts | `bsf`, `bsr`, `tzcnt`, `lzcnt`, `popcnt` |
| Bit tests | `bt`, `bts`, `btr`, `btc`; memory forms require 64-bit address size and include signed register bit indices |
| Additional BMI | `andn`, `blsi`, `blsmsk`, `blsr` |
| Independent carry chains | ADX `adcx`, `adox` |
| Conditional and multiple writes | Unlocked `xadd`, `cmpxchg`, including overlapping register operands and memory addresses that use a written register |
| Accumulator extension | `cbw`, `cwde`, `cdqe`, `cwd`, `cdq`, `cqo` |
| Stack | `push`, `pop`; 64-bit `leave` |
| Flag control | `clc`, `stc`, `cmc`, `cld`, `std` |
| No data effect | `nop`, `endbr32`, `endbr64` |

Arithmetic flags are individual IR values. Architecturally undefined flags or
results use explicit undefined values; they are not assigned an arbitrary
constant. For example, BSF/BSR of zero leave the result undefined, and 16-bit
SHLD/SHRD with a masked count greater than 16 leave the result undefined.
Undefined values can remain in an unobserved register, but using one for a
branch, return, memory address, or trapping operation fails interpretation.

Locked instructions, memory `xchg`, `cmpxchg8b`, and `cmpxchg16b` remain unknown.
The IR does not model inter-thread atomicity or memory ordering.

## Control flow

The recovered control-flow graph represents direct and indirect calls, direct
jumps, condition-code branches, `jrcxz`/`jecxz`, `loop`, `loope`, `loopne`, and
returns. Calls retain a call site and ABI clobber sets. Known trap instructions
end a block with a trap. Indirect transfers retain a runtime target, including a
fallback when discovery finds candidate jump-table destinations.

These are decompiler-level operations. A call is not interpreted as a real
process call or as a hardware push of a return address, and a return is not
interpreted as a hardware stack pop. The evaluator requires a separate model
for external calls. Candidate call arguments and inferred result registers are
analysis evidence, not recovered source-language types.

## SSE and AVX

The following families support legacy SSE encodings and their legal VEX forms,
including 256-bit forms where the ISA provides them. Only XMM0–15/YMM0–15 are
represented by these handlers. EVEX, MVEX, XOP, MMX, and x87 forms remain unknown.

Vectors are represented as independent 64-bit IR values. Legacy SSE writes
preserve the upper half of YMM; VEX.128 writes clear it. Scalar register moves,
scalar memory loads, and three-operand VEX merges have separate behavior.

| Family | Implemented mnemonics; `v` prefixes are accepted for the corresponding VEX forms |
| --- | --- |
| Packed movement | `movups`, `movaps`, `movupd`, `movapd`, `movdqu`, `movdqa` |
| Scalar movement | `movss`, `movsd`, `movd`, `movq`, including GPR/vector and memory transfers |
| Bitwise | `pxor`, `pand`, `pandn`, `por`, `xorps`, `xorpd`, `andps`, `andpd`, `andnps`, `andnpd`, `orps`, `orpd` |
| Packed integer addition/subtraction | `paddb`, `paddw`, `paddd`, `paddq`, `psubb`, `psubw`, `psubd`, `psubq` |
| Packed integer multiplication | `pmullw`, `pmulld` |
| Packed comparisons | `pcmpeqb`, `pcmpeqw`, `pcmpeqd`, `pcmpeqq`, `pcmpgtb`, `pcmpgtw`, `pcmpgtd`, `pcmpgtq` |
| Packed minimum/maximum | `pminub`, `pminuw`, `pminud`, `pminsb`, `pminsw`, `pminsd`; corresponding `pmax` forms |
| Packed average | `pavgb`, `pavgw` |
| Immediate shuffle | `pshufd`, `pshuflw`, `pshufhw`, independently within each 128-bit half |
| Interleave | `punpcklbw`, `punpcklwd`, `punpckldq`, `punpcklqdq`, `punpckhbw`, `punpckhwd`, `punpckhdq`, `punpckhqdq`, `unpcklps`, `unpcklpd`, `unpckhps`, `unpckhpd` |
| Floating-point arithmetic | `add`, `sub`, `mul`, `div`, `sqrt`, `min`, `max` with `ss`, `sd`, `ps`, or `pd` suffixes |
| Floating-point flag comparisons | `comiss`, `ucomiss`, `comisd`, `ucomisd` |
| Integer to scalar floating point | `cvtsi2ss`, `cvtsi2sd`, with signed 32- or 64-bit integer inputs |
| Scalar floating-point conversion | `cvtss2sd`, `cvtsd2ss` |
| Scalar floating point to integer | `cvtss2si`, `cvtsd2si`, `cvttss2si`, `cvttsd2si`, with signed 32- or 64-bit results |
| Packed conversion | `cvtdq2ps`, `cvtps2dq`, `cvttps2dq`, `cvtps2pd`, `cvtdq2pd`, `cvtpd2ps`, `cvtpd2dq`, `cvttpd2dq` |
| Upper-state clearing | `vzeroupper`, `vzeroall` |

Aligned packed moves include an explicit alignment check. Memory accesses are
split into scalar lanes; the interpreter provides a byte-addressed memory map,
not virtual-memory page permissions or hardware exception restart behavior.

### Floating-point assumptions

Floating-point operations use raw IEEE binary32/binary64 bits with the default
round-to-nearest, ties-to-even mode, masked exceptions, and no DAZ/FTZ. MXCSR
status flags, dynamic rounding-mode changes, and unmasked floating-point
exceptions are not modeled. Do not use these handlers as evidence of exact
behavior for programs that change their floating-point environment.

SSE minimum/maximum select the second operand for equal or unordered inputs,
preserving its zero sign and NaN payload. Invalid floating-point-to-integer
conversions produce the architecture's indefinite integer value under the
masked-exception assumption. Floating-point IR operations are deliberately
excluded from constant folding. Arithmetic NaN payload selection and every
host floating-point corner case have not been exhaustively validated.

The ABI analysis includes scalar XMM argument candidates and SIMD caller-saved
registers. Full vector/aggregate argument classification, stack arguments, and
floating-point returns from unknown external calls are not fully recovered.
An unknown call invalidates its volatile vector lanes instead of assigning the
integer call result to XMM0. Return-register selection from local instruction
writes is a heuristic and does not establish a source-level function prototype.

## Explicitly unimplemented families

The following important families are outside the current semantic port:

- String operations, including `movs`, `stos`, `lods`, `scas`, `cmps`, and their
  `rep`/`repe`/`repne` forms.
- x87 and MMX arithmetic, control, and stack state.
- EVEX/AVX-512, XOP, mask registers, gathers/scatters, and compressed or expanded
  vector operations.
- Packed shifts, saturating arithmetic/packing, arbitrary byte shuffles,
  blends, horizontal operations, dot products, and FMA.
- AES, SHA, carry-less multiplication, and other cryptographic instructions.
- BMI operations not listed above, such as `bextr`, `bzhi`, `pdep`, and `pext`.
- Transactional execution, privileged state changes, system calls, port I/O,
  cache-management instructions, and synchronization/fence semantics.

The decoder still identifies these instructions and their supported access
metadata. Some architectural state has deliberately coarse roots: the x87
stack aliases conservatively, and unsupported AVX-512 state has an opaque root.
This is suitable for retaining unknown effects, not for executing those state
machines.

## Validation

The tests are built with V ownership checking. `make test V=/path/to/v` builds
the CLI and runs the repository test runner. The runner compiles test files
directly under ownership so testing does not depend on the V distribution's
test-runner implementation itself compiling under ownership.

The instruction tests include two native CPU differential oracles:

| Oracle | Cases exercised on an x86-64 host with ADX/BMI2/AVX2 | Compared state |
| --- | --- | --- |
| [Scalar oracle](lift/testdata/extended_native.c) and [V tests](lift/extended_test.v) | 24 instruction forms × 48 deterministic cases = 1,152 cases | Participating GPRs and all architecturally defined arithmetic flags |
| [Vector oracle](lift/testdata/vector_native.c) and [V tests](lift/vectors_test.v) | 127 instruction forms × 12 deterministic cases = 1,524 cases | All 256 destination bits, affected memory, RAX, and arithmetic flags |

Each case is decoded and lifted, interpreted, optimized, and interpreted again.
The V tests compare the native result and check that optimization preserves
register and memory results. The sources contain the exact instruction bytes
used by the oracle. CPU feature checks skip unavailable native portions; the
V-only semantic tests continue to run. These 2,676 cases are representative
regression coverage, not an exhaustive ISA validation or a proof of parity.

Additional focused tests cover invalid/truncated decoding, RIP-relative and SIB
addresses, segment effects, implicit operands, call/jump targets, vector upper
lane writes, ABI access sets, signed memory bit indices, byte-register division,
division traps, overlapping XADD addresses, undefined double-shift results,
NaN comparisons, and rejection of unsupported EVEX forms without partial IR.
The scalar IR tests also exercise conversion boundaries and quotient overflow.

## Implementation references

- [Decoder model](x86/model.v), [decoder adapter](x86/decode.c.v), and
  [vendored dependency provenance](thirdparty/zydis/README.md).
- [Core lifter](lift/lift.v), [scalar helpers](lift/scalar.v), and
  [extended integer semantics](lift/extended.v).
- [Vector semantics](lift/vectors.v) and [conversions](lift/vector_convert.v).
- [IR evaluator](ir/eval.v) and [optimizer](ir/optimize.v).

The emitted text is analysis-oriented pseudocode with explicit machine-state
helpers. It is not a promise of recompilable C or recovery of the original
program's types, declarations, or source structure.
