#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# In-container test driver for MCUboot's ML-DSA support.  Invoked through
# ci/pqc_docker/run.sh; see `help` below for the targets.

set -uo pipefail

cd /work

# --- Simulator feature rows --------------------------------------------------
# Each entry is one `cargo test --features "<entry>"` run; "none" means no
# features.  Rows containing "psa" run single-threaded, as in ci/sim_run.sh.

# Classical configurations exercising the code paths the ML-DSA work touches
# (signature validation, key lookup, TLV handling).  They must keep passing
# unchanged.
REGRESS_ROWS=(
    "none"
    "sig-rsa"
    "sig-rsa3072"
    "sig-ecdsa"
    "sig-ecdsa-mbedtls"
    "sig-ed25519"
    "sig-ed25519 sig-second-key"
    "sig-ecdsa-psa"
    "sig-ecdsa-psa sig-p384"
    "sig-ecdsa-psa mbedtls-v4"
    "enc-kw"
    "sig-ed25519 enc-x25519 validate-primary-slot"
    "sig-rsa enc-rsa validate-primary-slot"
    "sig-ecdsa enc-ec256 validate-primary-slot"
    "sig-rsa validate-primary-slot ram-load"
    "sig-rsa validate-primary-slot direct-xip"
    "sig-ecdsa hw-rollback-protection multiimage"
    "custom-crypto"
)

# Quick environment check before any ML-DSA code exists.
BASELINE_ROWS=(
    "none"
    "sig-ed25519"
    "sig-ecdsa-psa mbedtls-v4"
)

# ML-DSA-only and hybrid rows.
MLDSA_ROWS=(
    "sig-mldsa44"
    "sig-mldsa65"
    "sig-mldsa87"
    "sig-mldsa65 sha512"
    "sig-mldsa87 sha512"
    "sig-mldsa65 overwrite-only"
    "sig-mldsa65 swap-move"
    "sig-mldsa65 swap-offset"
    "sig-mldsa65 validate-primary-slot"
    "sig-mldsa65 validate-primary-slot ram-load"
    "sig-mldsa65 validate-primary-slot direct-xip"
    "sig-mldsa65 multiimage"
    "sig-ed25519 sig-mldsa65"
    "sig-ed25519 sig-mldsa65 sig-hybrid-allow-single"
    "sig-ed25519 sig-mldsa65 mldsa-context"
    "sig-ecdsa sig-mldsa65 mldsa-double-verify"
    "sig-mldsa87 mldsa-no-reduce-ram"
    "sig-ecdsa sig-mldsa44"
    "sig-rsa sig-mldsa44"
    "sig-ecdsa-psa sig-p384 sig-mldsa87"
    "sig-ed25519 sig-mldsa65 enc-x25519 validate-primary-slot"
    "sig-rsa sig-mldsa65 enc-kw validate-primary-slot"
    "sig-ecdsa sig-mldsa65 hw-rollback-protection multiimage"
)

# --- Helpers ---------------------------------------------------------------
declare -a RESULTS=()
FAILED=0

banner() { printf '\n==== %s ====\n' "$*"; }

env_report() {
    banner "Environment"
    echo "rustc:          $(rustc --version)"
    echo "cargo:          $(cargo --version)"
    echo "python:         $(python3 --version 2>&1)"
    echo "cryptography:   $(python3 -c 'import cryptography; print(cryptography.__version__)')"
    echo "openssl:        $(openssl version)"
    echo "gcc:            $(gcc --version | head -1)"
    echo "arm-none-eabi:  $(arm-none-eabi-gcc --version | head -1)"
    echo "mldsa-native:   ${MLDSA_COMMIT:-unknown}"
    echo "mcuboot HEAD:   $(git rev-parse --short HEAD) ($(git status --porcelain | wc -l | tr -d ' ') uncommitted paths)"
}

record() {
    # record <name> <rc>
    if [[ "$2" -eq 0 ]]; then
        RESULTS+=("PASS  $1")
    else
        RESULTS+=("FAIL  $1")
        FAILED=1
    fi
}

cargo_locked_flag() {
    [[ "${CARGO_LOCKED:-1}" == "1" ]] && echo "--locked"
}

run_rows() {
    local row features test_args rc
    for row in "$@"; do
        features=()
        [[ "$row" != "none" ]] && features=(--features "$row")
        # PSA rows share global crypto state and must run on one thread, as
        # in ci/sim_run.sh; PQC_JOBS caps the thread count of the others.
        test_args=()
        if [[ "$row" == *psa* ]]; then
            test_args=(-- --test-threads=1)
        elif [[ -n "${PQC_JOBS:-}" ]]; then
            test_args=(-- "--test-threads=$PQC_JOBS")
        fi
        banner "sim: $row"
        (cd sim && time cargo test $(cargo_locked_flag) "${features[@]}" "${test_args[@]}")
        rc=$?
        record "sim [$row]" "$rc"
    done
}

split_rows() {
    # Turn "a b,c d" into one row per comma-separated entry.
    local IFS=','
    read -ra ROWS <<< "$1"
}

target_imgtool() {
    banner "imgtool pytest"
    (cd scripts && PYTHONPATH=/work/scripts python3 -m pytest -p no:cacheprovider -q)
    record "imgtool pytest" $?
}

target_interop() {
    banner "imgtool -> simulator interop"
    if [[ ! -x ci/pqc_docker/interop.sh ]]; then
        echo "interop.sh not present yet"
        record "interop" 1
        return
    fi
    ci/pqc_docker/interop.sh
    record "interop" $?
}

target_footprint() {
    banner "Cortex-M footprint (report only)"
    if [[ ! -x ci/pqc_docker/footprint.sh ]]; then
        echo "footprint.sh not present yet"
        record "footprint" 1
        return
    fi
    ci/pqc_docker/footprint.sh
    record "footprint" $?
}

summary() {
    banner "Summary"
    printf '%s\n' "${RESULTS[@]}"
    echo "mldsa-native: ${MLDSA_COMMIT:-unknown}"
}

usage() {
    cat <<EOF
Targets (several may be given):
  baseline     a few classical sim rows, to check the environment
  regress      classical sim rows touched by the ML-DSA changes
  sim          ML-DSA and hybrid sim rows
  imgtool      imgtool pytest suite
  interop      imgtool-signed images booted by the simulator
  footprint    arm-none-eabi .text / stack report for the ML-DSA verifier
  all          regress sim imgtool interop footprint
  rows "<f1>,<f2 f3>"   arbitrary sim feature rows
  shell        interactive shell in the container
EOF
}

# --- Main ------------------------------------------------------------------
[[ $# -eq 0 ]] && set -- help

case "$1" in
    help|-h|--help) usage; exit 0 ;;
    shell) exec bash ;;
esac

env_report

while [[ $# -gt 0 ]]; do
    case "$1" in
        baseline)  run_rows "${BASELINE_ROWS[@]}" ;;
        regress)   run_rows "${REGRESS_ROWS[@]}" ;;
        sim)       run_rows "${MLDSA_ROWS[@]}" ;;
        imgtool)   target_imgtool ;;
        interop)   target_interop ;;
        footprint) target_footprint ;;
        all)
            run_rows "${REGRESS_ROWS[@]}" "${MLDSA_ROWS[@]}"
            target_imgtool
            target_interop
            target_footprint
            ;;
        rows)
            shift
            [[ $# -gt 0 ]] || { echo "rows needs a list" >&2; exit 2; }
            split_rows "$1"
            run_rows "${ROWS[@]}"
            ;;
        *) echo "unknown target: $1" >&2; usage; exit 2 ;;
    esac
    shift
done

summary
exit "$FAILED"
