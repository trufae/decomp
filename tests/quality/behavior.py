"""Independent native-source versus emitted-C checks for the quality corpus.

Each recovered function is compiled in its own translation unit together with
an oracle driver.  The reference is a separate object compiled from the original
source, not the lifter or an earlier decompiler stage.  Only documented scalar
machine operations and actual host memory are provided to emitted Decomp C.
Unknown instructions, unknown calls and unknown state are never stubbed out.
"""

from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shlex
import shutil
import signal
import subprocess
import sys
import time


ROOT = Path(__file__).resolve().parents[2]
DEFAULT_SEED = 0x13579BDF2468ACE0
ORACLES = {
    "bench_mix": {"parameters": 1, "observables": ["return"]},
    "bench_divide": {"parameters": 1, "observables": ["return"]},
    "bench_compare": {"parameters": 2, "observables": ["return"]},
    "bench_fill": {"parameters": 3, "observables": ["return", "memory_writes", "canaries"]},
    "bench_callback": {"parameters": 2, "observables": ["return", "ordered_calls", "call_arguments"]},
    "bench_dot": {"parameters": 3, "observables": ["return_bits", "input_memory"]},
}
UNKNOWN = re.compile(
    r"\b__(?:unknown(?:_\w+)?|indirect_jump|invalid_instruction|invalid_value|"
    r"clobbered_register\w*|call_result\w*|intrinsic(?:_result)?|noarg|unset_stack)\s*\("
    r"|\bhlt_baddata\s*\(|\bhalt_baddata\s*\("
    r"|WARNING:\s*(?:Bad instruction|Could not recover jumptable)"
    r"|\b(?:unaff_[A-Za-z0-9_]+|in_[A-Z][A-Za-z0-9_]*)\b"
)
IDENTIFIER = re.compile(r"^[A-Za-z_][A-Za-z_0-9]*$")


def _command(value):
    result = shlex.split(value) if isinstance(value, str) else list(map(str, value))
    if not result:
        raise ValueError("the host compiler command cannot be empty")
    return result


def _run(command, output, timeout):
    """Run one bounded process and preserve its complete output, even on timeout."""
    command = list(map(str, command))
    start = time.perf_counter()
    try:
        process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                   text=True, errors="replace", start_new_session=os.name == "posix")
    except OSError as error:
        result = {"command": command, "returncode": None, "timed_out": False,
                  "stdout": "", "stderr": str(error), "launch_error": True}
    else:
        timed_out = False
        try:
            stdout, stderr = process.communicate(timeout=timeout)
        except subprocess.TimeoutExpired:
            timed_out = True
            try:
                if os.name == "posix":
                    os.killpg(process.pid, signal.SIGKILL)
                else:
                    process.kill()
            except ProcessLookupError:
                pass
            stdout, stderr = process.communicate()
        result = {"command": command, "returncode": process.returncode,
                  "timed_out": timed_out, "stdout": stdout, "stderr": stderr}
    result["wall_seconds"] = time.perf_counter() - start
    output.with_suffix(".stdout").write_text(result["stdout"])
    output.with_suffix(".stderr").write_text(result["stderr"])
    output.with_suffix(".command.json").write_text(json.dumps(
        {key: value for key, value in result.items() if key not in {"stdout", "stderr"}}, indent=2) + "\n")
    return result


def _split_parameters(value):
    """Split a C parameter list, preserving nested function-pointer arguments."""
    if value.strip() in {"", "void"}:
        return []
    result, start, depth = [], 0, 0
    for index, char in enumerate(value):
        if char in "([":
            depth += 1
        elif char in ")]":
            depth -= 1
        elif char == "," and depth == 0:
            result.append(value[start:index].strip())
            start = index + 1
    result.append(value[start:].strip())
    return result


def _signature(text, requested_name):
    """Find an actual definition, never a declaration or a call in the body."""
    clean = re.sub(r"/\*.*?\*/|//[^\n]*", "", text, flags=re.S)
    # Exports may use sub_<address>/FUN_<address> when the image is stripped.
    pattern = re.compile(r"(?:^|[;}\n])\s*([A-Za-z_][A-Za-z_0-9\s*]*?)\s+"
                         r"([A-Za-z_][A-Za-z_0-9]*)\s*\(", re.M)
    definitions = []
    for match in pattern.finditer(clean):
        start, depth, end = match.end(), 1, match.end()
        while end < len(clean) and depth:
            depth += (clean[end] == "(") - (clean[end] == ")")
            end += 1
        if depth or not clean[end:].lstrip().startswith("{"):
            continue
        if match[2] in {"if", "while", "switch", "for"}:
            continue
        definitions.append((match[2], match[1].strip(), _split_parameters(clean[start:end - 1])))
    exact = [definition for definition in definitions if definition[0] == requested_name]
    if len(exact) == 1:
        return exact[0]
    if len(definitions) == 1:
        return definitions[0]
    raise ValueError("cannot identify one exported function definition")


