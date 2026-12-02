"""Validate authored ground truth using ELF tools and independent branch reads.

These checks validate the benchmark's answer key, not either decompiler. GNU
objdump supplies the x86 instruction boundaries and branch destinations. ARM64
branch immediates are read from bytes and checked against explicit CFG offsets.
"""

import hashlib
import importlib.util
from pathlib import Path
import re
import shutil
import struct
import subprocess
import tempfile
import unittest


HERE = Path(__file__).resolve().parent
SPEC = importlib.util.spec_from_file_location("quality_flow", HERE / "flow.py")
flow = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(flow)


def _x86_objdump():
    for name in ("x86_64-linux-gnu-objdump", "objdump", "gobjdump"):
        command = shutil.which(name)
        if command:
            try:
                result = subprocess.run([command, "-i"], capture_output=True, text=True, timeout=10)
            except (OSError, subprocess.TimeoutExpired):
                continue
            if result.returncode == 0 and "elf64-x86-64" in result.stdout:
                return command
    return None


X86_OBJDUMP = _x86_objdump()


def _load_segments(binary):
    data = Path(binary).read_bytes()
    phoff = int.from_bytes(data[32:40], "little")
    entsize = int.from_bytes(data[54:56], "little")
    count = int.from_bytes(data[56:58], "little")
    segments = []
    for index in range(count):
        kind, flags, offset, address, _, filesz, memsz, _ = struct.unpack_from(
            "<IIQQQQQQ", data, phoff + index * entsize)
        if kind == 1:
            segments.append({"address": address, "offset": offset, "filesz": filesz,
                             "memsz": memsz, "flags": flags,
                             "data": data[offset:offset + filesz]})
    return segments


def _bytes_at(segments, address, size):
    for segment in segments:
        start = segment["address"]
        if start <= address and address + size <= start + segment["filesz"]:
            return segment["data"][address - start:address - start + size]
    raise AssertionError(f"0x{address:x}+{size} is not file-backed")


def _edges(function):
    return {(int(row["from"], 16), int(row["to"], 16)) for row in function["cfg"]["edges"]}


def _signed(value, bits):
    sign = 1 << (bits - 1)
    return (value ^ sign) - sign


def _arm_branch(address, word):
    if word & 0x7C000000 == 0x14000000:
        return address + 4 * _signed(word & 0x03FFFFFF, 26)
    if word & 0xFF000010 == 0x54000000 or word & 0x7E000000 == 0x34000000:
        return address + 4 * _signed((word >> 5) & 0x7FFFF, 19)
    raise AssertionError(f"0x{word:08x} at 0x{address:x} is not a fixture branch")


class FlowTruthTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.cases = flow.build_flow_corpus(self.root / "first")

    def case(self, architecture, symbols="symbols"):
        return next(case for case in self.cases
                    if case["architecture"] == architecture and case["symbols"] == symbols)

    def test_elf_headers_mappings_and_reference_bodies(self):
        for case in self.cases:
            with self.subTest(case=case["id"]):
                data = Path(case["binary"]).read_bytes()
                self.assertEqual(data[:7], b"\x7fELF\x02\x01\x01")
                self.assertEqual(int.from_bytes(data[16:18], "little"), 2)
                self.assertEqual(int.from_bytes(data[18:20], "little"),
                                 62 if case["architecture"] == "x86_64" else 183)
                functions = case["reference"]["functions"]
                self.assertEqual(int.from_bytes(data[24:32], "little"), functions[0]["entry"])
                self.assertTrue(case["reference"]["complete"])
                self.assertEqual(case["sha256"], hashlib.sha256(data).hexdigest())
                segments = _load_segments(case["binary"])
                self.assertEqual(len(segments), 2)
                self.assertEqual([segment["flags"] for segment in segments], [5, 4])
                for segment in segments:
                    self.assertEqual(len(segment["data"]), segment["filesz"])
                    self.assertEqual(segment["memsz"], segment["filesz"])
                previous_end = 0
                for function in functions:
                    start, end = function["ranges"][0]
                    self.assertEqual(start, function["entry"])
                    self.assertEqual(end - start, function["size"])
                    self.assertGreaterEqual(start, previous_end)
                    previous_end = end
                    body = _bytes_at(segments, start, function["size"])
                    self.assertEqual(len(body), function["size"])
                    self.assertTrue(any(body))
                    if case["architecture"] == "aarch64":
                        self.assertEqual(len(body) % 4, 0)
                        self.assertEqual(start % 4, 0)
                        last = int.from_bytes(body[-4:], "little")
                        self.assertTrue(last == 0xD65F03C0 or last & 0xFC000000 == 0x14000000)
                    else:
                        self.assertTrue(body[-1] == 0xC3 or body[0] == 0xE9)

    def test_stripping_preserves_executable_and_readonly_payload(self):
        for architecture in ("x86_64", "aarch64"):
            original, stripped = self.case(architecture), self.case(architecture, "stripped")
            before, after = _load_segments(original["binary"]), _load_segments(stripped["binary"])
            for left, right in zip(before, after):
                self.assertEqual({key: value for key, value in left.items() if key != "data"},
                                 {key: value for key, value in right.items() if key != "data"})
            # The first segment includes ELF headers whose section offsets and
            # counts necessarily differ. Compare executable bytes after them.
            text_offset = original["reference"]["functions"][0]["entry"] - before[0]["address"]
            self.assertEqual(before[0]["data"][text_offset:], after[0]["data"][text_offset:])
            self.assertEqual(before[1]["data"], after[1]["data"])
            self.assertEqual(original["reference"], stripped["reference"])

    def test_generation_is_reproducible_across_output_directories(self):
        other = flow.build_flow_corpus(self.root / "second")
        self.assertEqual([(case["id"], case["sha256"], case["reference"]) for case in self.cases],
                         [(case["id"], case["sha256"], case["reference"]) for case in other])

    @unittest.skipUnless(shutil.which("readelf"), "requires independent ELF inspector")
    def test_readelf_agrees_with_all_symbol_entries_and_sizes(self):
        for case in self.cases:
            with self.subTest(case=case["id"]):
                result = subprocess.run(["readelf", "-sW", case["binary"]], capture_output=True,
                                        text=True, check=True, timeout=10)
                self.assertEqual(result.stderr, "")
                actual = {match[3]: (int(match[1], 16), int(match[2])) for match in re.finditer(
                    r"^\s*\d+:\s+([0-9a-fA-F]+)\s+(\d+)\s+FUNC\s+GLOBAL\s+DEFAULT\s+\d+\s+(\S+)\s*$",
                    result.stdout, re.M)}
                expected = ({function["name"]: (function["entry"], function["size"])
                             for function in case["reference"]["functions"]}
                            if case["symbols"] == "symbols" else {})
                self.assertEqual(actual, expected)

    def test_arm64_branch_immediates_match_explicit_graph_offsets(self):
        case = self.case("aarch64")
        segments = _load_segments(case["binary"])
        functions = {function["name"]: function for function in case["reference"]["functions"]}
        # Destinations below come from the intended block layout, not the fixture
        # builder's symbolic label or fixup dictionaries.
        branch_offsets = {
            "flow_branch": {4: 16},
            "flow_loop": {4: 20, 16: 8},
            "flow_irreducible": {4: 12, 8: 20, 16: 28, 24: 12},
        }
        graph_offsets = {
            "flow_branch": {(0, 8), (0, 16)},
            "flow_loop": {(0, 8), (0, 20), (8, 8), (8, 20)},
            "flow_irreducible": {(0, 12), (0, 8), (8, 20), (12, 28),
                                 (12, 20), (20, 12), (20, 28)},
        }
        for name, jumps in branch_offsets.items():
            function = functions[name]
            base = function["entry"]
            for offset, target in jumps.items():
                word = int.from_bytes(_bytes_at(segments, base + offset, 4), "little")
                self.assertEqual(_arm_branch(base + offset, word), base + target)
            self.assertEqual(_edges(function), {(base + a, base + b) for a, b in graph_offsets[name]})
        tail = functions["flow_tail"]
        word = int.from_bytes(_bytes_at(segments, tail["entry"], 4), "little")
        self.assertEqual(_arm_branch(tail["entry"], word), functions["flow_branch"]["entry"])
        self.assertEqual(_edges(tail), {(tail["entry"], functions["flow_branch"]["entry"])})

    def test_arm64_address_taken_reference_is_an_adr_and_pointer(self):
        case = self.case("aarch64")
        segments = _load_segments(case["binary"])
        functions = {function["name"]: function for function in case["reference"]["functions"]}
        entry = functions["flow_entry"]
        target = functions["flow_address_taken"]["entry"]
        words = [int.from_bytes(_bytes_at(segments, entry["entry"] + offset, 4), "little")
                 for offset in range(0, entry["size"], 4)]
        references = []
        for index, word in enumerate(words):
            if word & 0x9F000000 == 0x10000000:
                immediate = _signed((((word >> 5) & 0x7FFFF) << 2) | ((word >> 29) & 3), 21)
                references.append(entry["entry"] + index * 4 + immediate)
                self.assertEqual(words[index + 1], 0xD63F0000)  # blr x0
        self.assertEqual(references, [target])
        self.assertEqual(int.from_bytes(segments[1]["data"][:8], "little"), target)
        direct_calls = {_arm_branch(entry["entry"] + index * 4, word)
                        for index, word in enumerate(words) if word & 0xFC000000 == 0x94000000}
        self.assertNotIn(target, direct_calls)

    @unittest.skipUnless(X86_OBJDUMP, "requires independent objdump with x86-64 support")
    def test_objdump_cfg_and_switch_table_agree_with_x86_answer_key(self):
        case = self.case("x86_64")
        segments = _load_segments(case["binary"])
        listing = subprocess.check_output([X86_OBJDUMP, "-d", case["binary"]], text=True, timeout=10)
        instructions = {}
        for line in listing.splitlines():
            match = re.match(r"\s*([0-9a-fA-F]+):\s*((?:[0-9a-fA-F]{2}\s+)+)\s*([a-zA-Z].*)$", line)
            if match:
                instructions[int(match[1], 16)] = (len(match[2].split()), match[3].strip())
        for function in case["reference"]["functions"]:
            base, end = function["entry"], function["entry"] + function["size"]
            rows = {address: row for address, row in instructions.items() if base <= address < end}
            cursor = base
            while cursor < end:
                self.assertIn(cursor, rows, function["name"])
                cursor += rows[cursor][0]
            self.assertEqual(cursor, end)
            if "cfg" not in function:
                continue
            starts = {base}
            jumps = {}
            for address, (size, assembly) in rows.items():
                mnemonic = assembly.split()[0]
                if mnemonic.startswith("j"):
                    target = re.match(r"\w+\s+([0-9a-fA-F]+)(?:\s|$)", assembly)
                    targets = {int(target[1], 16)} if target else set()
                    if mnemonic == "jmp" and not target:
                        self.assertEqual(function["name"], "flow_switch")
                        table = segments[1]
                        targets = {table["address"] + int.from_bytes(table["data"][i:i + 4], "little", signed=True)
                                   for i in (0, 4, 8)}
                    if mnemonic != "jmp":
                        targets.add(address + size)
                    jumps[address] = targets
                    starts.update(target for target in targets if base <= target < end)
            found_edges = set()
            for site, targets in jumps.items():
                block_start = max(start for start in starts if start <= site)
                found_edges.update((block_start, target) for target in targets)
            self.assertEqual(found_edges, _edges(function), function["name"])
            if function["name"] == "flow_switch":
                # Bounds are checked in EDI, so the RDI table index must have
                # its upper bits cleared before an exact three-target claim.
                self.assertEqual(_bytes_at(segments, base, 2), b"\x89\xff")


if __name__ == "__main__":
    unittest.main()
