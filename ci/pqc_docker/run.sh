#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Host-side entry point for the ML-DSA test container.
#
#   ci/pqc_docker/run.sh [target ...]     e.g. all, sim, imgtool, regress
#   ci/pqc_docker/run.sh rows "sig-mldsa65,sig-ed25519 sig-mldsa65"
#   ci/pqc_docker/run.sh shell
#   ci/pqc_docker/run.sh lock             regenerate requirements.lock
#
# mldsa-native is pinned: the superproject records the commit that ships.
# Before each run the submodule is checked out at a commit MLDSA_REF selects:
#   MLDSA_REF=recorded   (default) the recorded commit, the one that ships
#   MLDSA_REF=upstream   tip of upstream main, to try an update
#   MLDSA_REF=<ref>      a tag or commit, e.g. a candidate release
# The commit under test is printed and written into the run log.  After a run
# with another commit, `git submodule update ext/mldsa-native` goes back to
# the recorded one.
#
# Other knobs: CARGO_LOCKED=0 lets cargo update Cargo.lock, PQC_JOBS sets the
# test thread count, PQC_TARGET_VOLUME names the build-cache volume (use a
# second one to run two targets at once).

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(git -C "$here" rev-parse --show-toplevel)"
image="${PQC_IMAGE:-mcuboot-pqc:local}"
base_image="rust:1.100.1-trixie@sha256:df62ac7989cb1de3fe91497ed50fdb5148534baafcb75bdabef0a5f7b965f7a2"
mldsa_path="ext/mldsa-native"

die() { echo "run.sh: $*" >&2; exit 1; }

if [[ "${1:-}" == "lock" ]]; then
    docker run --rm -v "$here:/in:ro" "$base_image" bash -c '
        set -e
        apt-get update -qq >/dev/null
        apt-get install -y -qq --no-install-recommends python3 python3-venv >/dev/null
        python3 -m venv /tmp/v
        /tmp/v/bin/pip install -q --no-cache-dir -r /in/requirements.in
        echo "# Generated from requirements.in inside rust:1.100.1-trixie ($(python3 --version))."
        echo "# Regenerate with: ci/pqc_docker/run.sh lock"
        /tmp/v/bin/pip freeze --all | grep -v -E "^(pip|setuptools|wheel)=="
    ' > "$here/requirements.lock"
    echo "Wrote $here/requirements.lock"
    exit 0
fi

# --- Submodules ------------------------------------------------------------
missing=()
[[ -f "$repo/ext/mbedtls-3.6.0/include/mbedtls/version.h" ]] || missing+=("ext/mbedtls-3.6.0")
[[ -f "$repo/ext/mbedtls-4.1.0/tf-psa-crypto/CMakeLists.txt" ]] || missing+=("ext/mbedtls-4.1.0 (nested tf-psa-crypto)")
if git -C "$repo" config -f .gitmodules --get "submodule.$mldsa_path.path" >/dev/null 2>&1; then
    [[ -d "$repo/$mldsa_path/mldsa" ]] || missing+=("$mldsa_path")
fi
if (( ${#missing[@]} )); then
    echo "Missing submodule checkouts: ${missing[*]}" >&2
    echo "Run from $repo:" >&2
    echo "  git submodule update --init --recursive ext/mbedtls-3.6.0 ext/mbedtls-4.1.0 $([[ " ${missing[*]} " == *mldsa* ]] && echo "$mldsa_path")" >&2
    exit 1
fi

# --- mldsa-native: the pinned commit, unless MLDSA_REF says otherwise -------
mldsa_commit="(not present)"
if [[ -d "$repo/$mldsa_path/mldsa" ]]; then
    ref="${MLDSA_REF:-recorded}"
    case "$ref" in
        recorded)
            git -C "$repo" submodule update "$mldsa_path"
            ;;
        upstream)
            echo "Moving $mldsa_path to upstream main..."
            git -C "$repo/$mldsa_path" fetch -q origin main \
                || die "could not reach upstream"
            git -C "$repo/$mldsa_path" checkout -q --detach FETCH_HEAD
            ;;
        *)
            git -C "$repo/$mldsa_path" fetch -q --tags origin "$ref" 2>/dev/null || true
            git -C "$repo/$mldsa_path" checkout -q --detach "$ref" \
                || die "cannot check out mldsa-native $ref"
            ;;
    esac
    mldsa_commit="$(git -C "$repo/$mldsa_path" describe --tags --always) $(git -C "$repo/$mldsa_path" rev-parse HEAD) ($(git -C "$repo/$mldsa_path" log -1 --format=%cs))"
    if [[ "$ref" != recorded ]]; then
        echo "Note: $mldsa_path is not at the recorded commit now; 'git submodule update $mldsa_path' restores it."
    fi
fi
echo "mldsa-native under test: $mldsa_commit"

# --- Image -----------------------------------------------------------------
echo "Building $image (cached after the first run)..."
docker build -q --target pqc -t "$image" "$here" >/dev/null ||
    die "docker build failed; rerun: docker build --target pqc $here"

# --- Run -------------------------------------------------------------------
mkdir -p "$here/out"
log="$here/out/$(date +%Y%m%d-%H%M%S)-${1:-help}.log"
tty_flag=()
[[ -t 0 && -t 1 ]] && tty_flag=(-it)

set +e
docker run --rm ${tty_flag[@]+"${tty_flag[@]}"} \
    -v "$repo:/work" \
    -v mcuboot-pqc-cargo-registry:/usr/local/cargo/registry \
    -v mcuboot-pqc-cargo-git:/usr/local/cargo/git \
    -v "${PQC_TARGET_VOLUME:-mcuboot-pqc-target}:/cache/target" \
    -e MLDSA_COMMIT="$mldsa_commit" \
    -e CARGO_LOCKED="${CARGO_LOCKED:-1}" \
    -e PQC_JOBS="${PQC_JOBS:-}" \
    "$image" "$@" 2>&1 | tee "$log"
rc=${PIPESTATUS[0]}
set -e
echo "Log: $log"
exit "$rc"
