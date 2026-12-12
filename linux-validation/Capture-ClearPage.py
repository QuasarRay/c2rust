"""Capture only the known clear_pages asm from an unchanged Linux Kbuild TU."""
import argparse
import hashlib
import json
from pathlib import Path
import shlex
import subprocess
import tempfile


def ir_argv(entry, output):
    args = list(entry["arguments"]) if "arguments" in entry else shlex.split(entry["command"])
    if not args or Path(args[0]).name != "clang-19":
        raise ValueError("the original Kbuild entry must name clang-19")
    if args.count("-o") != 1 or args.count("-c") != 1:
        raise ValueError("expected one original Kbuild object compilation")
    idx = args.index("-o")
    if idx+1 >= len(args) or args[idx+1].startswith("-"):
        raise ValueError("original Kbuild output argument absent")
    del args[idx:idx+2]
    args.remove("-c")
    # Dependency generation would write into the original Kbuild directory.
    args = [arg for arg in args if not arg.startswith(("-Wp,-MMD,", "-Wp,-MD,"))]
    return args + ["-S", "-emit-llvm", "-o", str(output)]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("database", type=Path)
    parser.add_argument("linux_root", type=Path)
    parser.add_argument("evidence", type=Path)
    options = parser.parse_args()
    source = options.linux_root.resolve() / "mm/memory.c"
    expected_directory = options.linux_root.resolve() / ".c2rust-work/checksum/kbuild"
    db = json.loads(options.database.read_text())
    matches = [
        e for e in db
        if Path(e["file"]).resolve() == source
        and Path(e["directory"]).resolve() == expected_directory
    ]
    if len(matches) != 1:
        raise SystemExit(f"expected one pinned mm/memory.c Kbuild entry, found {len(matches)}")
    entry = matches[0]
    options.evidence.mkdir(exist_ok=True, parents=True)
    (options.evidence / "clear-page-original-command.log").write_text(
        json.dumps({"source": str(source), "sha256": hashlib.sha256(source.read_bytes()).hexdigest(),
                    "entry": entry}, indent=2) + "\n"
    )
    with tempfile.TemporaryDirectory(prefix="c2rust-clear-page-") as work:
        ll = Path(work) / "memory.ll"
        with (options.evidence / "clear-page-original-clang.log").open("w") as log:
            completed = subprocess.run(ir_argv(entry, ll), cwd=entry["directory"],
                                       stdout=log, stderr=subprocess.STDOUT, timeout=180)
        if completed.returncode:
            raise SystemExit(f"native clang returned {completed.returncode}; see its archived log")
        lines = [line.strip() for line in ll.read_text().splitlines()
                 if "asm sideeffect" in line and "call __clear_pages_unrolled" in line]
    if not lines:
        raise SystemExit("native IR did not contain the original clear_pages alternatives")
    unique = sorted(set(lines))
    (options.evidence / "clear-page-original-llvm.log").write_text("\n".join(unique) + "\n")
    print(f"Captured {len(lines)} original clear_pages LLVM statements ({len(unique)} unique lines)")


if __name__ == "__main__":
    main()
