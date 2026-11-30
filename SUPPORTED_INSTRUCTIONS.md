# Instruction coverage and execution model

The decoder accepts x86-64 encodings supported by the vendored Zydis 4.1.1
decoder. The V lifter implements the families listed below. Decoding an
instruction does not imply that the lifter implements its semantics.

Data instructions outside these families remain explicit `unknown` effects with
the decoder's register and memory access sets. Optimization retains those
effects. Ordinary concrete interpretation stops with an error on an unknown
effect. Equivalence checks can instead use seeded effect models to compare
transformations without claiming to execute the unknown hardware semantics.
Unsupported control transfers remain unresolved, trapping, or dependent on an
undefined condition. The source-family audit is against fast-decomp commit
`b64727aded1f6bcd60d866de425a349978522f7b`. Named processor intrinsics
have the separate execution contract described below.

## Integer instructions

Unless a row specifies otherwise, the supported forms use general-purpose
registers, immediates, or ordinary memory operands at the instruction's legal
8-, 16-, 32-, or 64-bit width. Register slices, including AH/BH/CH/DH and the
zero extension of 32-bit writes, are represented explicitly.

| Family | Implemented mnemonics and restrictions |
| --- | --- |
| Data movement | `mov`, `movzx`, `movsx`, `movsxd`, `lea`, `movbe`, `xlat`, register and memory `xchg` |
| Conditional movement | `cmovcc`, `setcc`, including condition-code aliases |
| Arithmetic | `add`, `adc`, `sub`, `sbb`, `cmp`, `inc`, `dec`, `neg` |
| Bitwise | `and`, `or`, `xor`, `test`, `not`; 32-/64-bit `bswap` |
| Multiplication | One-operand `mul`/`imul`, two- and three-operand `imul`; BMI2 `mulx` |
| Division | `div`, `idiv`, with the full AX, DX:AX, EDX:EAX, or RDX:RAX numerator and explicit divide-by-zero/quotient-overflow errors |
| Shifts and rotates | `shl`/`sal`, `shr`, `sar`, `rol`, `ror`, `rcl`, `rcr`, `shld`, `shrd`; BMI2 `shlx`, `shrx`, `sarx`, `rorx` |
| Bit scans and counts | `bsf`, `bsr`, `tzcnt`, `lzcnt`, `popcnt` |
| Bit tests | `bt`, `bts`, `btr`, `btc`; memory forms require 64-bit address size and include signed register bit indices |
| Additional BMI | `andn`, `blsi`, `blsmsk`, `blsr`, `bextr`, `bzhi`, `pdep`, `pext` |
| Independent carry chains | ADX `adcx`, `adox` |
| Conditional and multiple writes | `xadd`, `cmpxchg`, `cmpxchg8b`, `cmpxchg16b`, including overlapping register operands and memory addresses that use a written register |
| Accumulator extension | `cbw`, `cwde`, `cdqe`, `cwd`, `cdq`, `cqo` |
| Stack | `push`, `pop`; 64-bit `leave` and nested `enter` |
| Flag control | `clc`, `stc`, `cmc`, `cld`, `std`, `lahf`, `sahf` |
| No data effect | `nop`, `endbr32`, `endbr64` |

Arithmetic flags are individual IR values. Architecturally undefined flags or
results use explicit undefined values; they are not assigned an arbitrary
constant. For example, BSF/BSR of zero leave the result undefined, and 16-bit
SHLD/SHRD with a masked count greater than 16 leave the result undefined.
Undefined values can remain in an unobserved register, but using one for a
branch, return, memory address, or trapping operation fails interpretation.

Source-supported LOCK forms and memory XCHG preserve sequential value, flag,
and memory effects. CMPXCHG16B includes its alignment check. The IR does not
model inter-thread atomicity or memory ordering. Undefined 16-bit BSWAP and
unimplemented 16-bit ENTER/LEAVE forms remain unknown.

Additional handlers cover CRC32C, FS/GS base reads/writes, and source-supported
prefetch/cache-flush hints. Non-temporal stores retain their memory effect;
cache and timing behavior is outside this execution model.

## String instructions

MOVS, STOS, LODS, SCAS and CMPS support byte/word/dword/qword operands,
32-/64-bit address sizes, the direction flag, and REP/REPE/REPNE variants.
Repetition lowers to explicit IR loops with count, pointer, comparison flags,
early termination and memory effects. FS/GS-overridden strings remain unknown,
matching the upstream semantic scope.

