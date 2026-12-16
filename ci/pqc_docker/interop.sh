#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# imgtool -> simulator interop.  Signs images with imgtool (pyca/OpenSSL
# ML-DSA) using the simulator's test keys, then boots each one in a simulator
# build (mldsa-native verifier) and checks that it is accepted or rejected as
# the build's policy says.  Runs inside the container (ci/pqc_docker/run.sh
# interop) or, with imgtool's Python dependencies and cargo installed, in any
# checkout (the Sim workflow's imgtool-interop job);
# sim/tests/imgtool_interop.rs does the booting.

set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.."
root=$PWD

out=$(mktemp -d "${TMPDIR:-/tmp}/interop.XXXXXX")
trap 'rm -rf "$out"' EXIT

FAILED=0
RESULTS=()

imgtool() {
    PYTHONPATH="$root/scripts" python3 -m imgtool.main "$@"
}

# A 24 KiB payload, the same on every run.
python3 - "$out/app.bin" <<'EOF'
import hashlib, sys
data = b"".join(hashlib.sha256(i.to_bytes(4, "little")).digest() for i in range(768))
open(sys.argv[1], "wb").write(data)
EOF

sign() {
    # sign <name> <imgtool key args...>
    local name=$1
    shift
    imgtool sign --header-size 32 --pad-header --align 8 --version 1.2.3+4 \
        --slot-size 0x20000 "$@" "$out/app.bin" "$out/$name.bin" >/dev/null ||
        { echo "imgtool sign failed for $name"; exit 1; }
}

tamper() {
    # Flip one payload byte: hash check must fail.
    python3 - "$out/$1.bin" "$out/$1-tampered.bin" <<'EOF'
import sys
data = bytearray(open(sys.argv[1], "rb").read())
data[32 + 100] ^= 0x01
open(sys.argv[2], "wb").write(bytes(data))
EOF
}

boot() {
    # boot "<features>" <image> <accept|reject> ["<text the boot log must contain>"]
    local features=$1 image=$2 expect=$3 want_log=${4:-}
    local log="$out/boot.log"
    echo "--- [$features] $image: expect $expect${want_log:+, log: $want_log}"
    # RUST_LOG=warn shows the bootloader's warnings and errors.
    (cd sim && RUST_LOG=warn MCUBOOT_SIM_EXTERNAL_IMAGE="$out/$image.bin" \
        MCUBOOT_SIM_EXTERNAL_EXPECT="$expect" \
        cargo test -q --locked --features "$features" --test imgtool_interop \
        -- --nocapture) >"$log" 2>&1
    local rc=$?
    if [[ $rc -eq 0 && -n "$want_log" ]] && ! grep -qF "$want_log" "$log"; then
        echo "expected in the boot log, not found: $want_log"
        rc=1
    fi
    if [[ $rc -ne 0 ]]; then
        tail -40 "$log"
    fi
    if [[ $rc -eq 0 ]]; then
        RESULTS+=("PASS  [$features] $image -> $expect")
    else
        RESULTS+=("FAIL  [$features] $image -> $expect")
        FAILED=1
    fi
}

# --- Images -----------------------------------------------------------------
sign ed25519           -k root-ed25519.pem
sign mldsa44           -k root-mldsa-44.pem
sign mldsa65           -k root-mldsa-65.pem
sign mldsa87-sha512    -k root-mldsa-87.pem --sha 512
sign hybrid-ed25519-65 -k root-ed25519.pem --pq-key root-mldsa-65.pem
sign hybrid-ecp256-44  -k root-ec-p256.pem --pq-key root-mldsa-44.pem
sign hybrid-rsa-44     -k root-rsa-2048.pem --pq-key root-mldsa-44.pem
sign hybrid-ed25519-65-ctx -k root-ed25519.pem --pq-key root-mldsa-65.pem \
    --mldsa-context MCUboot-sim
tamper mldsa65
tamper hybrid-ed25519-65

# Cross-check with imgtool's own verifier before booting.
imgtool verify -k root-ed25519.pem --pq-key root-mldsa-65.pem \
    "$out/hybrid-ed25519-65.bin" >/dev/null || { echo "imgtool verify failed"; exit 1; }
imgtool verify -k root-ed25519.pem --pq-key root-mldsa-65.pem \
    --mldsa-context MCUboot-sim "$out/hybrid-ed25519-65-ctx.bin" >/dev/null ||
    { echo "imgtool verify --mldsa-context failed"; exit 1; }

# --- ML-DSA only --------------------------------------------------------------
boot "sig-mldsa44"        mldsa44                  accept
boot "sig-mldsa65"        mldsa65                  accept
boot "sig-mldsa65"        mldsa65-tampered         reject
boot "sig-mldsa65"        ed25519                  reject
boot "sig-mldsa65"        hybrid-ed25519-65        accept
boot "sig-mldsa87 sha512" mldsa87-sha512           accept

# --- Hybrid, strict (both signatures required) ----------------------------------
boot "sig-ed25519 sig-mldsa65" hybrid-ed25519-65          accept
boot "sig-ed25519 sig-mldsa65" hybrid-ed25519-65-tampered reject
boot "sig-ed25519 sig-mldsa65" ed25519                    reject \
    "Image has no valid ML-DSA signature (hybrid mode needs both)"
boot "sig-ed25519 sig-mldsa65" mldsa65                    reject \
    "Image has no valid classical signature (hybrid mode needs both)"
boot "sig-ecdsa sig-mldsa44"   hybrid-ecp256-44           accept
boot "sig-rsa sig-mldsa44"     hybrid-rsa-44              accept

# --- Hybrid, transition (either signature accepted, with a warning) -------------
boot "sig-ed25519 sig-mldsa65 sig-hybrid-allow-single" hybrid-ed25519-65 accept
boot "sig-ed25519 sig-mldsa65 sig-hybrid-allow-single" ed25519           accept \
    "Hybrid transition mode: image accepted with a classical signature only"
boot "sig-ed25519 sig-mldsa65 sig-hybrid-allow-single" mldsa65           accept \
    "Hybrid transition mode: image accepted with an ML-DSA signature only"
boot "sig-ed25519 sig-mldsa65 sig-hybrid-allow-single" mldsa65-tampered  reject

# --- Context string (MCUBOOT_MLDSA_CONTEXT = "MCUboot-sim") ---------------------
boot "sig-ed25519 sig-mldsa65 mldsa-context" hybrid-ed25519-65-ctx accept
boot "sig-ed25519 sig-mldsa65 mldsa-context" hybrid-ed25519-65     reject \
    "Image has an invalid ML-DSA signature"
boot "sig-ed25519 sig-mldsa65"               hybrid-ed25519-65-ctx reject \
    "Image has an invalid ML-DSA signature"

echo
printf '%s\n' "${RESULTS[@]}"
exit $FAILED
