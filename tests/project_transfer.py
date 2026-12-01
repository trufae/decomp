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


def elf_symbol(data, wanted):
    (shoff,) = struct.unpack_from('<Q', data, 40)
    shsize, shnum = struct.unpack_from('<HH', data, 58)
    for sh in range(shoff, shoff + shnum * shsize, shsize):
        if struct.unpack_from('<I', data, sh + 4)[0] != 2:
            continue
        offset, size, link = struct.unpack_from('<QQI', data, sh + 24)
        (strings,) = struct.unpack_from('<Q', data, shoff + link * shsize + 24)
        for symbol in range(offset, offset + size, 24):
            (name,) = struct.unpack_from('<I', data, symbol)
            if data.startswith(wanted.encode() + b'\0', strings + name):
                return symbol
    raise AssertionError(f'missing ELF symbol {wanted}')


def relocated_fixture(data, global_size=8):
    image = bytearray(data)

    def shift(offset):
        (old,) = struct.unpack_from('<Q', image, offset)
        if old:
            struct.pack_into('<Q', image, offset, old + slide)

    phoff, shoff = struct.unpack_from('<QQ', image, 32)
    phsize, phnum, shsize, shnum, shstr = struct.unpack_from('<HHHHH', image, 54)
    (section_names,) = struct.unpack_from('<Q', image, shoff + shstr * shsize + 24)
    shift(24)
    for ph in range(phoff, phoff + phnum * phsize, phsize):
        shift(ph + 16)
        shift(ph + 24)
    for sh in range(shoff, shoff + shnum * shsize, shsize):
        name, section_type = struct.unpack_from('<II', image, sh)
        shift(sh + 16)
        if section_type == 2:
            offset, size = struct.unpack_from('<QQ', image, sh + 24)
            for sym in range(offset, offset + size, 24):
                shift(sym + 8)
        if data.startswith(b'.got\0', section_names + name):
            offset, size = struct.unpack_from('<QQ', image, sh + 24)
            for slot in range(offset, offset + size, 8):
                shift(slot)

    def file_offset(address):
        return next(off + address - va for ph in range(phoff, phoff + phnum * phsize, phsize)
                    for off, va, _, size in [struct.unpack_from('<QQQQ', data, ph + 8)]
                    if va <= address < va + size)

    # The original entry is arm_add. Change its ADD to SUB, leaving the
    # instruction size, symbols, and every other function body intact.
    entry = struct.unpack_from('<Q', data, 24)[0]
    code_offset = file_offset(entry)
    assert struct.unpack_from('<I', image, code_offset)[0] == 0x8b010000
    struct.pack_into('<I', image, code_offset, 0xcb010000)
    global_symbol = elf_symbol(data, 'arm_global')
    (global_address,) = struct.unpack_from('<Q', data, global_symbol + 8)
    struct.pack_into('<Q', image, global_symbol + 16, global_size)
    struct.pack_into('<Q', image, file_offset(global_address), 99)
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
    old_data = old.read_bytes()
    (global_address,) = struct.unpack_from('<Q', old_data, elf_symbol(old_data, 'arm_global') + 8)

    def dest(name):
        return hex(int(addresses[name], 16) + slide)

    def annotate(kind, address, *flags):
        return run('annotate', old, kind, address, *flags, '--dir', source)

    def transfer(*flags, target=destination, binary=new):
        return json.loads(run('transfer', old, binary, '--source-project', source, '--project', target,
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
    annotate('global', hex(global_address), '--name', 'shared_total', '--type', 'uint64_t',
             '--comment', 'old global comment', '--by', 'reviewer', '--note', 'global note')
    annotate('global', hex(global_address + 1), '--comment', 'interior data comment')
    run('annotate', new, 'field', 'Example', '0', '--name', 'tag', '--type', 'uint32_t', '--dir', destination)
    run('annotate', new, 'func', dest('arm_add'), '--name', 'destination_name', '--dir', destination)
    run('annotate', new, 'func', dest('arm_sum'), '--comment', 'stable comment', '--dir', destination)
    run('annotate', new, 'global', hex(global_address + slide), '--comment', 'new global comment',
        '--dir', destination)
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
    assert rows['shared_total']['evidence'] == 'object_symbol'
    assert rows['shared_total']['to'] == f'global:{hex(global_address + slide)}'
    assert rows['old global comment']['status'] == 'conflict'
    assert rows['interior data comment']['reason'] == 'source address has no eligible object symbol'
    assert preview['planned'] == 9, preview

    # Both processes must plan under the edit lock. Exactly one appends the
    # batch while the other observes the resulting values.
    with ThreadPoolExecutor(max_workers=2) as executor:
        requests = [executor.submit(transfer, '--apply') for _ in range(2)]
        assert sorted(f.result()['written'] for f in requests) == [0, 9]
    assert source_log.read_bytes() == source_bytes
    assert log.read_bytes().startswith(existing + b'\n')
    saved = [json.loads(line) for line in log.read_text().splitlines() if not line.startswith('//')]
    name = next(row for row in saved if row.get('name') == 'sum_values')
    assert name['func'] == dest('arm_sum') and name['by'] == 'reviewer' and name['note'] == 'from source'
    assert re.fullmatch(r'[0-9a-f]{16}', name['fp']) and name['size'] > 0
    rebound_globals = [row for row in saved if row.get('global') == hex(global_address + slide)]
    assert {row.get('type') for row in rebound_globals} == {None, 'uint64_t'}
    rebound_name = next(row for row in rebound_globals if row.get('name') == 'shared_total')
    assert rebound_name['by'] == 'reviewer' and rebound_name['note'] == 'global note'
    assert 'old global comment' not in [row.get('comment') for row in rebound_globals]
    output = json.loads(run('decompile', new, '--function', 'sum_values', '--project', destination, '--json'))
    assert output['signature']['source'] == 'project'
    assert 'moved instruction' in output['text']
    contents = json.loads(run('bytes', new, '--address', hex(global_address + slide), '--length', '8', '--json'))
    assert contents['hex'] == '6300000000000000'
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

    resized = directory / 'resized'
    resized.write_bytes(relocated_fixture(old_data, global_size=4))
    resized_project = directory / 'resized.fdproj'
    run('project', 'init', resized, '--dir', resized_project)
    run('annotate', resized, 'field', 'Example', '0', '--name', 'tag', '--type', 'uint32_t', '--dir', resized_project)
    resized_rows = [row for row in transfer(binary=resized, target=resized_project)['rows']
                    if row['from'] == f'global:{hex(global_address)}']
    assert {r['property']: r['status'] for r in resized_rows} == {'name': 'ready', 'type': 'skipped', 'comment': 'ready'}
    assert next(r for r in resized_rows if r['property'] == 'type')['reason'] == 'global size changed'

    annotate('global', hex(global_address), '--type', 'uint64_t[2]')
    oversized = next(row for row in transfer()['rows'] if row['value'] == 'uint64_t[2]')
    assert oversized['reason'] == 'asserted type exceeds the global size'

print('PASS project transfer of function and global annotations, conflicts, and concurrent apply')
