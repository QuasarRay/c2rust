#!/usr/bin/env python3
"""Verify initialized Linux task data and its link-time stack address."""
import hashlib
from pathlib import Path
import runpy
import struct
import subprocess
import sys

Elf = runpy.run_path(Path(__file__).with_name("verify-linked-elf-function.py"))["Elf"]


def slots(elf, section_id, start, size):
    result = {}
    for section in elf.sections:
        if section[1] != 4 or section[7] != section_id:  # SHT_RELA, sh_info
            continue
        table = elf.sections[section[6]]
        strings = elf.section_data(elf.sections[table[6]])
        for i in range(section[4], section[4] + section[5], section[9]):
            offset, info, addend = struct.unpack_from("<QQq", elf.data, i)
            relative = offset - start
            if not 0 <= relative < size:
                continue
            assert info & 0xFFFFFFFF == 1, (offset, info)  # R_X86_64_64
            assert relative not in result and relative + 8 <= size, relative
            entry = table[4] + (info >> 32) * table[9]
            index = struct.unpack_from("<I", elf.data, entry)[0]
            target = strings[index:strings.index(0, index)].decode()
            result[relative] = (target, addend)
    assert result
    return result


def linked_symbol(path, name):
    lines = subprocess.check_output(["nm", "-P", path], text=True).splitlines()
    values = [int(cols[2], 16) for line in lines if (cols := line.split()) and cols[0] == name]
    assert len(values) == 1, (path, name, values)
    return values[0]


def verify(native_object, rust_object, native_elf, mixed_elf):
    native = Elf(native_object)
    rust = Elf(rust_object)
    native_link = Elf(native_elf)
    mixed = Elf(mixed_elf)
    for name in ("init_task", "init_task_exec_state"):
        ns, ni, raw_native = native.function(name)
        rs, ri, raw_rust = rust.function(name)
        _, _, final_native = native_link.function(name)
        _, _, final_rust = mixed.function(name)
        assert len(raw_native) == len(raw_rust) == len(final_native) == len(final_rust), name
        nrel = slots(native, ns, ni, len(raw_native))
        rrel = slots(rust, rs, ri, len(raw_rust))
        assert nrel.keys() == rrel.keys(), (name, nrel.keys() - rrel.keys(), rrel.keys() - nrel.keys())
        if name == "init_task":
            stack = "__top_init_kernel_stack"
            offsets = [i for i, t in nrel.items() if t == (stack, 0)]
            assert len(offsets) == 1, offsets
            offset = offsets[0]
            assert rrel[offset] == (stack, 0), rrel[offset]
            for image, data in ((native_elf, final_native), (mixed_elf, final_rust)):
                assert struct.unpack_from("<Q", data, offset)[0] == linked_symbol(image, stack)
            print(f"{name}: both links resolved the stack relocation at {offset:#x}")
        for offset in nrel:
            for data in (raw_native, raw_rust, final_native, final_rust):
                data[offset:offset + 8] = bytes(8)
        assert raw_native == raw_rust == final_native == final_rust, (name, "initializer data differs")
        print(f"{name}: {len(raw_rust)} bytes agree in both objects and images after masking "
              f"{len(rrel)} relocation slots; SHA-256 {hashlib.sha256(raw_rust).hexdigest()}")


if __name__ == "__main__":
    if len(sys.argv) != 5:
        raise SystemExit("usage: verify-linked-init-task.py NATIVE_OBJECT RUST_OBJECT NATIVE_ELF MIXED_ELF")
    verify(*sys.argv[1:])
