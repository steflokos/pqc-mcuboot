#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Runs MCUboot's fault-injection hardening (FIH) kit, ci/fih_test_docker, on
# this checkout, for classical and ML-DSA hybrid image signatures.
#
#   ci/pqc_docker/fih.sh [row ...]      default: all rows below
#
# Rows (TF-M on the emulated MPS2 AN521 board, MCUboot as BL2):
#   classical         EC-P256, the board default; the EC signature is damaged
#   classical-keyhash EC-P256 with the key hash in the image (no built-in
#                     keys), as in the ML-DSA rows; the EC signature is damaged
#   hybrid-pq         EC-P256 + ML-DSA-65, both required; ML-DSA sig damaged
#   hybrid-classical  EC-P256 + ML-DSA-65, both required; EC sig damaged
#   hybrid-pq-keyhash EC-P256 + ML-DSA-65, both required; ML-DSA key hash
#                     damaged, so the hybrid rule itself must reject
#   transition-both   EC-P256 + ML-DSA-65 with MCUBOOT_SIGN_HYBRID_ALLOW_SINGLE;
#                     both signatures damaged (one bad signature alone can be
#                     removed, and transition mode then accepts the other)
#   hybrid-pq-double  (only when named) hybrid-pq with MCUBOOT_MLDSA_DOUBLE_VERIFY
#
# Every row damages the image, then for each instruction around every
# FIH_CALL in BL2 it skips SKIP bytes with GDB under QEMU and checks that the
# damaged image never boots.  It does the same for every instruction of the
# signature verifiers (bootutil_verify_sig, and in the ML-DSA rows
# bootutil_verify_sig_mldsa and bootutil_hybrid_sig_policy), whose calls into
# the crypto code are not FIH_CALLs.  The two classical rows are the
# baseline: a boot they have is in code this branch does not change, and the
# summary (fih/compare_boots.py) fails a row only for boots outside it.
# Knobs, as in .github/workflows/fih_tests.yaml:
#   FIH_BUILD_TYPE=RELEASE|MINSIZEREL   (default RELEASE)
#   FIH_SKIP=2,4,6                      (default 2,4,6)
#   FIH_LEVEL=OFF|LOW|MEDIUM|HIGH       (default MEDIUM)
#   FIH_PARALLEL=1                      run the rows at the same time
#
# TF-M and its test repositories are cloned once per row, at the commit
# MCUboot's FIH CI pins (ci/fih-tests_config.sh), into a volume named
# mcuboot-pqc-fih-src-<row>.  Every row but classical applies
# fih/tfm-mldsa.patch, a test-only TF-M change.  Results go to ci/pqc_docker/out/fih-<row>-*.
#
# Each test waits fixed times (0.5 s) for QEMU, as fi_tester_gdb.sh does, so
# run on an otherwise idle machine: a slow boot reads as "did not boot".

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(git -C "$here" rev-parse --show-toplevel)"
image="${PQC_FIH_IMAGE:-mcuboot-pqc-fih:local}"
build_type="${FIH_BUILD_TYPE:-RELEASE}"
skip="${FIH_SKIP:-2,4,6}"
level="${FIH_LEVEL:-MEDIUM}"
if (( $# )); then
    rows=("$@")
else
    rows=(classical classical-keyhash hybrid-pq hybrid-classical
          hybrid-pq-keyhash transition-both)
fi

[[ -d "$repo/ext/mldsa-native/mldsa" ]] || {
    echo "fih.sh: ext/mldsa-native is not checked out" >&2; exit 1; }

docker build -q --target fih -t "$image" "$here" >/dev/null

mkdir -p "$here/out"
stamp=$(date +%Y%m%d-%H%M%S)

run_row() {
    local row=$1
    docker run --rm \
        -v "mcuboot-pqc-fih-src-$row:/root/work/tfm" \
        -v "$repo:/root/work/tfm/mcuboot:ro" \
        -v "$here/out:/out" \
        "$image" \
        /root/work/tfm/mcuboot/ci/pqc_docker/fih/fih_row.sh \
            "$row" "$build_type" "$skip" "$level"
}

declare -a pids=()
for row in "${rows[@]}"; do
    log="$here/out/fih-$row-$stamp.log"
    if [[ "${FIH_PARALLEL:-0}" == 1 ]]; then
        run_row "$row" >"$log" 2>&1 &
        pids+=($!)
        echo "started $row (log: $log)"
    else
        set +e
        run_row "$row" 2>&1 | tee "$log"
        echo "rc=${PIPESTATUS[0]}" >>"$log"
        set -e
    fi
done
for i in "${!pids[@]}"; do
    set +e
    wait "${pids[$i]}"
    echo "rc=$?" >>"$here/out/fih-${rows[$i]}-$stamp.log"
    set -e
done

echo
echo "==== FIH summary ($build_type, skip $skip, level $level) ===="
for row in "${rows[@]}"; do
    log="$here/out/fih-$row-$stamp.log"
    echo "$row: $(grep -a "^FIH result:" "$log" | tail -1 | sed 's/^FIH result: //' || true)"
done
# Compare with the classical rows (from this run or the last one in out/).
compare=("${rows[@]}")
for base in classical-keyhash classical; do
    [[ " ${rows[*]} " == *" $base "* ]] || compare=("$base" "${compare[@]}")
done
set +e
docker run --rm -v "$here/out:/out:ro" -v "$here/fih:/fih:ro" \
    --entrypoint /opt/venv/bin/python "$image" \
    /fih/compare_boots.py /out "${compare[@]}"
failed=$?
set -e
echo "Logs and results: $here/out/fih-<row>-$stamp.log, fih-<row>-fih_test_output.yaml"
exit $failed
