"""Small independent, byte-exact CFG fixtures for both supported architectures.

The instruction encodings, block boundaries and expected edges are authored
here, not extracted from either decompiler. This supplies exact discovery truth
where a compiler symbol table alone cannot establish a complete inventory.
These static-analysis fixtures are not native-execution correctness oracles.
"""

import hashlib
from pathlib import Path
import struct


BASE = 0x400000
TEXT = BASE + 0x1000
DATA = BASE + 0x2000
NAMES = ['flow_entry', 'flow_branch', 'flow_loop', 'flow_switch', 'flow_tail',
         'flow_irreducible', 'flow_address_taken', 'flow_unknown']


class Code:
    def __init__(self, base):
        self.base, self.data, self.labels, self.fixups = base, bytearray(), {}, []

    def label(self, name):
        self.labels[name] = self.base + len(self.data)

    def emit(self, value):
        self.data.extend(bytes.fromhex(value))

    def word(self, value):
        self.data.extend(struct.pack('<I', value))

    def xbranch(self, opcode, target, width=1):
        self.emit(opcode)
        self.fixups.append(('x86', len(self.data), width, target))
        self.data.extend(b'\0' * width)

    def abranch(self, opcode, target, kind='imm19'):
        self.fixups.append((kind, len(self.data), 4, target))
        self.word(opcode)

    def finish(self, global_labels):
        labels = {**global_labels, **self.labels}
        for kind, offset, width, target in self.fixups:
            delta = labels[target] - (self.base + offset)
            if kind == 'x86':
                delta -= width
                self.data[offset:offset + width] = delta.to_bytes(width, 'little', signed=True)
            else:
                if delta % 4:
                    raise ValueError('unaligned ARM64 branch')
                value = struct.unpack_from('<I', self.data, offset)[0]
                value |= ((delta // 4) & (0x3ffffff if kind == 'imm26' else 0x7ffff)) << (0 if kind == 'imm26' else 5)
                struct.pack_into('<I', self.data, offset, value)
        return bytes(self.data)


def x86_functions():
    codes, edges = {}, {}
    labels = {name: TEXT + i * 0x100 for i, name in enumerate(NAMES)}
    labels['table'] = DATA
    for name in NAMES:
        codes[name] = Code(labels[name])
        codes[name].label('start')
    c = codes['flow_entry']
    for name in NAMES[1:]:
        if name != 'flow_address_taken':
            c.xbranch('e8', name, 4)
    # A function pointer load and indirect call retain address-taken discovery.
    c.xbranch('48 8b 05', 'pointer', 4)
    c.emit('ff d0 c3')
    labels['pointer'] = DATA + 16
    c = codes['flow_branch']
    c.emit('83 ff 00')  # cmp edi, 0
    c.xbranch('7e', 'zero')
    c.label('positive')
    c.emit('b8 07 00 00 00 c3')
    c.label('zero')
    c.emit('31 c0 c3')
    edges['flow_branch'] = [('start', 'positive'), ('start', 'zero')]
    c = codes['flow_loop']
    c.emit('31 c0 85 ff')  # xor eax,eax; test edi,edi
    c.xbranch('74', 'done')
    c.label('loop')
    c.emit('01 f8 83 ef 01')  # add eax,edi; sub edi,1
    c.xbranch('75', 'loop')
    c.label('done')
    c.emit('c3')
    edges['flow_loop'] = [('start', 'loop'), ('start', 'done'), ('loop', 'loop'), ('loop', 'done')]
    c = codes['flow_switch']
    c.emit('89 ff 83 ff 02')  # mov edi,edi zero-extends the full RDI table index
    c.xbranch('77', 'default')
    c.label('dispatch')
    c.xbranch('48 8d 05', 'table', 4)  # lea rax,[rip+table]
    c.emit('48 63 0c b8 48 01 c8 ff e0')  # movsxd rcx,[rax+rdi*4]; add rax,rcx; jmp rax
    for index in range(3):
        c.label(f'case{index}')
        c.emit('b8')
        c.word(10 * (index + 1))
        c.emit('c3')
    c.label('default')
    c.emit('31 c0 c3')
    edges['flow_switch'] = [('start', 'default'), ('start', 'dispatch')] + [('dispatch', f'case{i}') for i in range(3)]
    c = codes['flow_tail']
    c.xbranch('e9', 'flow_branch', 4)
    edges['flow_tail'] = [('start', 'flow_branch')]
    c = codes['flow_irreducible']
    c.emit('31 c0 85 ff')
    c.xbranch('74', 'left')
    c.label('enter_right')
    c.xbranch('eb', 'right')
    c.label('left')
    c.emit('83 c0 01 85 f6')
    c.xbranch('74', 'done')
    c.label('right')
    c.emit('83 e8 01 85 ff')
    c.xbranch('75', 'left')
    c.label('done')
    c.emit('c3')
    edges['flow_irreducible'] = [('start', 'left'), ('start', 'enter_right'), ('enter_right', 'right'),
                               ('left', 'done'), ('left', 'right'), ('right', 'left'), ('right', 'done')]
    codes['flow_address_taken'].emit('8d 47 07 c3')
    # x87 is intentionally present for unknown-form accounting; not executed.
    codes['flow_unknown'].emit('d9 e8 dd d8 c3')  # fld1; fstp st(0); ret
    switch_labels = codes['flow_switch'].labels
    data = b''.join(struct.pack('<i', switch_labels[f'case{i}'] - DATA) for i in range(3))
    data += b'\0' * 4 + struct.pack('<Q', labels['flow_address_taken'])
    return codes, edges, labels, data


def arm_functions():
    names = [name for name in NAMES if name != 'flow_switch']
    labels = {name: TEXT + i * 0x100 for i, name in enumerate(names)}
    codes = {name: Code(at) for name, at in labels.items()}
    edges = {}
    for c in codes.values():
        c.label('start')
    c = codes['flow_entry']
    c.word(0xaa1e03f3)  # mov x19,x30
    for name in names[1:]:
        if name != 'flow_address_taken':
            c.abranch(0x94000000, name, 'imm26')
    # ADR x0, address-taken leaf; BLR x0. ADR immediate is a signed byte offset.
    delta = labels['flow_address_taken'] - (c.base + len(c.data))
    c.word(0x10000000 | ((delta & 3) << 29) | (((delta >> 2) & 0x7ffff) << 5))
    c.word(0xd63f0000)
    c.word(0xaa1303fe)  # mov x30,x19
    c.word(0xd65f03c0)
    c = codes['flow_branch']
    c.word(0x7100001f)  # cmp w0,0
    c.abranch(0x5400000d, 'zero')  # b.le
    c.label('positive')
    c.word(0x528000e0)
    c.word(0xd65f03c0)
    c.label('zero')
    c.word(0x52800000)
    c.word(0xd65f03c0)
    edges['flow_branch'] = [('start', 'positive'), ('start', 'zero')]
    c = codes['flow_loop']
    c.word(0x52800001)  # mov w1,0
    c.abranch(0x34000000, 'done')  # cbz w0
    c.label('loop')
    c.word(0x0b000021)  # add w1,w1,w0
    c.word(0x51000400)  # sub w0,w0,1
    c.abranch(0x35000000, 'loop')  # cbnz w0
    c.label('done')
    c.word(0x2a0103e0)
    c.word(0xd65f03c0)
    edges['flow_loop'] = [('start', 'loop'), ('start', 'done'), ('loop', 'loop'), ('loop', 'done')]
    c = codes['flow_tail']
    c.abranch(0x14000000, 'flow_branch', 'imm26')
    edges['flow_tail'] = [('start', 'flow_branch')]
    c = codes['flow_irreducible']
    c.word(0x52800002)  # mov w2,0
    c.abranch(0x34000000, 'left')
    c.label('enter_right')
    c.abranch(0x14000000, 'right', 'imm26')
    c.label('left')
    c.word(0x11000442)  # add w2,w2,1
    c.abranch(0x34000001, 'done')  # cbz w1
    c.label('right')
    c.word(0x51000442)
    c.abranch(0x35000000, 'left')
    c.label('done')
    c.word(0x2a0203e0)
    c.word(0xd65f03c0)
    edges['flow_irreducible'] = [('start', 'left'), ('start', 'enter_right'), ('enter_right', 'right'),
                               ('left', 'done'), ('left', 'right'), ('right', 'left'), ('right', 'done')]
    codes['flow_address_taken'].word(0x11001c00)  # add w0,w0,7
    codes['flow_address_taken'].word(0xd65f03c0)
    codes['flow_unknown'].word(0xd503233f)  # paciasp: coverage probe, not a semantic oracle
    codes['flow_unknown'].word(0xd65f03c0)
    return codes, edges, labels, struct.pack('<Q', labels['flow_address_taken'])


def _elf(architecture, payload, data, functions, symbols):
    image = bytearray(0x2000)
    image[0x1000:0x1000 + len(payload)] = payload
    image.extend(data)
    sections = [(0, 0, 0, 0, 0, 0, 0, 0, 0, 0)]
    strings = bytearray(b'\0')
    names = bytearray(b'\0.text\0.rodata\0.symtab\0.strtab\0.shstrtab\0')
    sections.append((1, 1, 6, TEXT, 0x1000, len(payload), 0, 0, 16, 0))
    sections.append((7, 1, 2, DATA, 0x2000, len(data), 0, 0, 8, 0))
    if symbols:
        symtab = bytearray(24)
        for function in functions:
            offset = len(strings)
            strings.extend(function['name'].encode() + b'\0')
            symtab.extend(struct.pack('<IBBHQQ', offset, 0x12, 0, 1, function['entry'], function['size']))
        while len(image) % 8:
            image.append(0)
        symoff = len(image)
        image.extend(symtab)
        stroff = len(image)
        image.extend(strings)
        sections.extend([(15, 2, 0, 0, symoff, len(symtab), 4, 1, 8, 24),
                         (23, 3, 0, 0, stroff, len(strings), 0, 0, 1, 0)])
    shstr = len(sections)
    stroff = len(image)
    image.extend(names)
    sections.append((31, 3, 0, 0, stroff, len(names), 0, 0, 1, 0))
    while len(image) % 8:
        image.append(0)
    shoff = len(image)
    for section in sections:
        image.extend(struct.pack('<IIQQQQIIQQ', *section))
    ident = b'\x7fELF\x02\x01\x01' + b'\0' * 9
    struct.pack_into('<16sHHIQQQIHHHHHH', image, 0, ident, 2, 62 if architecture == 'x86_64' else 183,
                     1, TEXT, 64, shoff, 0, 64, 56, 2, 64, len(sections), shstr)
    struct.pack_into('<IIQQQQQQ', image, 64, 1, 5, 0, BASE, BASE, 0x1000 + len(payload), 0x1000 + len(payload), 0x1000)
    struct.pack_into('<IIQQQQQQ', image, 120, 1, 4, 0x2000, DATA, DATA, len(data), len(data), 0x1000)
    return bytes(image)


def build_flow_corpus(work):
    work = Path(work).resolve()
    work.mkdir(parents=True, exist_ok=True)
    cases = []
    script_hash = hashlib.sha256(Path(__file__).read_bytes()).hexdigest()
    for architecture, builder in [('x86_64', x86_functions), ('aarch64', arm_functions)]:
        codes, edge_labels, labels, data = builder()
        payload = bytearray(0x800)
        functions = []
        for name, code in codes.items():
            body = code.finish(labels)
            offset = code.base - TEXT
            payload[offset:offset + len(body)] = body
            tags = [name.removeprefix('flow_')]
            function = {'name': name, 'entry': code.base, 'size': len(body),
                        'ranges': [[code.base, code.base + len(body)]], 'selected': name != 'flow_entry',
                        'address_taken': name == 'flow_address_taken', 'tags': tags}
            if name in edge_labels:
                known = {**labels, **code.labels}
                function['cfg'] = {'source': 'hand-authored instruction encodings and block labels', 'complete': True,
                                   'edges': [{'from': hex(known[a]), 'to': hex(known[b])} for a, b in edge_labels[name]]}
            functions.append(function)
        payload = payload[:max(row['entry'] + row['size'] for row in functions) - TEXT]
        for mode in ['symbols', 'stripped']:
            case_id = f'flow-{architecture}-elf-{mode}'
            binary = work / case_id
            binary.write_bytes(_elf(architecture, payload, data, functions, mode == 'symbols'))
            cases.append({'id': case_id, 'binary': str(binary), 'sha256': hashlib.sha256(binary.read_bytes()).hexdigest(),
                          'architecture': architecture, 'format': 'elf', 'language': 'assembly',
                          'compiler': 'hand-authored', 'opt': 'none', 'symbols': mode, 'family': 'flow',
                          'reference': {'source': 'hand-authored complete function inventory; unused bytes are padding',
                                        'complete': True, 'functions': functions},
                          'build': {'command': ['python3', 'tests/quality/flow.py'],
                                    'source_sha256': {str(Path(__file__).resolve()): script_hash}},
                          'limitations': ['Static CFG/discovery ground truth; original instruction behavior is not independently executed.']})
    return cases
