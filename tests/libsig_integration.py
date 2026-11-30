#!/usr/bin/env python3
"""Exercise native libsig commands against a real linked static archive."""
from pathlib import Path
import subprocess
import sys
import tempfile


def main() -> None:
    executable = Path(sys.argv[1]).resolve()
    repository = Path(__file__).resolve().parents[1]
    with tempfile.TemporaryDirectory(prefix="libsig-fixture-", dir=repository / "build") as temporary:
        directory = Path(temporary)
        source = directory / "library.c"
        source.write_text("""#include <stdio.h>
__attribute__((noinline)) unsigned fixture_checksum(const unsigned char *s, unsigned n) {
    unsigned v = 2166136261u;
    for (unsigned i = 0; i < n; ++i) {
        v = (v ^ s[i]) * 16777619u;
        v ^= v >> 13;
        v = (v << 7) | (v >> 25);
        v += 0x1234567u;
    }
    return v;
}
__attribute__((noinline)) unsigned fixture_report(unsigned n) {
    puts("signature fixture marker");
    return fixture_checksum((const unsigned char *)"native signature context", n % 20u);
}
""")
        main_source = directory / "main.c"
        main_source.write_text("extern unsigned fixture_report(unsigned);\nint main(int n, char **v) { return (int)fixture_report((unsigned)n); }\n")
        object_file = directory / "library.o"
        archive = directory / "libfixture.a"
        image = directory / "fixture"
        signatures = directory / "fixture.libsig"
        merged = directory / "merged.libsig"
        for command in [
            ["cc", "-O2", "-c", str(source), "-o", str(object_file)],
            ["ar", "rcs", str(archive), str(object_file)],
            ["cc", "-O2", str(main_source), str(archive), "-o", str(image)],
        ]:
            subprocess.run(command, check=True)

        def run(arguments: list[str], success: bool = True) -> str:
            result = subprocess.run([str(executable), "libsig", *arguments], capture_output=True, text=True)
            text = result.stdout + result.stderr
            assert (result.returncode == 0) == success, (arguments, result.returncode, text)
            for diagnostic in ("double string.free", "double array.free", "use after free", "use-after-free"):
                assert diagnostic not in text, (arguments, text)
            return text

        run(["build", str(image), "--archive", str(archive), "--library", "fixture", "-o", str(signatures)])
        assert "library fixture:" in run(["info", str(signatures)])
        symbols = run(["archive", str(archive)])
        assert "fixture_checksum" in symbols and "fixture_report" in symbols
        run(["merge", "-o", str(merged), str(signatures), str(signatures)])
        assert signatures.read_bytes() == merged.read_bytes()
        matched = run(["match", str(image), "--sig", str(signatures), "--only", "--list"])
        assert "fixture_checksum" in matched and "fixture_report" in matched, matched
        run(["build", str(image), "--unknown"], False)
        run(["match", str(image), "--wrong"], False)
        run(["info", str(signatures), "--jobs", "2"], False)
    print("libsig integration: archive, build, merge, info, match and strict options passed")


if __name__ == "__main__":
    main()
