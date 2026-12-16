#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Cortex-M footprint of the ML-DSA verifier, per parameter set: code size and
# worst-case stack of mcuboot_mldsa_verify(), built the way bootutil builds it
# (bootutil_mldsa_native.c: mldsa-native, verify-only, MLD_CONFIG_REDUCE_RAM
# unless MCUBOOT_MLDSA_REDUCE_RAM=0).  No board code: a stub mcuboot_config.h
# is all that is needed.  Report only; it fails only if the build fails.
#
# Runs inside the container (ci/pqc_docker/run.sh footprint).

set -uo pipefail

cd /work

CPU=${FOOTPRINT_CPU:-cortex-m4}
CC=arm-none-eabi-gcc
out=$(mktemp -d /tmp/footprint.XXXXXX)
trap 'rm -rf "$out"' EXIT

mkdir -p "$out/cfg/mcuboot_config"

echo "Compiler: $($CC --version | head -1)"
echo "Target:   -mcpu=$CPU -mthumb -Os"
echo "mldsa-native: ${MLDSA_COMMIT:-$(git -C ext/mldsa-native rev-parse --short HEAD 2>/dev/null)}"
echo

printf '%-10s %-10s %10s %10s %14s\n' "level" "reduce_ram" ".text" ".rodata" "stack (bytes)"
rc=0
for reduce in 1 0; do
    for level in 44 65 87; do
        cat > "$out/cfg/mcuboot_config/mcuboot_config.h" <<EOF
#define MCUBOOT_SIGN_MLDSA
#define MCUBOOT_SIGN_MLDSA_LEVEL $level
#define MCUBOOT_MLDSA_REDUCE_RAM $reduce
EOF
        obj="$out/mldsa$level-$reduce.o"
        if ! $CC -mcpu="$CPU" -mthumb -Os -std=c99 -Wall -Werror \
                -ffunction-sections -fdata-sections \
                -fstack-usage -fcallgraph-info=su \
                -I"$out/cfg" -Iboot/bootutil/include -Iext/mldsa-native/mldsa \
                -c boot/bootutil/src/bootutil_mldsa_native.c -o "$obj"; then
            echo "build failed for ML-DSA-$level (reduce_ram=$reduce)"
            rc=1
            continue
        fi
        read -r text rodata <<< "$(python3 - "$obj" <<'EOF'
import subprocess, sys
# Sum section sizes by kind (function/data sections are split).
out = subprocess.run(["arm-none-eabi-size", "-A", sys.argv[1]],
                     capture_output=True, text=True, check=True).stdout
text = rodata = 0
for line in out.splitlines():
    parts = line.split()
    if len(parts) >= 2 and parts[1].isdigit():
        if parts[0].startswith(".text"):
            text += int(parts[1])
        elif parts[0].startswith(".rodata"):
            rodata += int(parts[1])
print(text, rodata)
EOF
)"
        stack=$(python3 - "$out/mldsa$level-$reduce.ci" mcuboot_mldsa_verify <<'EOF'
import re, sys
# Worst-case stack along the static call graph from the entry point
# (GCC -fcallgraph-info=su output).
text = open(sys.argv[1]).read()
frames, edges = {}, {}
for m in re.finditer(r'node: \{ title: "([^"]+)" label: "[^"]*\\n(\d+) bytes \(([^)]*)\)', text):
    frames[m.group(1)] = (int(m.group(2)), m.group(3))
for m in re.finditer(r'edge: \{ sourcename: "([^"]+)" targetname: "([^"]+)"', text):
    edges.setdefault(m.group(1), []).append(m.group(2))
dynamic = set()
def worst(fn, seen=()):
    if fn in seen:
        raise SystemExit(f"recursion through {fn}")
    size, kind = frames.get(fn, (0, "external"))
    if kind != "static":
        dynamic.add(f"{fn} ({kind})")
    return size + max((worst(c, seen + (fn,)) for c in edges.get(fn, [])), default=0)
entry = sys.argv[2]
if entry not in frames:
    raise SystemExit(f"{entry} not in call graph")
total = worst(entry)
note = f"  (not static: {', '.join(sorted(dynamic))})" if dynamic else ""
print(f"{total}{note}")
EOF
)
        printf '%-10s %-10s %10s %10s %14s\n' "ML-DSA-$level" "$reduce" "$text" "$rodata" "$stack"
    done
done

echo
echo "Stack is the deepest static call chain from mcuboot_mldsa_verify();"
echo "the ML-DSA signature buffer (2420/3309/4627 bytes) is static BSS in"
echo "image_mldsa.c and not included."
exit $rc
