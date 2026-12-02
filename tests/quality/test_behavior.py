"""Regression checks for honest source-oracle execution and accounting."""

import importlib.util
from pathlib import Path
import shutil
import sys
import tempfile
import unittest


HERE = Path(__file__).resolve().parent
SPEC = importlib.util.spec_from_file_location("quality_behavior", HERE / "behavior.py")
behavior = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(behavior)


@unittest.skipUnless(shutil.which("cc") and behavior._host_supported(), "requires a native C compiler")
class BehaviorTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.output = Path(self.temporary.name)
        self.source = HERE / "corpus" / "core.c"
        self.case = {
            "id": "oracle-test", "source": str(self.source), "language": "c",
            "reference": {"functions": [
                {"name": name, "entry": 0x1000 + index * 0x100, "oracle": name}
                for index, name in enumerate(behavior.ORACLES)
            ]},
        }
        text = self.source.read_text()
        self.functions = {}
        for function in self.case["reference"]["functions"]:
            name = function["name"]
            start = text.index("NOINLINE", text.rfind("\n", 0, text.index(name + "(")))
            opening = text.index("{", start)
            depth, end = 1, opening + 1
            while depth:
                depth += (text[end] == "{") - (text[end] == "}")
                end += 1
            self.functions[hex(function["entry"])] = {
                "status": "ok", "text": text[start:end].replace("NOINLINE ", "", 1),
                "unknown_effects": 0,
            }

    def run_oracle(self, names=None, **kwargs):
        case = dict(self.case)
        if names is not None:
            case["reference"] = {"functions": [function for function in self.case["reference"]["functions"]
                                                 if function["name"] in names]}
        return behavior.run_behavior(case, {"tool": "test", "functions": self.functions}, self.output,
                                     samples=72, emitted_optimizations=("O0",), **kwargs)

    def function(self, name):
        row = next(function for function in self.case["reference"]["functions"] if function["name"] == name)
        return self.functions[hex(row["entry"])]

    def test_native_oracle_covers_all_six_functions_and_both_emitted_optimizations(self):
        report = behavior.run_behavior(self.case, {"functions": self.functions}, self.output, samples=72)
        self.assertEqual(report["status"], "ok", report)
        self.assertEqual(report["totals"]["statuses"], {"passed": 6})
        self.assertEqual(report["totals"]["matched_samples"], 6 * 72 * 2)
        self.assertEqual(report["totals"]["skipped_samples"], 0)
        for row in report["functions"]:
            self.assertEqual(len(row["runs"]), 2)
            self.assertTrue(Path(row["harness"]).is_file())

    def test_wrong_return_is_a_mismatch_with_replayable_sample(self):
        self.function("bench_mix")["text"] = "u64 bench_mix(u64 value) { return 1; }"
        report = self.run_oracle(["bench_mix"])
        row = report["functions"][0]
        self.assertEqual(row["status"], "mismatch")
        self.assertEqual(row["first_failure"]["sample"], 0)
        self.assertEqual(row["first_failure"]["seed"], behavior.DEFAULT_SEED)
        self.assertEqual(row["executed_samples"], 1)
        self.assertEqual(row["matched_samples"], 0)
        self.assertEqual(row["mismatched_samples"], 1)
        self.assertEqual(report["totals"]["mismatched_samples"], 1)
        self.assertEqual(report["totals"]["skipped_samples"], 71)

    def test_memory_canary_is_checked_even_when_return_is_correct(self):
        output = self.function("bench_fill")
        output["text"] = output["text"].replace("return checksum;", "dst[n] ^= 1; return checksum;")
        row = self.run_oracle(["bench_fill"])["functions"][0]
        self.assertEqual(row["status"], "mismatch")
        self.assertIn("return_or_memory", row["first_failure"]["detail"])

    def test_call_trace_is_checked_even_when_return_is_correct(self):
        output = self.function("bench_callback")
        output["text"] = output["text"].replace("return callback(first ^ 9U) + first;",
            "u32 result = callback(first ^ 9U) + first; callback(value); return result;")
        row = self.run_oracle(["bench_callback"])["functions"][0]
        self.assertEqual(row["status"], "mismatch")
        self.assertIn("calls=3 expected_calls=2", row["first_failure"]["detail"])

    def test_unknown_effects_are_skipped_without_stub_or_execution(self):
        self.function("bench_mix")["text"] = 'u64 bench_mix(u64 x) { __unknown("x87"); return x; }'
        row = self.run_oracle(["bench_mix"])["functions"][0]
        self.assertEqual(row["status"], "skipped")
        self.assertEqual(row["executed_samples"], 0)
        self.assertEqual(row["planned_samples"], 72)
        self.assertIn("unknown effects", row["reason"])
        self.assertNotIn("harness", row)

    def test_opaque_effects_are_skipped_even_without_unknown_text(self):
        self.function("bench_mix")["opaque_effects"] = 1
        row = self.run_oracle(["bench_mix"])["functions"][0]
        self.assertEqual(row["status"], "skipped")
        self.assertEqual(row["executed_samples"], 0)

    def test_unavailable_effect_classification_is_not_known_zero(self):
        self.function("bench_mix")["unknown_effects"] = None
        row = self.run_oracle(["bench_mix"])["functions"][0]
        self.assertEqual(row["status"], "skipped")
        self.assertEqual(row["executed_samples"], 0)
        self.assertIn("could not be classified", row["reason"])

    def test_original_source_must_match_build_digest(self):
        self.case["build"] = {"source_sha256": {str(self.source): "0" * 64}}
        report = self.run_oracle(["bench_mix"])
        self.assertEqual(report["source_pin_status"], "mismatch")
        self.assertEqual(report["functions"][0]["status"], "reference_failed")
        self.assertEqual(report["totals"]["matched_samples"], 0)
        self.assertFalse((self.output / "reference.o").exists())

    def test_missing_external_implementation_is_compile_failure(self):
        self.function("bench_mix")["text"] = "u64 bench_mix(u64 x) { return external_function(x); }"
        row = self.run_oracle(["bench_mix"])["functions"][0]
        self.assertEqual(row["status"], "compile_failed")
        self.assertEqual(row["executed_samples"], 0)

    def test_stripped_function_and_ghidra_aliases_are_executable(self):
        self.function("bench_compare")["text"] = (
            "undefined4 FUN_00101200(int param_1, int param_2) {"
            " return (uint)(param_1 > param_2) - (uint)(param_1 < param_2); }")
        row = self.run_oracle(["bench_compare"])["functions"][0]
        self.assertEqual(row["status"], "passed", row)
        self.assertEqual(row["emitted_name"], "FUN_00101200")

    def test_ghidra_debug_callback_typedef_preserves_real_calls(self):
        output = self.function("bench_callback")
        output["text"] = output["text"].replace("u32 (*callback)(u32)", "_func_u32_u32 *callback")
        row = self.run_oracle(["bench_callback"])["functions"][0]
        self.assertEqual(row["status"], "passed", row)
        self.assertEqual(row["matched_samples"], 72)
        self.assertIn("ordered_calls", row["observables"])

    def test_wrong_prototype_and_unmeasured_functions_are_not_successes(self):
        self.function("bench_dot")["text"] = "uint64_t bench_dot(void *x, void *y, unsigned n) { return n; }"
        self.case["reference"]["functions"].append({"name": "bench_unmeasured", "entry": 0x2000})
        report = self.run_oracle(["bench_dot", "bench_unmeasured"])
        self.assertEqual([row["status"] for row in report["functions"]], ["skipped", "unmeasured"])
        self.assertEqual(report["totals"]["matched_samples"], 0)
        self.assertEqual(report["totals"]["oracle_functions"], 1)

    def test_unavailable_compiler_preserves_planned_denominator(self):
        report = self.run_oracle(["bench_mix"], cc="quality-compiler-does-not-exist")
        self.assertEqual(report["status"], "skipped")
        self.assertEqual(report["totals"]["planned_samples"], 72)
        self.assertEqual(report["totals"]["skipped_samples"], 72)

    def test_timeout_kills_execution_and_does_not_count_success(self):
        self.function("bench_mix")["text"] = "u64 bench_mix(u64 x) { for (;;) {} }"
        row = self.run_oracle(["bench_mix"], timeout=0.5)["functions"][0]
        self.assertEqual(row["status"], "timed_out", row)
        self.assertEqual(row["matched_samples"], 0)
        self.assertEqual(row["executed_samples"], 1)
        self.assertEqual(row["mismatched_samples"], 0)
        self.assertEqual(row["execution_failed_samples"], 1)


class ProtocolTests(unittest.TestCase):
    def test_nested_callback_signature_keeps_one_parameter(self):
        name, result, parameters = behavior._signature(
            "u32 callback(u32 (*fn)(u32, u32), u32 x) { return fn(x,x); }", "callback")
        self.assertEqual(name, "callback")
        self.assertEqual(result, "u32")
        self.assertEqual(len(parameters), 2)

    def test_invalid_workload_configuration_is_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            for options in ({"samples": 0}, {"seed": -1}, {"timeout": 0}, {"emitted_optimizations": ()}):
                with self.subTest(options=options), self.assertRaises(ValueError):
                    behavior.run_behavior({}, {}, directory, **options)


if __name__ == "__main__":
    unittest.main()
