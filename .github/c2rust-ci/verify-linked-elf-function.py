#!/usr/bin/env python3
"""Compare a compiled x86-64 kernel function with its body after linking."""

import hashlib
from pathlib import Path
import struct
import sys


class Elf:
    def __init__(self, path):
        self.data = Path(path).read_bytes()
        assert self.data[:6] == b'\x7fELF\x02\x01', path
        header = struct.unpack_from('<16sHHIQQQIHHHHHH', self.data)
        assert header[2] == 62, path  # EM_X86_64
        section_offset, section_size, section_count = header[6], header[11], header[12]
        self.sections = [
            struct.unpack_from('<IIQQQQIIQQ', self.data, section_offset + i * section_size)
            for i in range(section_count)
        ]

    def section_data(self, section):
        offset, size = section[4:6]
        return self.data[offset:offset + size]

    def function(self, name):
        matches = []
        for table in self.sections:
            if table[1] != 2:  # SHT_SYMTAB
                continue
            strings = self.section_data(self.sections[table[6]])
            for offset in range(table[4], table[4] + table[5], table[9]):
                index, _info, _other, section, address, size = struct.unpack_from(
                    '<IBBHQQ', self.data, offset
                )
                if index == 0 or not 0 < section < len(self.sections):
                    continue
                if strings[index:strings.index(0, index)].decode() == name:
                    matches.append((section, address, size))
        assert len(matches) == 1, (name, matches)
        section, address, size = matches[0]
        header = self.sections[section]
        relative = address - header[3]
        assert size > 0 and 0 <= relative <= header[5] - size, (name, matches)
        code = bytearray(self.section_data(header)[relative:relative + size])
        return section, relative, code

    def relocations(self, target_section):
        for section in self.sections:
            if section[1] != 4 or section[7] != target_section:  # SHT_RELA, sh_info
                continue
            for offset in range(section[4], section[4] + section[5], section[9]):
                relative, info, _addend = struct.unpack_from('<QQq', self.data, offset)
                yield relative, info & 0xFFFFFFFF


def verify(rust_path, mixed_path, native_path, name):
    rust = Elf(rust_path)
    section, start, code = rust.function(name)
    _, _, linked = Elf(mixed_path).function(name)
    _, _, native = Elf(native_path).function(name)
    assert len(code) == len(linked), (name, len(code), len(linked))
    assert code != native and linked != native, f'{name}: expected distinct Rust instructions'
    # Absolute/PC-relative relocations affecting x86-64 instruction operands.
    widths = {1: 8, 2: 4, 4: 4, 9: 4, 10: 4, 11: 4, 24: 8, 41: 4, 42: 4}
    slots = 0
    for offset, kind in rust.relocations(section):
        if start <= offset < start + len(code):
            relative = offset - start
            width = widths[kind]
            assert relative + width <= len(code), (name, offset, width)
            code[relative:relative + width] = linked[relative:relative + width] = bytes(width)
            slots += 1
    assert code == linked, f'{name}: instruction bytes differ after relocation masking'
    print(f'{name}: linked instructions match Rust; differs from native ({slots} relocation slots excluded)')
    print(f'native {len(native)} bytes, Rust/mixed {len(code)} bytes; masked SHA-256 {hashlib.sha256(code).hexdigest()}')


if __name__ == '__main__':
    if len(sys.argv) != 5:
        raise SystemExit('usage: verify-linked-elf-function.py RUST_OBJECT MIXED_ELF NATIVE_ELF SYMBOL')
    verify(*sys.argv[1:])
