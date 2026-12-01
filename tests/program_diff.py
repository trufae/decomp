#!/usr/bin/env python3
"""Exercise the native diff command on moved mappings and metadata-only changes."""
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
exe = Path(os.environ.get('DECOMP_BINARY', root / 'bin' / 'decomp'))
memory_error = re.compile(r'double\s+(?:[A-Za-z_][A-Za-z_0-9]*\.)?free|use[- ]after[- ]free|AddressSanitizer', re.I)


def run(*args, expect=0):
    result = subprocess.run([str(exe), 'diff', *map(str, args)], capture_output=True, text=True,
                            timeout=120)
    assert result.returncode == expect, (args, result.returncode, result.stdout, result.stderr)
    assert not memory_error.search(result.stdout + result.stderr), (result.stdout, result.stderr)
    return result.stdout


def data_image(address, payload, size, permissions):
    """A sectionless x86-64 ELF with a data mapping and a zero-filled tail."""
    ident = b'\x7fELF\x02\x01\x01' + b'\0' * 9
    header = struct.pack('<16sHHIQQQIHHHHHH', ident, 2, 62, 1, 0, 64, 0, 0,
                         64, 56, 1, 64, 0, 0)
    segment = struct.pack('<IIQQQQQQ', 1, permissions, 0x1000, address, address,
                          len(payload), size, 0x1000)
    return (header + segment).ljust(0x1000, b'\0') + payload


with tempfile.TemporaryDirectory(prefix='program-diff-', dir=root / 'build') as temporary:
    work = Path(temporary)
    old, new = work / 'old.elf', work / 'new.elf'
    old.write_bytes(data_image(0x401000, bytes(range(1, 9)), 12, 4))
    new.write_bytes(data_image(0x601000, bytes([1, 9, 9, 4, 0, 6, 7, 0]), 13, 6))
    before, after = old.read_bytes(), new.read_bytes()
    raw = json.loads(run(old, new, '--json'))
    assert raw['before_file'] == str(old) and raw['after_file'] == str(new)
    assert raw['coordinates'] == 'virtual_address'
    assert raw['compared_bytes'] == 0 and raw['changed_bytes'] == 0
    assert raw['removed_bytes'] == 12 and raw['added_bytes'] == 13
    assert all(row['before'] is None for row in raw['mappings'] if row['status'] == 'added')
    assert all(row['after'] is None for row in raw['mappings'] if row['status'] == 'removed')

    aligned = json.loads(run(old, new, '--relative', '--max-ranges', 1, '--json'))
    assert aligned['coordinates'] == 'mapping_offset'
    assert aligned['compared_bytes'] == 12 and aligned['changed_bytes'] == 4
    assert aligned['removed_bytes'] == 0 and aligned['added_bytes'] == 1
    assert aligned['omitted_byte_ranges'] == 2
    assert aligned['byte_ranges'] == [
        {'start': '0x1', 'length': 2, 'before_address': '0x401001', 'after_address': '0x601001',
         'before_hex': '0203', 'after_hex': '0909'}]
    backed, fill, extra = aligned['mappings']
    assert backed['before']['permissions'] == 'r--' and backed['after']['permissions'] == 'rw-'
    assert backed['after']['file_offset'] == '0x1000'
    assert fill['before']['backing'] == 'zero_fill' and fill['before']['file_offset'] is None
    assert extra['status'] == 'added' and extra['length'] == 1

    window = json.loads(run(old, new, '--relative', '--address', '0x3', '--length', 2, '--json'))
    assert window['start'] == '0x3' and window['end'] == '0x5' and window['metadata'] == []
    assert window['changed_bytes'] == 1 and window['compared_bytes'] == 2
    assert window['byte_ranges'][0]['before_hex'] == '05' and window['byte_ranges'][0]['after_hex'] == '00'
    text = run(old, new, '--relative', '--max-ranges', 0)
    assert 'changed_bytes\t4\n' in text and 'omitted_byte_ranges\t3\n' in text
    assert 'mapping\tadded\t0xc\t1\tnull\t' in text
    absent = json.loads(run(old, new, '--address', '0x1000', '--length', 64, '--json'))
    assert absent['compared_bytes'] == 0 and absent['mappings'] == []
    run(old, new, '--address', '0x3', expect=2)
    run(old, new, '--address', '0xffffffffffffffff', '--length', '1', expect=2)
    run(old, new, '--max-ranges=-1', expect=2)
    assert old.read_bytes() == before and new.read_bytes() == after

    original = root / 'tests/fixtures/arm64_fixture.elf'
    data = original.read_bytes()
    assert data.count(b'arm_add\0') == 1
    renamed = work / 'metadata.elf'
    renamed.write_bytes(data.replace(b'arm_add\0', b'sum_add\0'))
    metadata = json.loads(run(original, renamed, '--json'))
    assert metadata['changed_bytes'] == 0 and metadata['mappings'] == []
    assert {(row['status'], row['item']['category'], row['item']['name']) for row in metadata['metadata']} == {
        ('added', 'symbol', 'sum_add'), ('removed', 'symbol', 'arm_add'),
        ('added', 'export', 'sum_add'), ('removed', 'export', 'arm_add'),
    }

print('PASS program diff of mapped bytes, zero-fill, and metadata')