def _pointer_argument(parameter, expression):
    # Adapt only the caller: recovered addresses may be integer bits or pointers.
    # No emitted expression or function body is rewritten.
    return expression if "*" in parameter or "[" in parameter else f"(uintptr_t)({expression})"


def _ghidra_prelude():
    result = [
        "typedef unsigned char undefined, undefined1, byte, uchar;",
        "typedef unsigned short undefined2, ushort;",
        "typedef unsigned int undefined4, uint;",
        "typedef unsigned long long undefined8, ulonglong;",
        "typedef unsigned long ulong; typedef long long longlong;",
        # Ghidra's DWARF export names this uint32(uint32) function prototype but
        # does not repeat the typedef in getC(). Supply its type, not a body.
        "typedef uint32_t _func_u32_u32(uint32_t);",
    ]
    # CONCATab concatenates a bytes followed by b bytes. Widen before shifting.
    for high in range(1, 8):
        for low in range(1, 9 - high):
            mask_low = (1 << (8 * low)) - 1
            mask_high = (1 << (8 * high)) - 1
            result.append(f"#define CONCAT{high}{low}(a,b) "
                          f"(((((uint64_t)(a)) & UINT64_C({mask_high})) << {8 * low}) | "
                          f"(((uint64_t)(b)) & UINT64_C({mask_low})))")
    for size in (2, 4, 8):
        for length in (1, 2, 4):
            if length < size:
                result.append(f"#define SUB{size}{length}(a,b) "
                              f"((uint{length * 8}_t)((uint{size * 8}_t)(a) >> (8 * (b))))")
    return "\n".join(result) + "\n"


RUNTIME = r'''
#include <stdio.h>
#include <inttypes.h>
#include <limits.h>
typedef unsigned long long u64;
typedef signed long long i64;
typedef unsigned int u32;
_Static_assert(sizeof(void *) == 8 && sizeof(long) == 8 && sizeof(int) == 4,
               "the behavioral oracle requires an LP64 host");
_Static_assert(sizeof(double) == 8 && sizeof(float) == 4,
               "the behavioral oracle requires IEEE scalar storage widths");
_Alignas(16) static unsigned char quality_stack[16384];
static uint64_t quality_noise;
uint64_t __entry_register(const char *name) {
    if (!strcmp(name, "rsp") || !strcmp(name, "sp"))
        return (uint64_t)(uintptr_t)(quality_stack + sizeof(quality_stack) / 2);
    uint64_t value = quality_noise;
    for (; *name; ++name) value = value * 33 + (unsigned char)*name;
    return value;
}
uint64_t __undef(uint64_t address) { return quality_noise ^ address; }
void __unreachable(void) { abort(); }
#define QUALITY_MEMORY(bits) \
uint64_t __load##bits(uint64_t address) { \
    uint##bits##_t value; \
    memcpy(&value, (const void *)(uintptr_t)address, sizeof(value)); return value; \
} \
void __store##bits(uint64_t address, uint64_t value) { \
    uint##bits##_t narrowed = (uint##bits##_t)value; \
    memcpy((void *)(uintptr_t)address, &narrowed, sizeof(narrowed)); \
}
QUALITY_MEMORY(8)
QUALITY_MEMORY(16)
QUALITY_MEMORY(32)
QUALITY_MEMORY(64)
#undef QUALITY_MEMORY

extern u64 quality_reference_bench_mix(u64);
extern i64 quality_reference_bench_divide(i64);
extern int quality_reference_bench_compare(int, int);
extern u32 quality_reference_bench_fill(unsigned char *, u32, u32);
extern u32 quality_reference_bench_callback(u32 (*)(u32), u32);
extern double quality_reference_bench_dot(const double *, const double *, unsigned);

static unsigned quality_trace_count;
static uint32_t quality_trace[16];
static uint32_t quality_observer(uint32_t value) {
    if (quality_trace_count < sizeof(quality_trace) / sizeof(quality_trace[0]))
        quality_trace[quality_trace_count] = value;
    if (++quality_trace_count > 16) abort();
    return value * UINT32_C(1664525) + UINT32_C(1013904223);
}
static void quality_reset(uint64_t state) {
    quality_noise = state ^ UINT64_C(0xfedcba9876543210);
    memset(quality_stack, (int)(quality_noise & 255), sizeof(quality_stack));
}
'''


