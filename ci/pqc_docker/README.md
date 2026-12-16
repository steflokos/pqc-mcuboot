<!--
  - SPDX-License-Identifier: Apache-2.0
-->

# ML-DSA test container

This is a reproducible environment for testing MCUboot's ML-DSA support
([docs/pqc.md](../../docs/pqc.md)) with the project's own simulator and imgtool
tests.

    git submodule update --init --recursive
    ci/pqc_docker/run.sh all

## Targets

| Target | What it runs |
|---|---|
| `baseline` | A few classical simulator rows, to check the environment |
| `regress` | The classical simulator rows that the ML-DSA changes touch |
| `sim` | The ML-DSA and hybrid simulator rows (`MLDSA_ROWS` in `pqc_run.sh`) |
| `imgtool` | The imgtool pytest suite |
| `interop` | Images signed by imgtool, booted by simulator builds (`interop.sh`) |
| `footprint` | Cortex-M4 code size and worst-case stack of the verifier (`footprint.sh`) |
| `all` | `regress sim imgtool interop footprint` |
| `rows "a b,c"` | Any simulator feature rows, comma-separated |
| `shell` | A shell in the container |

Each run writes a log to `ci/pqc_docker/out/` (git-ignored).

## What is pinned

- Base image: `rust:<version>-trixie`, by digest, which brings Debian 13,
  Python 3.13, OpenSSL 3.5 and gcc 14. The `Dockerfile` adds arm-none-eabi-gcc.
- Rust crates: `Cargo.lock`, used with `--locked`. `CARGO_LOCKED=0` lets cargo
  update it.
- Python packages: `requirements.lock`, generated from `requirements.in` with
  `run.sh lock`.
- mldsa-native: the submodule commit the superproject records (v2.1.0).
  Before each run, `run.sh` checks out the commit `MLDSA_REF` selects, prints
  it, and records it in the log:

| `MLDSA_REF` | Commit tested |
|---|---|
| `recorded` (default) | the commit the superproject records, the one that ships |
| `upstream` | tip of upstream `main`, to try an update |
| `<tag or commit>` | exactly that one, e.g. a new release before updating the pin |

After a run with another commit, `git submodule update ext/mldsa-native` goes
back to the recorded one.

## Other settings

- `PQC_JOBS`: the number of test threads.
- `PQC_TARGET_VOLUME`: the Docker volume used as the cargo target directory
  (default `mcuboot-pqc-target`). Give a second name to run two targets at once.

Build output and the cargo registry live in named Docker volumes, so the
checkout stays clean. `docker volume rm` removes them.

## Fault-injection hardening

`fih.sh` runs MCUboot's fault-injection kit (`ci/fih_test_docker`) in the
`fih` stage of the same Dockerfile, which adds QEMU and GDB:

    ci/pqc_docker/fih.sh                     # all rows, one after another
    FIH_PARALLEL=1 ci/pqc_docker/fih.sh      # all rows at once
    ci/pqc_docker/fih.sh hybrid-pq           # one row

The kit builds TF-M for the emulated MPS2 AN521 board with this checkout as
BL2, damages the image, and then, for every instruction around each
`FIH_CALL` in BL2, skips 2, 4 or 6 bytes with GDB. `fih/fih_row.sh` then
does the same for every instruction of the signature verifiers:
`bootutil_verify_sig` and, in the ML-DSA rows, `bootutil_verify_sig_mldsa` and
`bootutil_hybrid_sig_policy`. Their calls into the crypto code are plain C
calls, which the kit does not probe. A skip that boots the damaged image is a
finding. The two classical rows are the baseline: the summary
(`fih/compare_boots.py`) fails a row only for boots that neither of them has,
keyed by source line, skip size and instruction.