The upstream Haswell premise for zero-count, 32-bit-address REP operations is
preserved: RCX is zero-extended, with MOVS/STOS also zero-extending their
relevant pointers. Some newer processors preserve their high halves on this
zero-iteration path. The native tests isolate 80 such premise cases; the other
880 string cases compare the complete modeled state directly to the CPU.

## Control flow

The recovered control-flow graph represents direct and indirect calls, direct
jumps, condition-code branches, `jrcxz`/`jecxz`, `loop`, `loope`, `loopne`, and
returns. Calls retain a call site and ABI clobber sets. Known trap instructions
end a block with a trap. Indirect transfers retain a runtime target, including a
fallback when discovery finds candidate jump-table destinations.

These are decompiler-level operations. A call is not interpreted as a real
process call or as a hardware push of a return address, and RET advances RSP by eight bytes plus
its optional immediate adjustment before the IR return terminator. The evaluator requires a separate model
for external calls. Candidate call arguments and inferred result registers are
analysis evidence, not recovered source-language types.

## SSE and AVX

The source dispatch audit accounts for all 565 mnemonic alternatives in
`sem_vec.rs`. The following families support legacy SSE encodings and their legal VEX forms,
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
| Saturation and packing | Signed/unsigned byte/word saturating add/subtract, `packsswb/dw`, `packuswb/dw`, all source `pmovsx*`/`pmovzx*` widening forms |
| Integer multiplication and horizontal operations | `pmulhw/huw/udq/dq`, `pmaddwd/ubsw`, `pmulhrsw`, `psadbw`, `phaddw/d/sw`, `phsubw/d/sw`, `pabsb/w/d`, `psignb/w/d` |
| Packed shifts | `psllw/d/q`, `psrlw/d/q`, `psraw/d`, `pslldq/psrldq`, `vpsllvd/q`, `vpsrlvd/q`, `vpsravd` |
| Permutations and blends | `shufps/pd`, `pshufb`, `palignr`, immediate/variable blends, `vpermilps/pd`, `vpermq`, `vpermpd`, `vperm2f128/i128` |
| Broadcasts and lane transfers | Scalar/integer broadcasts, `vbroadcastf128/i128`, `vinsertf128/i128`, `vextractf128/i128`, `pinsr*`, `pextr*`, `insertps/extractps` |
| Additional movement | Non-temporal moves, `lddqu`, half-vector moves, duplicate-lane moves, `movmskps/pd`, `pmovmskb` |
| Floating-point horizontal operations | `haddps/pd`, `hsubps/pd`, `addsubps/pd` |
| Floating-point comparisons and rounding | `cmpps/pd/ss/sd`, all legal VEX predicates, `roundps/pd/ss/sd` |
| Fused arithmetic | FMA 132/213/231 forms, add/subtract/negated/alternating variants, with one rounding |
| Vector tests and state | `ptest`, `vtestps/pd`, `vzeroupper`, `vzeroall`, `ldmxcsr`, `stmxcsr` |

Aligned packed moves include an explicit alignment check. Memory accesses are
split into scalar lanes; the interpreter provides a byte-addressed memory map,
not virtual-memory page permissions or hardware exception restart behavior.

### Floating-point assumptions

Floating-point operations use raw IEEE binary32/binary64 bits with the default
round-to-nearest, ties-to-even mode, masked exceptions, and no DAZ/FTZ. LDMXCSR records the control write and a diagnostic that arithmetic still
uses the default-rounding premise. STMXCSR retains control bits and undefined
exception-status bits. ROUND immediates select their explicit modes; MXCSR-directed
rounding uses the default premise. Dynamic exception flags and unmasked traps
are not modeled. Do not use these handlers as evidence of exact
behavior for programs that change their floating-point environment.

SSE minimum/maximum select the second operand for equal or unordered inputs,
preserving its zero sign and NaN payload. Invalid floating-point-to-integer
conversions produce the architecture's indefinite integer value under the
masked-exception assumption. Floating-point IR operations are deliberately
excluded from constant folding. Arithmetic NaN payload selection and every
host floating-point corner case have not been exhaustively validated.

The pipeline recovers scalar register and stack parameters and refines return
candidates using exit facts and caller demand. Supported project signatures
also provide SysV/Win64 placement for record arguments. Full inferred vector
and aggregate prototypes remain limited. Unknown external calls invalidate
volatile vector lanes; the integer call result is not assigned to XMM0. The raw
lifter's initial return candidate remains a heuristic rather than a recovered
source prototype.