def _driver(name, emitted_name, parameters, samples, seed):
    call = emitted_name
    if name == "bench_mix":
        body = f'''
        u64 expected = quality_reference_bench_mix(x);
        u64 actual = (u64){call}(x);
        if (actual != expected) {{
            printf("QMISMATCH %u return input=%016" PRIx64 " actual=%016llx expected=%016llx\\n",
                   i, x, actual, expected); return 1;
        }}'''
    elif name == "bench_divide":
        body = f'''
        i64 input; memcpy(&input, &x, sizeof(input));
        i64 expected = quality_reference_bench_divide(input);
        i64 actual = (i64){call}(input);
        if (actual != expected) {{
            printf("QMISMATCH %u return input=%lld actual=%lld expected=%lld\\n",
                   i, input, actual, expected); return 1;
        }}'''
    elif name == "bench_compare":
        body = f'''
        uint32_t raw_x = (uint32_t)x, raw_y = i % 4 ? (uint32_t)(state >> 32) : raw_x;
        int left, right; memcpy(&left, &raw_x, sizeof(left)); memcpy(&right, &raw_y, sizeof(right));
        int expected = quality_reference_bench_compare(left, right);
        int actual = (int32_t){call}(left, right);
        if (actual != expected) {{
            printf("QMISMATCH %u return left=%d right=%d actual=%d expected=%d\\n",
                   i, left, right, actual, expected); return 1;
        }}'''
    elif name == "bench_fill":
        destination = _pointer_argument(parameters[0], "actual_data + 8")
        body = f'''
        unsigned char actual_data[80], expected_data[80];
        for (unsigned j = 0; j < sizeof(actual_data); ++j)
            actual_data[j] = expected_data[j] = (unsigned char)(state >> (j % 8) * 8);
        unsigned length = i % 65;
        uint32_t expected = quality_reference_bench_fill(expected_data + 8, length, (uint32_t)x);
        uint32_t actual = (uint32_t){call}({destination}, length, (uint32_t)x);
        if (actual != expected || memcmp(actual_data, expected_data, sizeof(actual_data))) {{
            unsigned offset = 0;
            while (offset < sizeof(actual_data) && actual_data[offset] == expected_data[offset]) ++offset;
            printf("QMISMATCH %u return_or_memory n=%u seed=%u actual=%u expected=%u offset=%u\\n",
                   i, length, (uint32_t)x, actual, expected, offset); return 1;
        }}'''
    elif name == "bench_callback":
        callback = _pointer_argument(parameters[0], "quality_observer")
        body = f'''
        uint32_t expected_trace[16];
        memset(quality_trace, 0, sizeof(quality_trace)); quality_trace_count = 0;
        uint32_t expected = quality_reference_bench_callback(quality_observer, (uint32_t)x);
        unsigned expected_count = quality_trace_count;
        memcpy(expected_trace, quality_trace, sizeof(expected_trace));
        memset(quality_trace, 0, sizeof(quality_trace)); quality_trace_count = 0;
        uint32_t actual = (uint32_t){call}({callback}, (uint32_t)x);
        if (actual != expected || quality_trace_count != expected_count
            || memcmp(expected_trace, quality_trace, sizeof(expected_trace))) {{
            printf("QMISMATCH %u return_or_calls input=%u actual=%u expected=%u calls=%u expected_calls=%u\\n",
                   i, (uint32_t)x, actual, expected, quality_trace_count, expected_count); return 1;
        }}'''
    elif name == "bench_dot":
        left = _pointer_argument(parameters[0], "actual_left")
        right = _pointer_argument(parameters[1], "actual_right")
        body = f'''
        double expected_left[16], expected_right[16], actual_left[16], actual_right[16];
        for (unsigned j = 0; j < 16; ++j) {{
            expected_left[j] = ((int)((state >> (j % 8) * 8) & 255) - 128) / 8.0;
            expected_right[j] = ((int)((x >> (j % 8) * 8) & 255) - 128) / 16.0;
        }}
        memcpy(actual_left, expected_left, sizeof(actual_left));
        memcpy(actual_right, expected_right, sizeof(actual_right));
        unsigned length = i % 17;
        double expected = quality_reference_bench_dot(expected_left, expected_right, length);
        double actual = {call}({left}, {right}, length);
        uint64_t expected_bits, actual_bits;
        memcpy(&expected_bits, &expected, sizeof(expected_bits));
        memcpy(&actual_bits, &actual, sizeof(actual_bits));
        if (actual_bits != expected_bits
            || memcmp(actual_left, expected_left, sizeof(actual_left))
            || memcmp(actual_right, expected_right, sizeof(actual_right))) {{
            printf("QMISMATCH %u return_bits_or_input_memory n=%u actual=%016" PRIx64
                   " expected=%016" PRIx64 "\\n", i, length, actual_bits, expected_bits); return 1;
        }}'''
    else:
        raise ValueError(f"unsupported oracle {name}")
    return f'''
int main(void) {{
    const uint64_t boundaries[] = {{0, 1, 2, 7, 36, 37, 38, UINT32_MAX, UINT64_MAX,
        INT64_MAX, UINT64_C(0x8000000000000000), UINT64_C(0x80000000), UINT64_C(0x7fffffff)}};
    uint64_t state = UINT64_C({seed});
    setvbuf(stdout, NULL, _IONBF, 0);
    for (unsigned i = 0; i < {samples}; ++i) {{
        state = state * UINT64_C(6364136223846793005) + UINT64_C(1442695040888963407);
        uint64_t x = i < sizeof(boundaries) / sizeof(boundaries[0]) ? boundaries[i] : state;
        quality_reset(state);
        printf("QINPUT %u x=%016" PRIx64 " state=%016" PRIx64 "\\n", i, x, state);
        {body}
        printf("QPASS %u\\n", i);
    }}
    printf("QDONE {samples}\\n");
    return 0;
}}
'''


