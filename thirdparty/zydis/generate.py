#!/usr/bin/env python3
"""Regenerate the pinned decoder-only amalgamation from a checked-out Zydis tree.

Usage: python3 generate.py /path/to/zydis
The upstream checkout must include the pinned Zycore submodule. This script is
only needed when refreshing the vendor source, not when building the V project.
"""
import importlib.util
from pathlib import Path
import shutil
import subprocess
import sys

ZYDIS_REV = "a2278f1d254e492f6a6b39f6cb5d1f5d515659dc"
ZYCORE_REV = "0b2432ced0884fd152b471d97ecf0258ff4d859f"


def revision(path):
    return subprocess.check_output(["git", "-C", str(path), "rev-parse", "HEAD"], text=True).strip()


def main():
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    root = Path(sys.argv[1]).resolve()
    if revision(root) != ZYDIS_REV or revision(root / "dependencies/zycore") != ZYCORE_REV:
        raise SystemExit("The Zydis and Zycore checkouts must match the pinned revisions.")
    spec = importlib.util.spec_from_file_location("zydis_amalgamate", root / "assets/amalgamate.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    upstream_find = module.find_files

    def decoder_files(pattern, root_dir):
        return [p for p in upstream_find(pattern, root_dir)
                if p.name not in {"Encoder.c", "EncoderData.c", "Segment.c"}]

    module.find_files = decoder_files
    module.main()
    destination = Path(__file__).resolve().parent
    for name in ("Zydis.c", "Zydis.h"):
        source = (root / "amalgamated-dist" / name).read_text()
        (destination / name).write_text(source.replace(str(root), "zydis-4.1.1"))
    shutil.copyfile(root / "LICENSE", destination / "LICENSE")
    shutil.copyfile(root / "dependencies/zycore/LICENSE", destination / "ZYCORE_LICENSE")


if __name__ == "__main__":
    main()
