#!/usr/bin/env python3
"""Compare Rust object and linked image instructions, except linker relocation slots."""
from pathlib import Path
import re
import subprocess
import sys

evidence = Path(sys.argv[1])
for name in sys.argv[2:]:
    def instructions(variant):
        lines = (evidence / f"{name}.{variant}.dis").read_text().splitlines()
        b = bytearray()
        for line in lines:
            m = re.match(r"^\s*[a-f0-9]+:\s*((?:[a-f0-9]{2}\s+)+)", line)
            if m:
                b += bytes.fromhex(m[1])
        assert b, (name, variant)
        return b

    rust = instructions("rust")
    mixed = instructions("mixed-vmlinux")
    native = instructions("native-vmlinux")
    assert len(rust) == len(mixed), (name, len(rust), len(mixed))
    native_identical = rust == native
    obj = evidence / f"{name}.rust-objtool.o"
    data = subprocess.check_output(["readelf","-rW",str(obj)],text=True)
    in_text = False
    slot_widths = {"R_X86_64_PC32":4, "R_X86_64_PLT32":4, "R_X86_64_32S":4,
                   "R_X86_64_32":4, "R_X86_64_64":8}
    slots = 0
    for line in data.splitlines():
        if line.startswith("Relocation section"):
            in_text = f"'.rela.text.{name}'" in line
        if not in_text:
            continue
        m=re.match(r"^([a-f0-9]+)\s+[a-f0-9]+\s+(R_X86_64_\w+)",line)
        if m:
            offset = int(m[1],16)
            width = slot_widths[m[2]]
            assert offset+width <= len(rust), (name,offset,width)
            rust[offset:offset+width] = mixed[offset:offset+width] = bytes(width)
            slots += 1
    assert rust == mixed, (name, rust.hex(), mixed.hex())
    comparison = "native encoding identical; object replacement verified separately" if native_identical else "differs from native"
    print(f"{name}: linked instructions match Rust; {comparison} ({slots} relocation slots excluded)")