## Named processor intrinsics

The source intrinsic mechanism is represented by an explicit token and typed
result projections. Pure intrinsics participate in SSA, use analysis, CSE and
DCE; impure intrinsics retain their ordering. PDEP, PEXT, CRC32C, PSHUFB and
PCLMULQDQ have exact scalar implementations and native CPU comparisons.

AESENC/AESENCLAST/AESDEC/AESDECLAST/AESIMC/AESKEYGENASSIST and reciprocal or
reciprocal-square-root approximations retain named pure operations with exact
operand widths, scalar merge and upper-half behavior. They require an external
implementation for ordinary execution. CPUID, RDTSC/RDTSCP, XGETBV,
RDRAND/RDSEED, PAUSE and LFENCE/MFENCE/SFENCE retain named ordered effects and
their result/register/flag contracts.

The equivalence oracle supplies matching deterministic tuples for matching pure
inputs and matching ordered observations for impure intrinsics. This checks
transformations without inventing hardware behavior for opaque operations.

## Forms outside the upstream semantic scope

x87/MMX arithmetic and stack state, EVEX/AVX-512, MVEX, XOP, mask registers,
gathers/scatters, transactional execution, privileged state transitions,
system calls, port I/O and unlisted operations remain explicit unknowns or
control-transfer terminators. These were not implemented by the translated
source semantic families. The decoder retains their available access metadata;
unsupported x87 and AVX-512 state uses conservative opaque roots.

## Validation

The tests are built with V ownership checking. `make test V=/path/to/v` builds
the CLI and runs the repository test runner. The runner compiles test files
directly under ownership so testing does not depend on the V distribution's
test-runner implementation itself compiling under ownership.

The instruction tests include these native CPU differential oracles:

| Oracle | Cases exercised on an x86-64 host with ADX/BMI2/AVX2 | Compared state |
| --- | --- | --- |
| [Scalar oracle](lift/testdata/extended_native.c) and [V tests](lift/extended_test.v) | 24 instruction forms × 48 deterministic cases = 1,152 cases | Participating GPRs and all architecturally defined arithmetic flags |
| [Vector oracle](lift/testdata/vector_native.c) and [V tests](lift/vectors_test.v) | 127 instruction forms × 12 deterministic cases = 1,524 cases | All 256 destination bits, affected memory, RAX, and arithmetic flags |
| [Additional scalar oracle](lift/testdata/scalar_extra_native.c) and [tests](lift/scalar_extra_test.v) | 15 forms × 84 inputs = 1,260 cases | BMI, CRC32C, LAHF/SAHF registers and defined flags |
| [Scalar memory oracle](lift/testdata/scalar_memory_native.c) and [tests](lift/scalar_extra_test.v) | 19 forms × 12 inputs = 228 cases | CMPXCHG8B/16B, MOVBE, XLAT, ENTER and memory |
| [String tests](lift/strings_test.v) | 960 cases | Count, pointers, accumulator, flags and memory; 80 cases apply the source zero-count premise |
| [Vector intrinsic oracle](lift/testdata/intrinsic_vector_native.c) and [tests](lift/intrinsic_vector_test.v) | 704 cases | PSHUFB and PCLMULQDQ; additional tests cover opaque intrinsic contracts |
| [Additional SIMD tests](lift/vectors_extra_test.v) | 1,205 encoding/immediate/form cases × 8 inputs = 9,640 cases | Packed arithmetic, saturation, shifts, permutations, comparisons, rounding and FMA |

Each case is decoded and lifted, interpreted, optimized, and interpreted again.
The V tests compare the native result and check that optimization preserves
register and memory results. The sources contain the exact instruction bytes
used by the oracle. CPU feature checks skip unavailable native portions; the
V-only semantic tests continue to run. These cases are representative regression coverage,
not exhaustive ISA validation.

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
- [Vector semantics](lift/vectors.v), [conversions](lift/vector_convert.v),
  and [additional SIMD dispatch](lift/vectors_extra.v).
- [String loops](lift/strings.v), [scalar additions](lift/scalar_extra.v),
  and [named intrinsic lowering](lift/intrinsics.v).
- [IR evaluator](ir/eval.v) and [optimizer](ir/optimize.v).

The emitted text is analysis-oriented pseudocode with explicit machine-state
helpers. It is not a promise of recompilable C or recovery of the original
program's types, declarations, or source structure.
