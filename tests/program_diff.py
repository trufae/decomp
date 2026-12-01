#!/usr/bin/env python3
"""Exercise native diffs of rebased mappings, loader metadata, projects, and references."""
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


def run_cli(*args, expect=0):
    result = subprocess.run([str(exe), *map(str, args)], capture_output=True, text=True,
                            timeout=120)
    assert result.returncode == expect, (args, result.returncode, result.stdout, result.stderr)
    assert not memory_error.search(result.stdout + result.stderr), (result.stdout, result.stderr)
    return result.stdout


def run(*args, expect=0):
    return run_cli('diff', *args, expect=expect)


def data_image(address, payload, size, permissions):
    """A sectionless x86-64 ELF with a data mapping and a zero-filled tail."""
    ident = b'\x7fELF\x02\x01\x01' + b'\0' * 9
    header = struct.pack('<16sHHIQQQIHHHHHH', ident, 2, 62, 1, 0, 64, 0, 0,
                         64, 56, 1, 64, 0, 0)
    segment = struct.pack('<IIQQQQQQ', 1, permissions, 0x1000, address, address,
                          len(payload), size, 0x1000)
    return (header + segment).ljust(0x1000, b'\0') + payload


def reference_image(base, data_target=0x1000, call_target=0x20, branch_target=0x18):
    """Two reads of one address followed by a call and a conditional branch."""
    ident = b'\x7fELF\x02\x01\x01' + b'\0' * 9
    code = bytearray(b'\x90' * 0x36)
    code[:6] = b'\x8b\x05' + struct.pack('<i', 0x1000 - 6)
    code[6:12] = b'\x8b\x0d' + struct.pack('<i', data_target - 12)
    code[12:17] = b'\xe8' + struct.pack('<i', call_target - 17)
    code[17:22] = b'\x85\xc0\x75' + struct.pack('<b', branch_target - 21) + b'\xc3'
    code[0x18:0x1b] = b'\x31\xc0\xc3'
    code[0x1b:0x1e] = b'\x31\xc9\xc3'
    for offset, value in [(0x20, 5), (0x30, 6)]:
        code[offset:offset + 6] = b'\xb8' + struct.pack('<I', value) + b'\xc3'
    payload = struct.pack('<II', 3, 4)
    header = struct.pack('<16sHHIQQQIHHHHHH', ident, 2, 62, 1, base, 64, 0, 0,
                         64, 56, 2, 64, 0, 0)
    code_segment = struct.pack('<IIQQQQQQ', 1, 5, 0x1000, base, base, len(code), len(code), 0x1000)
    data_segment = struct.pack('<IIQQQQQQ', 1, 6, 0x2000, base + 0x1000, base + 0x1000,
                               len(payload), len(payload), 0x1000)
    return ((header + code_segment + data_segment).ljust(0x1000, b'\0') + code).ljust(0x2000, b'\0') + payload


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

    left = Path(f'{old}.fdproj')
    right = work / 'custom.fdproj'
    run_cli('project', 'init', old)
    run_cli('project', 'init', new, '--dir', right)
    left_log = left / 'annotations.jsonl'
    right_log = right / 'annotations.jsonl'
    left_records = [
        {'func': '0x00401000', 'name': 'superseded'},
        {'func': '0x401000', 'name': 'before_name', 'by': 'one'},
        {'func': '0x401002', 'name': 'identical', 'by': 'one'},
        {'line': '0x401003', 'comment': 'was present'},
        {'local': {'func': '0x401000', 'param': 1}, 'name': 'input', 'type': 'uint64_t'},
        {'local': {'func': '0x401000', 'frame': '-0x10'}, 'name': 'scratch'},
        {'global': '0x401008', 'comment': 'before global'},
        {'field': {'struct': 'Scope::Entry', 'offset': '0x8'}, 'comment': 'before field'},
        {'func': '0x400fff', 'name': 'before_origin'},
    ]
    right_records = [
        {'func': '0x601000', 'name': 'after_name', 'sig': 'int after_name(uint64_t value)'},
        {'func': '0x601002', 'name': 'identical', 'by': 'two', 'note': 'new provenance'},
        {'line': '0x601003', 'comment': 'temporarily present'},
        {'line': '0x601003', 'delete': True},
        {'line': '0x601004', 'comment': 'line one\nline two\tend'},
        {'local': {'func': '0x601000', 'param': 1}, 'name': 'value', 'type': 'uint32_t'},
        {'global': '0x601008', 'comment': 'after global'},
        {'field': {'struct': 'Scope::Entry', 'offset': '0x8'}, 'comment': 'after field'},
        {'func': '0x600fff', 'name': 'after_origin'},
    ]
    left_log.write_text(''.join(json.dumps(row) + '\n' for row in left_records))
    right_log.write_text(''.join(json.dumps(row) + '\n' for row in right_records))
    (left / 'types.h').write_text('typedef unsigned int count_t;\n')
    (right / 'types.h').write_text('typedef unsigned long count_t;\n')
    project_files = {p: p.read_bytes() for d in (left, right) for p in d.iterdir()}

    assert 'project' not in json.loads(run(old, new, '--json'))
    run(old, new, '--projects', expect=2)
    run(old, new, '--project', '', expect=2)
    run(old, new, '--source-project', right, '--project', right, expect=2)
    projected = json.loads(run(old, new, '--relative', '--project', right, '--json'))['project']
    assert projected['before'] == str(left) and projected['after'] == str(right)
    assert projected['type_header'] == {
        'before': 'typedef unsigned int count_t;\n', 'after': 'typedef unsigned long count_t;\n',
    }
    changes = {(row['subject'], row['property']): row for row in projected['annotations']}
    assert {key: row['status'] for key, row in changes.items()} == {
        ('func:0x0', 'name'): 'changed',
        ('func:0x0', 'sig'): 'added',
        ('frame:0x0:-0x10', 'name'): 'removed',
        ('func:-0x1', 'name'): 'changed',
        ('line:0x3', 'comment'): 'removed',
        ('line:0x4', 'comment'): 'added',
        ('param:0x0:1', 'name'): 'changed',
        ('param:0x0:1', 'type'): 'changed',
        ('global:0x8', 'comment'): 'changed',
        ('field:Scope::Entry:0x8', 'comment'): 'changed',
    }
    assert changes['func:0x0', 'name']['before'] == {'subject': 'func:0x401000', 'value': 'before_name'}
    assert changes['func:0x0', 'name']['after'] == {'subject': 'func:0x601000', 'value': 'after_name'}
    assert changes['line:0x3', 'comment']['after'] is None
    assert changes['func:0x0', 'sig']['before'] is None
    assert changes['line:0x4', 'comment']['after']['value'] == 'line one\nline two\tend'
    assert changes['param:0x0:1', 'type']['after']['value'] == 'uint32_t'
    limited = json.loads(run(old, new, '--projects', '--project', right, '--relative',
                             '--address', '0', '--length', '3', '--json'))['project']
    assert 'type_header' not in limited
    assert {(row['subject'], row['property']) for row in limited['annotations']} == {
        ('func:0x0', 'name'), ('func:0x0', 'sig'), ('frame:0x0:-0x10', 'name'),
        ('param:0x0:1', 'name'), ('param:0x0:1', 'type'),
    }
    absolute = json.loads(run(old, new, '--source-project', left, '--project', right, '--json'))['project']
    assert {(r['subject'], r['status']) for r in absolute['annotations'] if r['subject'].startswith('global:')} == {
        ('global:0x401008', 'removed'), ('global:0x601008', 'added'),
    }
    same = json.loads(run(new, new, '--source-project', right, '--project', right, '--json'))['project']
    assert same['annotations'] == [] and 'type_header' not in same
    text = run(old, new, '--relative', '--project', right)
    assert 'annotation\tremoved\tline:0x3\tcomment\t{"subject":"line:0x401003","value":"was present"}\tnull' in text
    assert 'type_header\t' in text
    assert {p: p.read_bytes() for d in (left, right) for p in d.iterdir()} == project_files
    assert old.read_bytes() == before and new.read_bytes() == after
    right_log.write_bytes(project_files[right_log] + b'{bad annotation}\n')
    run(old, new, '--project', right, expect=2)
    assert 'project' not in json.loads(run(old, new, '--json'))
    run_cli('project', 'init', new)
    defaults = json.loads(run(old, new, '--projects', '--json'))['project']
    assert defaults['before'] == str(left) and defaults['after'] == f'{new}.fdproj'
    assert defaults['annotations'] and all(row['status'] == 'removed' for row in defaults['annotations'])
    both = json.loads(run(old, new, '--projects', '--references', '--json'))
    assert both['project'] == defaults
    assert both['references'] == {'added': 0, 'removed': 0, 'changes': []}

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

    old_code, new_code, rebased = [work / name for name in ('old-code.elf', 'new-code.elf', 'rebased.elf')]
    old_code.write_bytes(reference_image(0x401000))
    rebased.write_bytes(reference_image(0x601000))
    new_code.write_bytes(reference_image(0x601000, 0x1004, 0x30, 0x1b))
    assert 'references' not in json.loads(run(old_code, new_code, '--json'))
    aligned = json.loads(run(old_code, rebased, '--relative', '--references', '--json'))
    assert aligned['changed_bytes'] == 0
    assert aligned['references'] == {'added': 0, 'removed': 0, 'changes': []}
    diff = json.loads(run(old_code, new_code, '--relative', '--references', '--json'))['references']
    assert diff['added'] == diff['removed'] == 3
    rows = {(row['status'], row['kind'], row['source']): row for row in diff['changes']}
    assert {key: row['target'] for key, row in rows.items()} == {
        ('removed', 'read', '0x6'): '0x1000',
        ('added', 'read', '0x6'): '0x1004',
        ('removed', 'call', '0xc'): '0x20',
        ('added', 'call', '0xc'): '0x30',
        ('removed', 'branch', '0x13'): '0x18',
        ('added', 'branch', '0x13'): '0x1b',
    }
    read = rows['added', 'read', '0x6']
    assert read['address'] == '0x601006' and read['target_address'] == '0x602004' and read['width'] == 32
    window = json.loads(run(old_code, new_code, '--relative', '--references', '--address', 6,
                            '--length', 1, '--json'))['references']
    assert window == {'added': 1, 'removed': 1,
                      'changes': [row for row in diff['changes'] if row['source'] == '0x6']}
    absolute = json.loads(run(old_code, new_code, '--references', '--address', '0x401006',
                              '--length', 1, '--json'))['references']
    assert absolute['added'] == 0 and absolute['removed'] == 1
    assert absolute['changes'][0]['target'] == '0x402000'
    assert 'references_added\t3\nreferences_removed\t3\nreference\t{' in run(
        old_code, new_code, '--relative', '--references')

print('PASS program diff of mapped bytes, zero-fill, metadata, project annotations, and references')
