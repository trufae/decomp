#!/usr/bin/env python3
"""Cross-host project transfer against a relocated ELF and a changed function."""
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
exe = Path(os.environ.get('DECOMP_BINARY', root / 'bin' / 'decomp'))
fixture = root / 'tests/fixtures/arm64_fixture.elf'
slide = 0x100000
memory_error = re.compile(r'double\s+(?:[A-Za-z_][A-Za-z_0-9]*\.)?free|use[- ]after[- ]free|AddressSanitizer', re.I)


def run(*args, expect=0):
    result = subprocess.run([str(exe), *map(str, args)], capture_output=True, text=True,
                            timeout=120)
    assert result.returncode == expect, (args, result.returncode, result.stdout, result.stderr)
    assert not memory_error.search(result.stdout + result.stderr), (result.stdout, result.stderr)
    return result.stdout


def relocated_fixture(data):
    image = bytearray(data)

    def shift(offset):
        (old,) = struct.unpack_from('<Q', image, offset)
        if old:
            struct.pack_into('<Q', image, offset, old + slide)

    phoff, shoff = struct.unpack_from('<QQ', image, 32)
    phsize, phnum, shsize, shnum = struct.unpack_from('<HHHH', image, 54)
    shift(24)
    for ph in range(phoff, phoff + phnum * phsize, phsize):
        shift(ph + 16)
        shift(ph + 24)
    for sh in range(shoff, shoff + shnum * shsize, shsize):
        section_type = struct.unpack_from('<I', image, sh + 4)[0]
        shift(sh + 16)
        if section_type == 2:
            offset, size = struct.unpack_from('<QQ', image, sh + 24)
            for sym in range(offset, offset + size, 24):
                shift(sym + 8)

    # The original entry is arm_add. Change its ADD to SUB, leaving the
    # instruction size, symbols, and every other function body intact.
    entry = struct.unpack_from('<Q', data, 24)[0]
    code_offset = next(off + entry - va for ph in range(phoff, phoff + phnum * phsize, phsize)
                       for off, va, _, size in [struct.unpack_from('<QQQQ', data, ph + 8)]
                       if va <= entry < va + size)
    assert struct.unpack_from('<I', image, code_offset)[0] == 0x8b010000
    struct.pack_into('<I', image, code_offset, 0xcb010000)
    return image