def _source_path(case):
    for source in [case.get("source"), case.get("reference", {}).get("source"),
                   *case.get("sources", []), *case.get("build", {}).get("sources", [])]:
        if source and Path(source).is_file():
            return Path(source).resolve()
    return None


def _host_supported():
    architecture = platform.machine().lower()
    return sys.byteorder == "little" and architecture in {"x86_64", "amd64", "aarch64", "arm64"}


def _address(value):
    return int(value, 0) if isinstance(value, str) else int(value)


def _summarize(report):
    rows = report["functions"]
    counts = {}
    for row in rows:
        counts[row["status"]] = counts.get(row["status"], 0) + 1
    failures = {"compile_failed", "reference_failed", "execution_failed", "mismatch", "timed_out"}
    report["totals"] = {
        "functions": len(rows), "oracle_functions": sum(row["eligible"] for row in rows),
        "statuses": counts,
        "failed_functions": sum(row["status"] in failures for row in rows),
        "planned_samples": sum(row["planned_samples"] for row in rows),
        "executed_samples": sum(row["executed_samples"] for row in rows),
        "matched_samples": sum(row["matched_samples"] for row in rows),
        "mismatched_samples": sum(row["mismatched_samples"] for row in rows),
        "execution_failed_samples": sum(row["execution_failed_samples"] for row in rows),
        "skipped_samples": sum(row["planned_samples"] - row["executed_samples"] for row in rows),
    }
    report["status"] = "failed" if any(row["status"] in failures for row in rows) else (
        "ok" if any(row["status"] == "passed" for row in rows) else "skipped")
    return report


