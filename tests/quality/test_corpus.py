"""Reference-integrity tests; decompiler output is never an input to truth."""

import copy
import json
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile
import unittest

import corpus


class CorpusTests(unittest.TestCase):
    def test_full_matrix_records_diversity_without_assuming_tools(self):
        cases = corpus.matrix("full")
        self.assertEqual({case["architecture"] for case in cases}, {"x86_64", "aarch64"})
        self.assertEqual({case["format"] for case in cases}, {"elf", "pe", "macho"})
        self.assertEqual({case["compiler"] for case in cases}, {"gcc", "clang"})
        self.assertEqual({case["language"] for case in cases}, {"c", "c++"})
        self.assertTrue({"O0", "O2", "O3"} <= {case["opt"] for case in cases})
        self.assertTrue({"upstream-c", "upstream-cpp", "scale"} <= {case["family"] for case in cases})
        self.assertEqual(len(cases), len({case["id"] for case in cases}))

    def test_missing_tools_are_explicit_skips(self):
        missing = {key: "quality-test-no-such-compiler" for key in ("gcc", "gcc_cxx", "clang", "clang_cxx")}
        with tempfile.TemporaryDirectory() as temporary:
            report = corpus.build_corpus(temporary, compilers=missing)
        self.assertEqual(report["cases"], [])
        self.assertEqual(report["failures"], [])
        self.assertEqual(len(report["skipped"]), len(corpus.matrix()))
        self.assertTrue(all(row["reason"].startswith("compiler unavailable") for row in report["skipped"]))

    def test_truncated_metadata_is_rejected(self):
        with tempfile.TemporaryDirectory() as temporary:
            binary = Path(temporary) / "short.elf"
            binary.write_bytes(b"\x7fELF\x02\x01")
            with self.assertRaises(corpus.CorpusError):
                corpus.read_reference(binary)

    @unittest.skipUnless(shutil.which("gcc") and shutil.which("nm") and corpus.host_architecture() in corpus.ARCHITECTURES,
                         "native GCC and nm are required")
    def test_real_elf_symbols_match_independent_nm_and_stripped_twin(self):
        # This integration check deliberately compares two independently written
        # symbol readers, including local helpers and function extents.
        with tempfile.TemporaryDirectory() as temporary:
            report = corpus.build_corpus(temporary, compilers={
                "gcc_cxx": "quality-test-no-cxx", "clang": "quality-test-no-clang", "clang_cxx": "quality-test-no-clang-cxx"})
            self.assertEqual(report["failures"], [])
            debug = next(case for case in report["cases"] if case["opt"] == "O2" and case["symbols"] == "debug")
            symbols = subprocess.check_output(["nm", "--defined-only", "-S", debug["binary"]], text=True)
            expected = {}
            for line in symbols.splitlines():
                fields = line.split()
                if len(fields) == 4 and fields[2].lower() == "t":
                    address, size, _, name = fields
                    expected[name] = (int(address, 16), int(size, 16))
            actual = {row["name"]: (row["entry"], row["size"] or 0) for row in debug["reference"]["functions"]}
            self.assertEqual(actual, expected)
            self.assertFalse(debug["reference"]["complete"])
            self.assertEqual(sum(bool(row.get("oracle")) for row in debug["reference"]["functions"]), 6)
            self.assertIn("entry", actual)
            self.assertEqual(sum(row["selected"] for row in debug["reference"]["functions"]), 21)
            twins = [case for case in report["cases"] if case["opt"] == "O2" and case["symbols"] == "stripped"]
            if twins:
                self.assertEqual(twins[0]["reference"], debug["reference"])
                self.assertNotEqual(twins[0]["sha256"], debug["sha256"])
                with self.assertRaises(corpus.CorpusError):
                    corpus.read_reference(twins[0]["binary"])
            reloaded = corpus.load_manifest(Path(temporary) / "corpus.json")
            self.assertEqual(len(reloaded["cases"]), len(report["cases"]))

    def test_pe_exports_do_not_invent_function_sizes(self):
        # A PE export carries an entry, not a body extent. The next symbol's
        # address must never be used to fill that evidence gap.
        data = bytearray(0x600)
        data[:2] = b"MZ"
        struct.pack_into("<I", data, 0x3c, 0x80)
        data[0x80:0x84] = b"PE\0\0"
        struct.pack_into("<HHIIIHH", data, 0x84, 0x8664, 1, 0, 0, 0, 240, 2)
        optional = 0x98
        struct.pack_into("<H", data, optional, 0x20b)
        struct.pack_into("<Q", data, optional + 24, 0x140000000)
        struct.pack_into("<II", data, optional + 112, 0x1100, 0x80)
        struct.pack_into("<8sIIIIIIHHI", data, optional + 240,
                         b".text\0\0\0", 0x400, 0x1000, 0x400, 0x200, 0, 0, 0, 0, 0x60000020)
        struct.pack_into("<IIHHIIIIIII", data, 0x300, 0, 0, 0, 0, 0, 1, 2, 2, 0x1140, 0x1148, 0x1150)
        struct.pack_into("<II", data, 0x340, 0x1000, 0x1020)
        struct.pack_into("<II", data, 0x348, 0x1160, 0x116a)
        struct.pack_into("<HH", data, 0x350, 0, 1)
        data[0x360:0x36a] = b"bench_one\0"
        data[0x36a:0x374] = b"bench_two\0"
        with tempfile.TemporaryDirectory() as temporary:
            binary = Path(temporary) / "exports.exe"
            binary.write_bytes(data)
            result = corpus.read_reference(binary)
        self.assertEqual(result["format"], "pe")
        self.assertEqual([row["entry"] for row in result["reference"]["functions"]], [0x140001000, 0x140001020])
        self.assertTrue(all(row["size"] is None and row["ranges"] == [] for row in result["reference"]["functions"]))

    def test_manifest_hash_identity_range_and_path_rejections(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            binary = root / "binary"
            header = bytearray(64)
            header[:6] = b"\x7fELF\x02\x01"
            struct.pack_into("<H", header, 18, 62)
            binary.write_bytes(header)
            valid = {"schema_version": 1, "cases": [{"id": "external", "binary": "binary",
                "sha256": corpus.sha256(binary), "architecture": "x86_64", "format": "elf",
                "reference": {"source": "independently reviewed listing", "complete": False,
                    "functions": [{"name": "f", "entry": "0x1000", "ranges": [[4096, 4100]],
                                   "cfg": {"complete": True, "edges": []}}]}}]}
            path = root / "manifest.json"
            path.write_text(json.dumps(valid))
            loaded = corpus.load_manifest(path)
            self.assertEqual(loaded["cases"][0]["reference"]["functions"][0]["entry"], 4096)
            self.assertEqual(loaded["cases"][0]["reference"]["functions"][0]["cfg"], {"complete": True, "edges": []})
            changes = [
                lambda row: row.update(sha256="0" * 64),
                lambda row: row.update(architecture="aarch64"),
                lambda row: row.update(id="../outside"),
                lambda row: row["reference"].update(complete="true"),
                lambda row: row["reference"]["functions"][0].update(ranges=[[4096, 4096]]),
                lambda row: row["reference"]["functions"][0].update(ranges=[[4096, 4100], [4098, 4102]]),
                lambda row: row["reference"]["functions"][0].update(entry=True),
            ]
            for change in changes:
                with self.subTest(change=change):
                    invalid = copy.deepcopy(valid)
                    change(invalid["cases"][0])
                    path.write_text(json.dumps(invalid))
                    with self.assertRaises(corpus.CorpusError):
                        corpus.load_manifest(path)

    def test_macho_function_starts_exclude_interior_labels(self):
        data = bytearray(0x400)
        struct.pack_into("<IIIIIIII", data, 0, 0xfeedfacf, 0x1000007, 3, 2, 3, 152 + 24 + 16, 0, 0)
        base = 0x100000000
        struct.pack_into("<II16sQQQQiiII", data, 32, 0x19, 152, b"__TEXT", base, 4096, 0, 1024, 7, 5, 1, 0)
        struct.pack_into("<16s16sQQIIIIIIII", data, 104, b"__text", b"__TEXT", base + 0x200, 0x30,
                         0x200, 4, 0, 0, 0x80000400, 0, 0, 0)
        strings = b"\0_bench_one\0Linterior\0_bench_two\0"
        struct.pack_into("<IIIIII", data, 184, 2, 24, 0x300, 3, 0x350, len(strings))
        struct.pack_into("<IIII", data, 208, 0x26, 16, 0x390, 4)
        struct.pack_into("<IBBHQ", data, 0x300, 1, 0x0f, 1, 0, base + 0x200)
        struct.pack_into("<IBBHQ", data, 0x310, 12, 0x0e, 1, 0, base + 0x204)
        struct.pack_into("<IBBHQ", data, 0x320, 22, 0x0f, 1, 0, base + 0x220)
        data[0x350:0x350 + len(strings)] = strings
        data[0x390:0x394] = b"\x80\x04\x20\x00"
        with tempfile.TemporaryDirectory() as temporary:
            binary = Path(temporary) / "functions.macho"
            binary.write_bytes(data)
            result = corpus.read_reference(binary)
        functions = result["reference"]["functions"]
        self.assertEqual([row["name"] for row in functions], ["bench_one", "bench_two"])
        self.assertTrue(all(row["size"] is None and row["ranges"] == [] for row in functions))


if __name__ == "__main__":
    unittest.main()
