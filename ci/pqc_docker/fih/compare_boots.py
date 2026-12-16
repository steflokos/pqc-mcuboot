# SPDX-License-Identifier: Apache-2.0
"""Compare the successful boots of FIH rows with the classical row.

    compare_boots.py <out-dir> <row> [<row> ...]

Reads <out-dir>/fih-<row>-fih_test_output.yaml for each row and for the
classical rows.  A boot is keyed by source line, skip size and instruction
(addresses removed), so the same weakness matches across builds whose code
sits at different addresses.  The classical rows (built-in keys, and key
hashes as in the ML-DSA rows) are the baseline: boots they have come from
code this branch does not change.  Prints one line per row,
"<status> <row>: ...", followed by any boots the baseline does not have:

    BASE  a classical row
    PASS  no boots outside the baseline
    FAIL  boots outside the baseline, or no results

Exits 1 if any row is FAIL.
"""

import os
import re
import sys

import yaml

BASELINES = ("classical", "classical-keyhash")


def load(out, row):
    path = os.path.join(out, f"fih-{row}-fih_test_output.yaml")
    try:
        with open(path) as f:
            tests = yaml.safe_load(f) or []
    except OSError:
        return None
    return [t["skip_test"] for t in tests]


def key(test):
    line = str(test["line"]).split("/root/work/tfm/")[-1]
    asm = str(test["asm"]).split("@")[0]
    asm = re.sub(r"0x[0-9a-fA-F]+|<[^>]*>", "", asm)
    return (line, int(test["skip"]), " ".join(asm.split()))


def boots(tests):
    return sorted({key(t) for t in tests
                   if t.get("test_exec_ok") and t.get("skipped")
                   and t.get("boot")})


def main():
    out, rows = sys.argv[1], sys.argv[2:]
    base = None
    for row in BASELINES:
        base_tests = load(out, row)
        if base_tests is not None:
            base = (base or set()) | set(boots(base_tests))
    failed = False
    for row in rows:
        tests = load(out, row)
        if not tests:
            print(f"FAIL  {row}: no results")
            failed = True
            continue
        found = boots(tests)
        if row in BASELINES:
            print(f"BASE  {row}: {len(found)} boots in code this branch "
                  "does not change")
            continue
        if base is None:
            print(f"FAIL  {row}: {len(found)} boots, no classical row "
                  "to compare with")
            failed = True
            continue
        new = [b for b in found if b not in base]
        status = "FAIL" if new else "PASS"
        failed |= bool(new)
        print(f"{status}  {row}: {len(found)} boots, "
              f"{len(found) - len(new)} as in the classical rows, "
              f"{len(new)} new")
        for line, skip, asm in new:
            print(f"        skip {skip} at {line}: {asm}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
