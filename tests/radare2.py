#!/usr/bin/env python3
"""Exercise the native decompiler through radare2's command and plugin loaders."""

import argparse
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile


def check_annotations(result, entry, last):
    code = result['code'].encode()
    spans = result['annotations']
    assert spans, result
    assert all(0 <= span['start'] < span['end'] <= len(code) for span in spans), spans
    offsets = [span for span in spans if span['type'] == 'offset']
    assert offsets and all(entry <= span['offset'] <= last for span in offsets), offsets
    assert offsets[0]['offset'] == entry, offsets
    returns = [span for span in offsets if b'return' in code[span['start']:span['end']]]
    assert returns, result
    return returns[-1]['offset']


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--r2', required=True)
    parser.add_argument('--plugin', required=True, type=Path)
    parser.add_argument('--cc', required=True)
    args = parser.parse_args()

    with tempfile.TemporaryDirectory(prefix='decomp-r2-') as tmp:
        work = Path(tmp)
        plugin = str(args.plugin.resolve())
        env = dict(os.environ, XDG_DATA_HOME=tmp, R2_PLUGINS_ORDER='')
        env.pop('R2_LIBR_PLUGINS', None)

        def r2(binary, *commands, options=(), error=None):
            cmd = [args.r2, '-Nqq', '-e', 'scr.color=0', '-i', plugin, *options]
            for command in commands:
                cmd.extend(('-c', command))
            result = subprocess.run([*cmd, str(binary)], env=env, text=True,
                                    capture_output=True, timeout=30)
            if error is not None:
                assert error in result.stderr, result
            else:
                assert result.returncode == 0 and 'ERROR:' not in result.stderr, result
            return result.stdout

        assert 'pd:vdj' in r2('-', 'pd:vd?')
        assert 'pd:vdj' in r2('-', 'pd:?')
        r2('-', 'pd:vdx', error='Unknown subcommand')

        for arch, data, ret_offset in (
            ('x86', 'b82a000000c3', 5),        # mov eax, 42; ret
            ('arm', '40058052c0035fd6', 4),    # mov w0, 42; ret
        ):
            entry = 0x20000000001000 if arch == 'x86' else 0
            binary = work / f'{arch}.bin'
            binary.write_bytes(bytes.fromhex(data))
            opts = ('-n', '-a', arch, '-b', '64', '-m', hex(entry))
            seek = f' @ {entry:#x}'
            rendered = json.loads(r2(binary, 'pd:vdj' + seek, options=opts))
            assert check_annotations(rendered, entry, entry + ret_offset) == entry + ret_offset
            assert r2(binary, 'pd:vd' + seek, options=opts) == rendered['code']
            assert '|' in r2(binary, 'pd:vdo' + seek, options=opts)
            disasm = r2(binary, 'pd:vda' + seek, options=opts)
            assert any('ret' in line.partition('|')[0] for line in disasm.splitlines()), disasm
            assert 'CCu base64:' in r2(binary, 'pd:vd*' + seek, options=opts)
            if arch == 'x86':
                color_opts = (*opts, '-e', 'scr.color=3')
                ansi = re.compile(r'\x1b\[[0-9;]*m')
                for mode in ('', 'o', 'a', '='):
                    command = 'pd:vd' + mode + seek
                    colored = r2(binary, command, options=color_opts)
                    assert re.search(ansi.pattern + 'return', colored), colored
                    assert ansi.sub('', colored) == r2(binary, command, options=opts)
                for mode in ('j', '*'):
                    command = 'pd:vd' + mode + seek
                    assert r2(binary, command, options=color_opts) == r2(binary, command, options=opts)
            routed = r2(binary, 'pd:vdj' + seek, 'e cmd.pdc=pd:vd', 'pdcj' + seek, options=opts)
            assert [json.loads(line) for line in routed.splitlines()] == [rendered, rendered]
            r2(binary, f'pd:vd @ {entry + binary.stat().st_size:#x}', options=opts,
               error='no function')

        raw = work / 'function boundaries.bin'
        raw.write_bytes(bytes.fromhex('eb029090b82a000000c3'))  # jmp to mov eax, 42; ret
        opts = ('-n', '-a', 'x86', '-b', '64', '-m', '0x1000', '-w')
        results = r2(raw, 'pd:vdj @ 0x1000', 'af @ 0x1004', 'pd:vdj @ 0x1000',
                     'pd:vdj @ 0x1005', 'wx 63 @ 0x1005', 'pd:vdj @ 0x1004',
                     'pd:vdj @ 0x1000', options=opts)
        joined, caller, callee, patched, revisited = map(json.loads, results.splitlines())
        assert any(span['offset'] >= 0x1004 for span in joined['annotations']), joined
        assert all(span['offset'] < 0x1004 for span in caller['annotations']), caller
        assert 'V_DECOMP_RECOVERED_TYPES_H' not in caller['code'], caller
        assert check_annotations(callee, 0x1004, 0x1009) == 0x1009
        assert '0x2a' in callee['code'] and '0x63' in patched['code'], (callee, patched)
        assert all(span['offset'] < 0x1004 for span in revisited['annotations']), revisited

        source = work / 'function with spaces.c'
        binary = work / 'binary with spaces'
        source.write_text('__attribute__((noinline)) int vd_example(int x) {\n'
                          '    return x * 7 + 5;\n'
                          '}\nint main(int argc, char **argv) { return vd_example(argc); }\n')
        subprocess.run([*shlex.split(args.cc), '-O2', '-o', str(binary), str(source)],
                       check=True, timeout=30)

        def symbol(options=()):
            return next(s for s in json.loads(r2(binary, 'isj', options=options))
                        if s['name'].lstrip('_') == 'vd_example')

        original = symbol()
        rebased_options = ('-B', '0x400000000')
        rebased = symbol(rebased_options)
        assert rebased['vaddr'] != original['vaddr'], (original, rebased)
        for sym, key, opts in (
            (original, 'vaddr', ()),
            (rebased, 'vaddr', rebased_options),
            (original, 'paddr', ('-e', 'io.va=false')),
        ):
            entry = sym[key]
            analysis, code = r2(binary, f'af @ {entry:#x}', f'afij @ {entry:#x}',
                                f'pd:vdj @ {entry + 1:#x}', options=opts).splitlines()
            fcn = json.loads(analysis)[0]
            result = json.loads(code)
            assert 'vd_example(' in result['code'], result
            check_annotations(result, entry, entry + fcn['size'] - 1)

        if sys.platform == 'darwin' and (lipo := shutil.which('lipo')):
            source.write_text('__attribute__((noinline)) int vd_example(void) {\n'
                              '#ifdef __aarch64__\n'
                              '    return 0x4f;\n'
                              '#else\n'
                              '    return 0x71;\n'
                              '#endif\n'
                              '}\nint main(void) { return vd_example(); }\n')
            slices = []
            for arch in ('x86_64', 'arm64'):
                thin = work / arch
                subprocess.run([*shlex.split(args.cc), '-arch', arch, '-O2', '-o',
                                str(thin), str(source)], check=True, timeout=30)
                slices.append(str(thin))
            subprocess.run([lipo, '-create', *slices, '-output', str(binary)],
                           check=True, timeout=30)
            for arch, constant in (('x86', '0x71'), ('arm', '0x4f')):
                for key in ('vaddr', 'paddr'):
                    opts = ('-a', arch, '-b', '64')
                    if key == 'paddr':
                        opts += ('-e', 'io.va=false')
                    entry = symbol(opts)[key]
                    analysis, data, disasm = r2(binary, f'af @ {entry:#x}', f'afij @ {entry:#x}',
                                                f'pd:vdj @ {entry:#x}', 'e cmd.pdc=pd:vd',
                                                f'pdca @ {entry:#x}',
                                                options=opts).split('\n', 2)
                    result = json.loads(data)
                    assert constant in result['code'], result
                    check_annotations(result, entry, entry + json.loads(analysis)[0]['size'] - 1)
                    if arch == 'arm':
                        assert all(span['offset'] % 4 == 0 for span in result['annotations'])
                    assert 'unaligned' not in disasm and 'ret' in disasm, disasm

    print('PASS radare2 decompiler commands, caching, source offsets and cmd.pdc')


if __name__ == '__main__':
    main()