| Row | Signatures | Damaged |
|---|---|---|
| `classical` | EC-P256 (the board default) | EC |
| `classical-keyhash` | EC-P256 with a key hash in the image instead of built-in keys, as in the ML-DSA rows | EC |
| `hybrid-pq` | EC-P256 + ML-DSA-65, both required | ML-DSA |
| `hybrid-classical` | EC-P256 + ML-DSA-65, both required | EC |
| `hybrid-pq-keyhash` | EC-P256 + ML-DSA-65, both required | ML-DSA key hash: the key is unknown, so `bootutil_hybrid_sig_policy()` must reject |
| `transition-both` | EC-P256 + ML-DSA-65, with `MCUBOOT_SIGN_HYBRID_ALLOW_SINGLE` | both signatures: one bad signature alone could simply be removed, and transition mode accepts the other |
| `hybrid-pq-double` (only when named) | as `hybrid-pq`, with `MCUBOOT_MLDSA_DOUBLE_VERIFY` | ML-DSA |

`FIH_BUILD_TYPE`, `FIH_SKIP` and `FIH_LEVEL` select the build type, skip sizes
and hardening profile, as in `.github/workflows/fih_tests.yaml` (defaults:
`RELEASE`, `2,4,6`, `MEDIUM`). Results and logs go to `out/fih-<row>-*`.

- TF-M is the commit MCUboot's FIH CI pins (`ci/fih-tests_config.sh`), cloned
  into a volume per row (`mcuboot-pqc-fih-src-<row>`).
- Every row but `classical` applies `fih/tfm-mldsa.patch`, a test-only TF-M
  change. It adds the ML-DSA options, the ML-DSA test key table
  (`fih/tfm_mldsa_keys.c`), hybrid signing in TF-M's `wrapper.py`, the missing
  `bootutil_key_cnt` for embedded EC keys, and a 24 KiB BL2 stack.
- Each test waits fixed times for QEMU (`fi_tester_gdb.sh`), so run on an
  otherwise idle machine; a slow boot reads as "did not boot".
- The kit had three problems, fixed here, that each made a run pass whatever
  the bootloader did:
  - `execute_test.sh` passed the profile as `-DMCUBOOT_FIH_PROFILE="MEDIUM"`.
    The quotes reach the compiler flags, MCUboot sees no known profile, and
    every build was at `OFF`.
  - `fi_tester_gdb.sh` recognised a boot only by "Secure image initializing",
    which TF-M at the pinned commit no longer prints. It now also accepts
    "Jumping to the first image slot" (BL2) and "Booting TF-M", with both
    logs enabled.
  - `damage_image.py` damaged RSA signatures only, so the board's EC-P256
    image was left intact. It now damages any classical or ML-DSA signature,
    changes the last byte rather than the first (the first byte of an ECDSA
    signature is the DER tag, which MCUboot's PSA path skips), and fails if
    it finds nothing to damage.
- With those fixed, the classical rows at `MEDIUM` boot for skips at two
  places this branch does not change, which the summary counts as baseline:
  the `img_mask` store in `boot_go_for_image_id()` (`loader.c`, every row),
  and, with built-in keys, a branch in `parse_signature_from_rfc5480_encoding()`
  (`bootutil/crypto/ecdsa.h`, inlined into `bootutil_verify_sig()`) whose skip
  falls through into the success path.
- MCUboot's CI also runs skip sizes 8 and 10, but only fails on 2, 4 and 6.
  This harness runs 2, 4 and 6 by default. Other sizes run with, for example,
  `FIH_SKIP=8 ci/pqc_docker/fih.sh classical hybrid-pq`, and the summary then
  fails a row on any boot outside the baseline at those sizes too.

## Test keys

`root-mldsa-{44,65,87}.pem` and `sim/mcuboot-sys/csupport/mldsa_keys.h` are made
from fixed seeds by `gen_test_keys.py`. `gen_test_keys.py --check` confirms
that they match. The simulator's Rust signer derives the same keys from the same
seeds, and a unit test (`sim/src/mldsa.rs`) checks this. These keys are public
test keys and must never be used in a product.
