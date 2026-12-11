#!/usr/bin/env python3
"""Compare exported symbol, license and namespace tuples across x86-64 objects."""
import re
import sys
from pathlib import Path

prefix = sys.argv[1]
def metadata(mode):
    raw = Path(f"{prefix}.{mode}.export").read_bytes()
    relocs = Path(f"{prefix}.{mode}.reloc").read_text()
    entries = [
        (int(offset, 16), symbol)
        for offset, symbol in re.findall(
            r"^([0-9a-f]+)\s+\S+\s+R_X86_64_64\s+\S+\s+(\S+) \+ 0$",
            relocs,
            re.M,
        )
    ]
    assert entries, mode
    start, exported = 0, {}
    for offset, symbol in sorted(entries):
        assert offset >= start and offset + 8 <= len(raw), (mode, symbol, offset)
        license, namespace, padding = raw[start:offset].split(b"\0", 2)
        assert not any(padding) and symbol not in exported, (mode, symbol)
        exported[symbol] = (license, namespace)
        start = offset + 8
    assert start == len(raw), (mode, start, len(raw))
    return exported

assert metadata("native") == metadata("rust"), prefix
