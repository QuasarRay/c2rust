"""Compare the ordered original KTAP case and suite lines, ignoring boot chatter."""
import difflib
import re
import sys
from pathlib import Path

line_pattern = re.compile(r"^\s*(?:not )?ok\s+\d+(?:\s|$)")

def outcomes(file):
    return [line.rstrip(" ") for line in Path(file).read_text(errors="replace").splitlines()
            if line_pattern.match(line)]

native, mixed = map(outcomes, sys.argv[1:])
if not native or not mixed:
    sys.exit("Missing original KTAP result lines")
if native != mixed:
    print("\n".join(difflib.unified_diff(native, mixed, "native", "mixed", lineterm="")))
    sys.exit(1)
print(f"Matched {len(native)} original KTAP result lines, including suite and parameter summaries.")
