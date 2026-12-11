"""Package an unchanged Linux sysctl selftest and check its guest result."""
import argparse
import gzip
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

def copy_binary(original, dest):
    dest.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(Path(original).resolve(strict=True), dest)
    dest.chmod(0o755)

def build(linux, archive, hash_path):
    with tempfile.TemporaryDirectory() as working:
        guest = Path(working)
        for directory in ("bin", "sbin", "usr/bin", "proc", "sys", "dev", "tmp",
                          "selftests/sysctl"):
            (guest / directory).mkdir(parents=True, exist_ok=True)
        busybox = Path(os.environ.get("BUSYBOX_BIN", "/bin/busybox"))
        if "Requesting program interpreter" in subprocess.check_output(
                ["readelf", "-l", busybox], text=True):
            raise SystemExit("Install busybox-static; guest init needs static BusyBox applets")
        copy_binary(busybox, guest / "bin/busybox")
        applets = set(subprocess.check_output([busybox, "--list"], text=True).splitlines())
        for applet in "sh mount echo reboot dmesg id grep date dirname basename mktemp rm cat sed wc which".split():
            if applet not in applets:
                raise SystemExit(f"BusyBox lacks required applet: {applet}")
            (guest / "bin" / applet).symlink_to("/bin/busybox")
        # The original script uses "#!/usr/bin/env bash".
        if "env" not in applets:
            raise SystemExit("BusyBox lacks env, required by the original script shebang")
        (guest / "usr/bin/env").symlink_to("/bin/busybox")
        for tool in ("bash", "perl", "awk", "getconf", "diff", "dd"):
            # Bash is copied only for the verified, unchanged upstream test's shebang.
            executable = shutil.which(tool)
            if not executable:
                raise SystemExit(f"Missing guest dependency: {tool}")
            copy_binary(executable, guest / "bin" / tool)
            elf = subprocess.check_output(["readelf", "-l", executable], text=True)
            interpreter = re.search(r"Requesting program interpreter: ([^\]]+)", elf)
            if interpreter:
                no_ld_override = {k: v for k, v in os.environ.items() if k != "LD_LIBRARY_PATH"}
                deps = subprocess.check_output(["ldd", executable], text=True, env=no_ld_override)
                if "not found" in deps:
                    raise SystemExit(f"Missing dependency for {tool}: {deps}")
                for library in {*re.findall(r"(?:^|\s)(/\S+)", deps, re.MULTILINE), interpreter[1]}:
                    copy_binary(library, guest / library.lstrip("/"))
        upstream = linux / "tools/testing/selftests/sysctl"
        for name in ("sysctl.sh", "config"):
            dst = guest / "selftests/sysctl" / name
            shutil.copyfile(upstream / name, dst)
            assert dst.read_bytes() == (upstream / name).read_bytes()
        (guest / "selftests/sysctl/sysctl.sh").chmod(0o755)
        digest = hashlib.sha256((upstream / "sysctl.sh").read_bytes()).hexdigest()
        hash_path.write_text(f"{digest}  tools/testing/selftests/sysctl/sysctl.sh\n")
        subprocess.run(["cc", "-O2", "-Wall", "-Wextra", "-Werror", "-static",
                        Path(__file__).with_name("sysctl-init.c"), "-o", guest / "init"],
                       check=True)
        paths = b"".join(os.fsencode(str(x.relative_to(guest))) + b"\0"
                         for x in sorted(guest.rglob("*")))
        cpio = subprocess.run([os.environ.get("CPIO_BIN", "cpio"), "-o", "-0", "--format=newc",
                               "--owner=0:0"], input=paths, stdout=subprocess.PIPE,
                              cwd=guest, check=True)
        archive.write_bytes(gzip.compress(cpio.stdout, mtime=0))

def verify(path):
    text = path.read_text(errors="replace")
    if text.count("SYSCTL_KSELFTEST_BEGIN") != 1 or text.count("SYSCTL_KSELFTEST_EXIT=") != 1:
        raise SystemExit("Missing or repeated sysctl guest test markers")
    if not re.search(r"^SYSCTL_KSELFTEST_EXIT=0\s*$", text, re.M):
        raise SystemExit("Original sysctl selftest did not exit successfully")
    for marker in (r"^Checking production write strict setting \.\.\. OK\s*$",
                   r"^Testing if .*/boot_int is set to 1 \.\.\. OK\s*$"):
        if not re.search(marker, text, re.M):
            raise SystemExit(f"Missing original check: {marker}")
    if re.search(r"SYSCTL_(?:PRODUCTION_ENTRY|ORIGINAL_TEST_DRIVER)_MISSING|Oops:|BUG:|Kernel panic", text):
        raise SystemExit("Guest reported a missing entry or kernel fault")
    body = text.split("SYSCTL_KSELFTEST_BEGIN", 1)[1].split("SYSCTL_KSELFTEST_EXIT=", 1)[0]
    for line in body.splitlines():
        if "clocksource:" not in line and re.search(r"\bFAIL\b|SKIPPING|\[SKIP\]|Failed test,|not found", line):
            raise SystemExit(f"Original test reported error or skip: {line}")
    markers = re.findall(r"^Running test: sysctl_test_(\d{4}) - run #(\d+)\s*$", body, re.M)
    expected = [(f"{case:04}", str(run)) for case in range(1, 13)
                for run in range({5: 3, 6: 50}.get(case, 1))]
    if markers != expected:
        raise SystemExit(f"Original sysctl test case/repetition mismatch: {len(markers)} observed, expected 63")
    print("Original sysctl kselftest: 12 case IDs, 63 repetitions, no skips")

parser = argparse.ArgumentParser(description=__doc__)
cmd = parser.add_subparsers(dest="command", required=True)
make = cmd.add_parser("build")
for option in ("linux", "archive", "hash_path"):
    make.add_argument(option, type=Path)
cmd.add_parser("verify").add_argument("log", type=Path)
args = parser.parse_args()
if args.command == "build":
    build(args.linux, args.archive, args.hash_path)
else:
    verify(args.log)