with tempfile.TemporaryDirectory(prefix='project-transfer-', dir=root / 'build') as temporary:
    directory = Path(temporary)
    old, new = directory / 'old', directory / 'new'
    old.write_bytes(fixture.read_bytes())
    new.write_bytes(relocated_fixture(old.read_bytes()))
    source, destination = directory / 'source.fdproj', directory / 'destination.fdproj'
    run('project', 'init', old, '--dir', source)
    run('project', 'init', new, '--dir', destination)
    addresses = {row['name']: row['address'] for row in json.loads(run('functions', old, '--json'))}

    def dest(name):
        return hex(int(addresses[name], 16) + slide)

    def annotate(kind, address, *flags):
        return run('annotate', old, kind, address, *flags, '--dir', source)

    def transfer(*flags, target=destination):
        return json.loads(run('transfer', old, new, '--source-project', source, '--project', target,
                              '--json', *flags))

    annotate('func', addresses['arm_sum'], '--name', 'older_name')
    annotate('func', addresses['arm_sum'], '--name', 'sum_values', '--by', 'reviewer', '--note', 'from source')
    annotate('func', addresses['arm_sum'], '--sig', 'uint64_t sum_values(const uint64_t *data, uint64_t count)')
    annotate('func', addresses['arm_sum'], '--comment', 'stable comment')
    annotate('line', hex(int(addresses['arm_sum'], 16) + 4), '--comment', 'moved instruction')
    annotate('param', addresses['arm_nine'], '1', '--name', 'first_value', '--type', 'uint64_t')
    annotate('frame', addresses['arm_twice'], '-0x8', '--name', 'scratch_slot')
    annotate('func', addresses['arm_add'], '--name', 'source_name', '--comment', 'changed implementation',
             '--sig', 'uint64_t arm_add(uint64_t a, uint64_t b)')
    annotate('func', addresses['arm_float'], '--name', 'retracted_name')
    annotate('func', addresses['arm_float'], '--name=', '--delete')
    annotate('field', 'Example', '0', '--name', 'tag', '--type', 'uint32_t')
    run('annotate', new, 'field', 'Example', '0', '--name', 'tag', '--type', 'uint32_t', '--dir', destination)
    run('annotate', new, 'func', dest('arm_add'), '--name', 'destination_name', '--dir', destination)
    run('annotate', new, 'func', dest('arm_sum'), '--comment', 'stable comment', '--dir', destination)
    source_log = source / 'annotations.jsonl'
    with source_log.open('a') as out:
        out.write(json.dumps({'func': addresses['arm_max'], 'comment': 'stale', 'fp': '0' * 16}) + '\n')
    source_bytes = source_log.read_bytes()
    log = destination / 'annotations.jsonl'
    with log.open('ab') as out:
        out.write(b'// preserve the original log, even without a trailing newline')
    existing = log.read_bytes()
    preview = transfer()
    assert preview['written'] == 0 and log.read_bytes() == existing
    rows = {r['value']: r for r in preview['rows']}
    assert not {'older_name', 'retracted_name'} & rows.keys()
    assert rows['stable comment']['status'] == 'unchanged'
    assert rows['source_name']['status'] == 'conflict'
    assert rows['source_name']['existing'] == 'destination_name'
    assert rows['changed implementation']['status'] == 'ready'
    assert rows['changed implementation']['code'] == 'different'
    assert rows['sum_values']['code'] == 'identical_bytes'
    assert rows['uint64_t arm_add(uint64_t a, uint64_t b)']['reason'] == 'property needs identical code'
    assert rows['moved instruction']['to'] == f'line:{hex(int(dest("arm_sum"), 16) + 4)}'
    assert rows['stale']['reason'] == 'source fingerprint or size is stale'
    assert rows['tag']['reason'] == 'subject has no function-relative mapping'
    assert preview['planned'] == 7, preview

    # Both processes must plan under the edit lock. Exactly one appends the
    # batch while the other observes the resulting values.
    with ThreadPoolExecutor(max_workers=2) as executor:
        requests = [executor.submit(transfer, '--apply') for _ in range(2)]
        assert sorted(f.result()['written'] for f in requests) == [0, 7]
    assert source_log.read_bytes() == source_bytes
    assert log.read_bytes().startswith(existing + b'\n')
    saved = [json.loads(line) for line in log.read_text().splitlines() if not line.startswith('//')]
    name = next(row for row in saved if row.get('name') == 'sum_values')
    assert name['func'] == dest('arm_sum') and name['by'] == 'reviewer' and name['note'] == 'from source'
    assert re.fullmatch(r'[0-9a-f]{16}', name['fp']) and name['size'] > 0
    output = json.loads(run('decompile', new, '--function', 'sum_values', '--project', destination, '--json'))
    assert output['signature']['source'] == 'project'
    assert 'moved instruction' in output['text']
    assert transfer('--apply')['written'] == 0
    run('project', 'check', new, '--dir', destination)
    mismatch = directory / 'mismatch.fdproj'
    run('project', 'init', new, '--dir', mismatch)
    initialized_files = sorted(mismatch.iterdir())
    assert transfer(target=mismatch)['written'] == 0
    assert sorted(mismatch.iterdir()) == initialized_files
    run('annotate', new, 'types', '--decl', 'typedef unsigned int added_t;', '--dir', mismatch)
    mismatched = transfer(target=mismatch)
    assert all(row['status'] == 'skipped' for row in mismatched['rows'] if row['property'] in ('sig', 'type'))
    assert 'type declarations' in next(row['reason'] for row in mismatched['rows'] if row['property'] == 'type' and row['value'] == 'uint64_t')
    destination_bytes = log.read_bytes()
    run('transfer', old, new, '--source-project', destination, '--project', source, '--apply', expect=2)
    run('transfer', old, new, '--source-project', source, '--project', source, '--apply', expect=2)
    assert log.read_bytes() == destination_bytes and source_log.read_bytes() == source_bytes

print('PASS project annotation transfer, conflicts, rebinding, and concurrent apply')
