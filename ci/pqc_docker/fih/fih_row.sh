#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Runs one fault-injection row inside the FIH container (see ../fih.sh).
#
#   fih_row.sh <row> <BUILD_TYPE> <SKIP_SIZES> <FIH_LEVEL>
#
# Layout (ci/fih_test_docker/paths.sh): /root/work/tfm holds TF-M, tf-m-tests
# and tf-m-extras (a named volume), /root/work/tfm/mcuboot is this checkout
# (read-only), and /out receives the results.

set -euo pipefail

row=$1 build_type=$2 skip_sizes=$3 fih_level=$4

# Never leave an older run's results behind for the summary to read.
rm -f "/out/fih-$row-fih_test_output.yaml" "/out/fih-$row-fih_manifest.csv"

work=/root/work/tfm
mcuboot=$work/mcuboot
tfm=$work/trusted-firmware-m

# TFM_TAG: the TF-M commit MCUboot's own FIH CI uses.
# shellcheck source=/dev/null
source "$mcuboot/ci/fih-tests_config.sh" >/dev/null 2>&1

# --- Sources, as ci/fih-tests_install.sh fetches them -------------------------
if [[ ! -d $tfm/.git ]]; then
    echo "Fetching TF-M $TFM_TAG and its test repositories"
    git clone -q --filter=blob:none https://github.com/TrustedFirmware-M/trusted-firmware-m "$tfm"
    git -C "$tfm" checkout -q "$TFM_TAG"
    # shellcheck source=/dev/null
    source "$tfm/lib/ext/tf-m-tests/version.txt"
    extras=$(grep TFM_EXTRAS_REPO_VERSION "$tfm/config/config_base.cmake" | cut -d '"' -f 2,2)
    git clone -q --filter=blob:none https://github.com/TrustedFirmware-M/tf-m-tests.git "$work/tf-m-tests"
    git -C "$work/tf-m-tests" checkout -q "$version"
    git clone -q --filter=blob:none https://github.com/TrustedFirmware-M/tf-m-extras.git "$work/tf-m-extras"
    git -C "$work/tf-m-extras" checkout -q "$extras"
fi

# Every row starts from a clean, unpatched TF-M tree and empty build dirs.
git -C "$tfm" checkout -q -f "$TFM_TAG"
git -C "$tfm" clean -q -fdx

# --- Row configuration -----------------------------------------------------------
# AN521 defaults: EC-P256 signatures, PSA crypto, built-in keys.  The ML-DSA
# rows keep EC-P256 as the classical half, embed key hashes in the image
# (no built-in keys) and add an ML-DSA-65 signature.  Both classical rows are
# baselines: classical-keyhash has the ML-DSA rows' key setup without ML-DSA,
# so the classical verifier is compiled as in those rows.  Rows other than
# classical need fih/tfm-mldsa.patch (patch=1).
keyhash_args="-DMCUBOOT_BUILTIN_KEY=OFF -DMCUBOOT_HW_KEY=OFF"
mldsa_args="-DMCUBOOT_SIGN_MLDSA_LEVEL=65 $keyhash_args"
patch=1
case $row in
    classical)
        damage=SIGNATURE; extra=""; pq_key=""; patch=0 ;;
    classical-keyhash)
        damage=SIGNATURE; extra=$keyhash_args; pq_key="" ;;
    hybrid-pq)
        damage=PQ_SIGNATURE; extra=$mldsa_args; pq_key=root-mldsa-65.pem ;;
    hybrid-classical)
        damage=SIGNATURE; extra=$mldsa_args; pq_key=root-mldsa-65.pem ;;
    hybrid-pq-keyhash)
        # Unknown ML-DSA key: the signature is skipped and the hybrid rule
        # (bootutil_hybrid_sig_policy) must reject the image.
        damage=PQ_KEYHASH; extra=$mldsa_args; pq_key=root-mldsa-65.pem ;;
    transition-both)
        # Transition mode accepts either signature alone, so an image with one
        # bad signature can be made bootable just by removing it.  What it
        # must still refuse is an image with no valid signature at all.
        damage=ALL_SIGNATURES
        extra="$mldsa_args -DMCUBOOT_SIGN_HYBRID_ALLOW_SINGLE=ON"
        pq_key=root-mldsa-65.pem ;;
    hybrid-pq-double)
        # Not a default row: hybrid-pq with MCUBOOT_MLDSA_DOUBLE_VERIFY.
        damage=PQ_SIGNATURE
        extra="$mldsa_args -DMCUBOOT_MLDSA_DOUBLE_VERIFY=ON"
        pq_key=root-mldsa-65.pem ;;
    *)
        echo "fih_row.sh: unknown row '$row'" >&2; exit 2 ;;