def run_behavior(case, adapter_result, output_dir, *, cc="cc", samples=256,
                 seed=DEFAULT_SEED, timeout=30, emitted_optimizations=("O0", "O2")):
    """Return honest per-function native oracle results; never raise for tool gaps.

    ``samples`` is the number of deterministic inputs per emitted optimization.
    Passing both O0 and O2 therefore performs twice that many comparisons. The
    sample index, seed and raw stdout are sufficient to replay any first failure.
    Functions without an explicitly supported source oracle remain ``unmeasured``.
    """
    if samples < 1 or timeout <= 0 or not 0 <= seed <= (1 << 64) - 1:
        raise ValueError("samples/timeout must be positive and seed an unsigned 64-bit integer")
    if not emitted_optimizations or any(level not in {"O0", "O1", "O2", "O3", "Os"}
                                        for level in emitted_optimizations):
        raise ValueError("at least one supported emitted optimization is required")
    output = Path(output_dir).resolve()
    output.mkdir(parents=True, exist_ok=True)
    command = _command(cc)
    reference_functions = case.get("reference", {}).get("functions", [])
    report = {"kind": "independent_source_execution", "seed": seed,
              "samples_per_optimization": samples, "emitted_optimizations": list(emitted_optimizations),
              "host_architecture": platform.machine(), "host_compiler": command,
              "functions": [], "adaptations": [
                  "caller pointer/integer argument conversions only",
                  "known scalar prelude operations and concrete host memory",
                  "Ghidra fixed-width aliases, CONCAT and SUB operations",
                  "Ghidra _func_u32_u32 names the recovered uint32(uint32) callback prototype",
                  "unused entry registers and stack bytes vary with the deterministic seed"],
              "limitations": [
                  "selected scalar C functions only; C++, vectors and aggregate ABI unmeasured",
                  "finite inputs do not prove correctness for untested inputs",
                  "floating corpus inputs are finite exact fractions; NaNs and floating exceptions unmeasured",
                  "execution compares emitted C with native source, not every original instruction form"],
              "output_dir": str(output)}
    eligible = []
    for function in reference_functions:
        oracle = function.get("oracle")
        name = function.get("name", "")
        entry = _address(function.get("entry", function.get("address", 0)))
        supported = oracle in ORACLES and name == oracle
        row = {"name": name, "entry": entry, "address": hex(entry), "oracle": oracle,
               "eligible": supported, "status": "unmeasured", "reason": "no independent source oracle",
               "planned_samples": samples * len(emitted_optimizations) if supported else 0,
               "executed_samples": 0, "matched_samples": 0, "mismatched_samples": 0,
               "execution_failed_samples": 0, "observables": [], "runs": []}
        report["functions"].append(row)
        if supported:
            row["observables"] = ORACLES[oracle]["observables"]
            eligible.append(row)
    source = _source_path(case)
    report["reference_source"] = str(source) if source else None
    if source:
        report["reference_source_sha256"] = hashlib.sha256(source.read_bytes()).hexdigest()
    recorded_hashes = case.get("build", {}).get("source_sha256", {})
    expected_hash = (recorded_hashes.get(str(source)) if isinstance(recorded_hashes, dict)
                     else recorded_hashes) if source else None
    report["source_pin_status"] = "matched" if expected_hash == report.get("reference_source_sha256") and expected_hash else "unavailable"
    if expected_hash and expected_hash != report["reference_source_sha256"]:
        report["source_pin_status"] = "mismatch"
        for row in eligible:
            row.update(status="reference_failed", reason="original source hash differs from the binary build record")
        return _summarize(report)
    reason = None
    if not _host_supported():
        reason = "requires a little-endian x86-64 or AArch64 LP64 host"
    elif not shutil.which(command[0]):
        reason = f"host compiler unavailable: {command[0]}"
    elif not source:
        reason = "original source is unavailable"
    elif case.get("language", "c").lower() not in {"c", "c11", "gnu11"}:
        reason = "only C source oracles are executable"
    if reason:
        for row in eligible:
            row.update(status="skipped", reason=reason)
        return _summarize(report)
    if not eligible:
        return _summarize(report)

    version = _run([*command, "--version"], output / "compiler-version", timeout)
    report["host_compiler_version"] = version["stdout"].splitlines()[:1]
    flags = ["-std=c11", "-ffp-contract=off", "-Werror=implicit-function-declaration"]
    names = {function["name"] for function in reference_functions
             if IDENTIFIER.fullmatch(function.get("name", ""))}
    names.update(ORACLES)
    names.add("entry")
    reference = output / "reference.o"
    compilation = _run([*command, *flags, "-O2", "-DQUALITY_REFERENCE",
                        *[f"-D{name}=quality_reference_{name}" for name in sorted(names)],
                        "-c", source, "-o", reference], output / "reference-compile", timeout)
    if compilation["returncode"] != 0 or compilation["timed_out"]:
        for row in eligible:
            row.update(status="reference_failed", reason="independent original-source compilation failed")
        return _summarize(report)
    outputs = adapter_result.get("functions", {})
    prelude = (ROOT / "ir" / "prelude.h").read_text()
    for row in eligible:
        name = row["name"]
        result = outputs.get(row["address"], outputs.get(row["entry"]))
        if not result or result.get("status") != "ok":
            row.update(status="skipped", reason="no successful exact-entry decompilation")
            continue
        text = result.get("text")
        if text is None and result.get("text_path"):
            try:
                text = Path(result["text_path"]).read_text()
            except OSError:
                text = None
        if not text:
            row.update(status="skipped", reason="emitted C unavailable")
            continue
        if any(key in result and result[key] is None for key in ("unknown_effects", "opaque_effects")):
            row.update(status="skipped", reason="instruction effects could not be classified")
            continue
        match = UNKNOWN.search(text)
        if match or result.get("unknown_effects") or result.get("opaque_effects"):
            row.update(status="skipped", reason="unknown effects cannot be executed safely",
                       unknown_marker=match[0] if match else None)
            continue
        try:
            emitted_name, return_type, parameters = _signature(text, name)
        except ValueError as error:
            row.update(status="skipped", reason=f"unsupported emitted signature: {error}")
            continue
        if len(parameters) != ORACLES[name]["parameters"] or any("..." in item for item in parameters):
            row.update(status="skipped", reason="recovered parameter count does not match source oracle")
            continue
        if name == "bench_dot" and return_type.strip() != "double":
            row.update(status="skipped", reason="floating result lacks a supported double return signature")
            continue
        directory = output / name
        directory.mkdir(exist_ok=True)
        code_path = directory / "oracle.c"
        code_path.write_text(prelude + "\n" + _ghidra_prelude() + RUNTIME + "\n" + text + "\n" +
                             _driver(name, emitted_name, parameters, samples, seed))
        row.update(status="passed", reason=None, emitted_name=emitted_name, emitted_signature=return_type,
                   source_sha256=hashlib.sha256(text.encode()).hexdigest(), harness=str(code_path))
        for level in emitted_optimizations:
            executable = directory / ("oracle-" + level)
            compiled = _run([*command, *flags, "-" + level, code_path, reference, "-lm", "-o", executable],
                            directory / ("compile-" + level), timeout)
            run = {"optimization": level, "planned_samples": samples, "executed_samples": 0,
                   "matched_samples": 0, "mismatched_samples": 0, "execution_failed_samples": 0,
                   "compile_wall_seconds": compiled["wall_seconds"],
                   "compile_returncode": compiled["returncode"], "output_dir": str(directory)}
            row["runs"].append(run)
            if compiled["returncode"] != 0 or compiled["timed_out"]:
                run["status"] = "timed_out" if compiled["timed_out"] else "compile_failed"
                run["reason"] = "emitted C did not compile without missing or unknown implementations"
            else:
                executed = _run([executable], directory / ("run-" + level), timeout)
                matched = [int(index) for index in re.findall(r"^QPASS (\d+)$", executed["stdout"], re.M)]
                started = [int(index) for index in re.findall(r"^QINPUT (\d+) ", executed["stdout"], re.M)]
                run.update(executed_samples=len(started), matched_samples=len(matched),
                           execution_wall_seconds=executed["wall_seconds"], returncode=executed["returncode"])
                failures = re.findall(r"^QMISMATCH (\d+) (.*)$", executed["stdout"], re.M)
                run["mismatched_samples"] = len(failures)
                run["execution_failed_samples"] = max(0, len(started) - len(matched) - len(failures))
                if failures:
                    run.update(status="mismatch", first_failure={"sample": int(failures[0][0]),
                               "detail": failures[0][1], "seed": seed})
                elif executed["timed_out"]:
                    run.update(status="timed_out", reason="oracle execution timed out")
                elif executed["returncode"] != 0:
                    run.update(status="execution_failed", reason="oracle execution crashed or exited unsuccessfully")
                elif matched != list(range(samples)) or started != list(range(samples)) or (
                        f"QDONE {samples}" not in executed["stdout"].splitlines()):
                    run.update(status="execution_failed", reason="incomplete or invalid sample accounting")
                else:
                    run["status"] = "passed"
            row["executed_samples"] += run["executed_samples"]
            row["matched_samples"] += run["matched_samples"]
            row["mismatched_samples"] += run["mismatched_samples"]
            row["execution_failed_samples"] += run["execution_failed_samples"]
            if run["status"] != "passed":
                row["status"] = run["status"]
                row["reason"] = run.get("reason", "emitted behavior differs from native source")
                if run.get("first_failure") and "first_failure" not in row:
                    row["first_failure"] = run["first_failure"]
    return _summarize(report)