esac

if (( patch )); then
    git -C "$tfm" apply "$mcuboot/ci/pqc_docker/fih/tfm-mldsa.patch"
fi
if [[ -n $pq_key ]]; then
    export MCUBOOT_PQ_KEY=$mcuboot/$pq_key
fi
export FIH_EXTRA_CMAKE_ARGS=$extra
# The kit's damage_image.py imports imgtool; use this checkout's copy (the
# upstream FIH image installs it from PyPI instead).
export PYTHONPATH=$mcuboot/scripts${PYTHONPATH:+:$PYTHONPATH}

echo "==== FIH row: $row ===="
echo "TF-M:        $TFM_TAG$( (( patch )) && echo " + ci/pqc_docker/fih/tfm-mldsa.patch")"
echo "mldsa-native: $(git -C "$mcuboot/ext/mldsa-native" rev-parse HEAD 2>/dev/null || echo n/a)"
echo "build=$build_type skip=$skip_sizes level=$fih_level damage=$damage"
echo "cmake extra: ${extra:-none}"

# MCUboot's own driver: build TF-M with this checkout as BL2, damage the
# image, skip instructions around every FIH_CALL and report.
set +e
"$mcuboot/ci/fih_test_docker/execute_test.sh" \
    "$skip_sizes" "$build_type" "$damage" "$fih_level"
rc=$?
set -e

build=$tfm/build

# The kit only probes the instructions around each FIH_CALL.  The calls into
# the crypto code are plain C calls inside the verifier functions, so probe
# those functions whole as well, and the hybrid rule with them.  The results
# join the kit's: the summary compares them with the classical row too.
# The damaged image is still in place (run_fi_test.sh does not restore it).
# If a probe cannot run, the results are not published, so the summary
# reports the row as failed rather than passing it on partial results.
probe_ok=1
if [[ -f $build/fih_test_output.yaml ]]; then
    axf=$tfm/build_spe/bin/bl2.axf
    funcs=(bootutil_verify_sig)
    if [[ -n $pq_key ]]; then
        funcs+=(bootutil_verify_sig_mldsa bootutil_hybrid_sig_policy)
    fi
    IFS=', ' read -r -a sizes <<< "$skip_sizes"
    for fn in "${funcs[@]}"; do
        addr="" size=""
        read -r addr size < <(arm-none-eabi-nm -S "$axf" |
            awk -v f="$fn" '$4 == f { print $1, $2 }') || true
        if [[ -z $addr || -z $size ]]; then
            echo "fih_row.sh: $fn not found in $axf" >&2
            probe_ok=0
            continue
        fi
        start=$(printf '0x%x' $(( 0x$addr & ~1 )))
        end=$(printf '0x%x' $(( (0x$addr & ~1) + 0x$size - 2 )))
        for s in "${sizes[@]}"; do
            echo "Probe $fn ($start-$end) with skip size $s" >&2
            if ! (cd "$build" && "$mcuboot/ci/fih_test_docker/fi_tester_gdb.sh" \
                    "$build" "$start" "$end" --skip "$s") \
                    >> "$build/fih_test_output.yaml"; then
                echo "fih_row.sh: probe of $fn failed" >&2
                probe_ok=0
            fi
        done
    done
fi

if (( ! probe_ok )); then
    rm -f "$build/fih_test_output.yaml"
fi
for f in fih_test_output.yaml fih_manifest.csv; do
    if [[ -f $build/$f ]]; then cp "$build/$f" "/out/fih-$row-$f"; fi
done

# One line for the host summary.  execute_test.sh itself only fails on a
# successful boot for skip 2,4,6 at MEDIUM, so always report the boot count.
# The probes leave a line of progress dots open on stderr: end it first, as
# the host greps for "^FIH result:".
echo >&2
if [[ -f $build/fih_test_output.yaml ]]; then
    (cd "$mcuboot/ci/fih_test_docker" && python3 - "$build/fih_test_output.yaml" <<'EOF'
import sys
from utils import CATEGORIES, parse_yaml_file
s = parse_yaml_file(sys.argv[1])[0]
landed = s[CATEGORIES['SUCCESS']] - s[CATEGORIES['ADDRES_NOEXEC']]
print("FIH result: {} skip tests, {} landed, {} booted, {} failed to run".format(
    s[CATEGORIES['TOTAL']], landed, s[CATEGORIES['BOOT']], s[CATEGORIES['FAILED']]))
EOF
    )
fi
echo "exit=$rc"
exit $rc
