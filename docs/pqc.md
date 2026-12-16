<!--
  - SPDX-License-Identifier: Apache-2.0
-->

# ML-DSA (post-quantum) image signatures

MCUboot can verify image signatures made with ML-DSA (FIPS 204,
"Module-Lattice-Based Digital Signature Standard"), either alone or in
combination with one of the existing classical algorithms (RSA, ECDSA, Ed25519).
The combined mode is called *hybrid*: an image carries two signatures over the
same digest, and the bootloader checks both.

Support lives entirely in `bootutil`, `imgtool` and the simulator. Nothing is
board- or OS-specific: a port enables it with the configuration macros below and
provides the trusted public keys.

## Contents

- [Overview](#overview)
- [Image format](#image-format)
- [Configuration](#configuration)
- [Acceptance rules](#acceptance-rules)
- [Transition mode](#transition-mode)
- [Choosing the hash](#choosing-the-hash)
- [Context string](#context-string)
- [Double verification](#double-verification)
- [Sizes, RAM and code](#sizes-ram-and-code)
- [Providing the public keys](#providing-the-public-keys)
- [Crypto backend](#crypto-backend)
- [Signing with imgtool](#signing-with-imgtool)
- [Testing](#testing)
- [Limitations](#limitations)

## Overview

| Mode | Build | Image | Bootloader accepts when |
|---|---|---|---|
| ML-DSA only | `MCUBOOT_SIGN_MLDSA` | ML-DSA signature | the ML-DSA signature from a trusted key verifies |
| Hybrid (default) | `MCUBOOT_SIGN_MLDSA` + one classical `MCUBOOT_SIGN_*` | classical + ML-DSA signature | **both** signatures verify |
| Hybrid, transition | the above + `MCUBOOT_SIGN_HYBRID_ALLOW_SINGLE` | either or both | at least one verifies (with a warning if only one) |

All three ML-DSA parameter sets are supported; a build verifies exactly one of
them.

| Parameter set | NIST category | Public key | Signature |
|---|---|---|---|
| ML-DSA-44 | 2 | 1312 bytes | 2420 bytes |
| ML-DSA-65 | 3 | 1952 bytes | 3309 bytes |
| ML-DSA-87 | 5 | 2592 bytes | 4627 bytes |

## Image format

ML-DSA uses the same model as Ed25519 in MCUboot. The image digest (the
`IMAGE_TLV_SHA256`/`SHA384`/`SHA512` value) is signed with pure ML-DSA
(FIPS 204 ML-DSA.Sign and ML-DSA.Verify, Algorithms 2 and 3), with the context
string `MCUBOOT_MLDSA_CONTEXT`, **empty by default** (see
[Context string](#context-string)).

| Item | Value |
|---|---|
| Signature TLVs (unprotected area) | `IMAGE_TLV_MLDSA44` `0x26`, `IMAGE_TLV_MLDSA65` `0x27`, `IMAGE_TLV_MLDSA87` `0x28` |
| Signature TLV payload | the raw FIPS 204 signature, of exactly the length above |
| Key identifier | `IMAGE_TLV_KEYHASH` right before the signature: the image hash algorithm applied to the embedded public key |
| Embedded public key | SubjectPublicKeyInfo DER (RFC 9881, OIDs 2.16.840.1.101.3.4.3.17/.18/.19) |
| Private key file | PKCS#8, seed-only form (RFC 9881) |

A hybrid image carries both signatures, classical first:

```
SHA-x | KEYHASH (classical) | classical signature | KEYHASH (ML-DSA) | ML-DSA signature
```

Both signatures sign the same digest. The ML-DSA TLVs are in the unprotected
area, so adding or removing a signature does not change the digest. That is why
the acceptance rule below has to require both.

## Configuration

| Macro | Meaning |
|---|---|
| `MCUBOOT_SIGN_MLDSA` | Verify ML-DSA signatures. |
| `MCUBOOT_SIGN_MLDSA_LEVEL` | `44`, `65` or `87`: the parameter set (required). |
| `MCUBOOT_SIGN_HYBRID_ALLOW_SINGLE` | Transition mode, see below. Only valid in a hybrid build. |
| `MCUBOOT_MLDSA_CONTEXT` | The ML-DSA context string, a string literal of at most 255 bytes (default `""`). See [Context string](#context-string). |
| `MCUBOOT_MLDSA_DOUBLE_VERIFY` | Verify each ML-DSA signature twice, against fault injection. See [Double verification](#double-verification). |
| `MCUBOOT_MLDSA_REDUCE_RAM` | `1` (default) or `0`: mldsa-native's reduced-RAM verification. Leave it on. |
| `MCUBOOT_MLDSA_FIPS202_CUSTOM_HEADER`, `MCUBOOT_MLDSA_FIPS202X4_CUSTOM_HEADER` | Optional: pass a hardware SHA-3/SHAKE implementation through to mldsa-native. |
| `MCUBOOT_SHA512` | Recommended with ML-DSA-65/87, see [Choosing the hash](#choosing-the-hash). |

A build becomes hybrid when `MCUBOOT_SIGN_MLDSA` is combined with one of
`MCUBOOT_SIGN_RSA`, `MCUBOOT_SIGN_EC256`, `MCUBOOT_SIGN_EC384` or
`MCUBOOT_SIGN_ED25519`. Only one classical type is still allowed.

These combinations are rejected at compile time:

- `MCUBOOT_SIGN_PURE` with ML-DSA: ML-DSA signs the digest.
- `MCUBOOT_HW_KEY` or `MCUBOOT_BUILTIN_KEY` with ML-DSA: ML-DSA keys come from
  `bootutil_mldsa_keys[]`.
- `MCUBOOT_DECOMPRESS_IMAGES` with ML-DSA: the decompressed-image signature is
  classical only.
- `MCUBOOT_SIGN_HYBRID_ALLOW_SINGLE` without a hybrid build.

`bootutil_get_caps()` reports `BOOTUTIL_CAP_MLDSA44`, `BOOTUTIL_CAP_MLDSA65`,
`BOOTUTIL_CAP_MLDSA87` and `BOOTUTIL_CAP_HYBRID_ALLOW_SINGLE`. With
`MCUBOOT_DATA_SHARING_BOOTINFO`, the shared boot information carries the
signature type `MCUBOOT_SIGNATURE_TYPE_MLDSA44`, `_MLDSA65`, `_MLDSA87`,
`_HYBRID`, or `_HYBRID_ALLOW_SINGLE` (transition mode). It describes the
bootloader's acceptance rule, not which signatures a given image carried.

## Acceptance rules

ML-DSA-only and hybrid builds read every TLV and apply these rules.
Classical-only builds behave exactly as before.

1. An `IMAGE_TLV_KEYHASH` selects the key for the next signature of its type.
   The key is trusted when the hash matches an entry of `bootutil_keys[]` or
   `bootutil_mldsa_keys[]`. An ML-DSA key hash must be the full hash: a
   shorter one matches no key.
2. A signature whose key is not trusted is skipped.
3. A signature whose key is trusted must verify. If one fails, the image is
   rejected, even when another signature is valid. An ML-DSA signature TLV of
   the wrong length rejects the image whatever its key.
4. After all TLVs have been read:
   - ML-DSA only: the image needs a verified ML-DSA signature.
   - Hybrid: the image needs a verified classical signature **and** a verified
     ML-DSA signature.
   - Hybrid with transition mode: the image needs at least one verified
     signature.

Rule 4 is what protects the device. Rule 3 keeps the result predictable, but
it is not a defence: whoever writes the image also writes the key hashes, and
can make a bad signature look like one from an unknown key.

In a hybrid build `bootutil_hybrid_sig_policy()` (in `image_mldsa.c`) combines
the two fault-injection-hardened (FIH) results. Its result is the ML-DSA value
itself, and the classical value is checked twice, so skipping one branch does
not accept an image.

An image signed with only one algorithm is therefore refused by a hybrid build.
To get an image accepted, an attacker has to forge both signatures, or find a
collision in the image hash (see [Choosing the hash](#choosing-the-hash)).

## Transition mode

`MCUBOOT_SIGN_HYBRID_ALLOW_SINGLE` makes a hybrid bootloader also accept images
that carry only a classical signature, or only an ML-DSA signature.

**Why it exists.** A fleet is moved to hybrid signing in steps: bootloaders
that can verify ML-DSA go out first, while the signing infrastructure and the
images already in the field still carry classical signatures only. A strict
hybrid bootloader would refuse those images. Transition mode lets the new
bootloader boot them until hybrid-signed images are everywhere.

**What it costs.** While it is on, **there is no quantum resistance**. An
attacker who can forge the classical signature (for instance, with a quantum
computer) can boot a classical-only image. The ML-DSA signature only adds
protection once transition mode is switched off.

So that it is not left on by accident:

- the build emits a compile-time `#warning`;
- every boot that accepts a single-algorithm image logs `BOOT_LOG_WRN`
  ("Hybrid transition mode: image accepted with a classical signature only
  ...");
- `BOOTUTIL_CAP_HYBRID_ALLOW_SINGLE` is reported in the capabilities.

Even in transition mode, a signature from a trusted key that fails verification
still rejects the image.

**Switching it off.** Transition mode is a build option: nothing at run time
turns it off, so it ends only when the bootloader is replaced. A device whose
bootloader cannot be updated (in ROM, or locked) accepts classical-only images
for its whole life. Do not build an immutable bootloader with transition mode.
Hardware rollback protection (`MCUBOOT_HW_ROLLBACK_PROT`) keeps old genuine
images from being reinstalled, but it does not stop a newly forged
classical-only image.

## Choosing the hash

ML-DSA signs the image digest, so the security of the chain is limited by the
hash's collision resistance as well as by ML-DSA:

| Hash | Collision resistance | Fits |
|---|---|---|
| SHA-256 | about NIST category 2 | ML-DSA-44 |
| SHA-384 | about category 4 | ML-DSA-65; used automatically with `MCUBOOT_SIGN_EC384` hybrids |
| SHA-512 | about category 5 | ML-DSA-65 and ML-DSA-87 |

SHA-256 works with every level and is the default (`imgtool --sha auto`), so it
matches bootloaders built without `MCUBOOT_SHA512`. For ML-DSA-65 and ML-DSA-87,
build the bootloader with `MCUBOOT_SHA512` and sign with `imgtool --sha 512`.
Otherwise the hash, not ML-DSA, sets the security level.

In a hybrid build the hash must also suit the classical algorithm:

| Hybrid | Hash |
|---|---|
| Ed25519 + ML-DSA | SHA-256 or SHA-512 |
| ECDSA P-256 + ML-DSA, RSA + ML-DSA | SHA-256 only |
| ECDSA P-384 + ML-DSA | SHA-384 only |

So only Ed25519 hybrids reach category 5 through the hash. The others are
bounded by SHA-256 or SHA-384, whatever the ML-DSA level.

## Context string

FIPS 204 signs `0x00 || len(ctx) || ctx || M`, where `ctx` is a context string
of up to 255 bytes. It is a public label, not a secret: it keeps signatures
made for one purpose apart from signatures the same key makes for another.
MCUboot's context is empty by default. To use one, set it in the bootloader
and pass the same value to imgtool:

```c
/* mcuboot_config.h */
#define MCUBOOT_MLDSA_CONTEXT "acme-gateway-fw"
```

    imgtool sign ... --mldsa-context acme-gateway-fw ...
    imgtool verify ... --mldsa-context acme-gateway-fw ...

- The bootloader compiles the context in and never reads it from the image.
  A context taken from the image would let an attacker choose one that matches
  a signature made elsewhere.
- It must be a string literal of at most 255 bytes; anything else fails to
  compile.
- If imgtool and the bootloader use different contexts, no ML-DSA signature
  verifies and the image does not boot.
- Choose it before devices ship. Changing it later invalidates every image
  signed with the old value.

A non-empty context means an ML-DSA signature the same key made for anything
else cannot pass as an image signature. With one context per product, an image
for one product does not boot on another product that trusts the same key.
Transition mode loses this: removing the ML-DSA signature leaves a
classical-only image, which transition mode accepts.

Check that your HSM or signing service can sign with a context string before
choosing one. imgtool (pyca `cryptography`), the simulator's signer (RustCrypto
`ml-dsa`) and mldsa-native can. When the signature is made outside imgtool
(`--vector-to-sign digest`, then `--fix-sig`), the external signer must use the
bootloader's context.

## Double verification

By default each ML-DSA signature is verified once.
`bootutil_verify_sig_mldsa()` calls mldsa-native as a plain C function that
returns 0 for a valid signature. MCUboot's fault-injection hardening (FIH)
checks that `bootutil_verify_sig_mldsa()` itself was called and returned, but
not this inner call; the classical verifiers are built the same way. A fault
that skips the inner call while the result register already holds 0 accepts
the image. In the fault-injection test build (AN521, `MEDIUM`) no skip of 2 to
6 bytes does this, but skipping the three instructions around the call
(8 bytes) at once does.

`MCUBOOT_MLDSA_DOUBLE_VERIFY` verifies the signature a second time, and the
signature is valid only if both verifications succeed:

```c
/* mcuboot_config.h */
#define MCUBOOT_MLDSA_DOUBLE_VERIFY
```

- A fault now has to defeat both verifications. In the same test build, no
  skip of 2 to 8 bytes in `bootutil_verify_sig_mldsa()` accepts an image (FI
  row `hybrid-pq-double`).
- Every boot that checks an ML-DSA signature takes twice as long for that
  check. The code grows by a few dozen bytes; stack use stays the same.
- Images and imgtool do not change.
- It is meant for builds with `MCUBOOT_FIH_PROFILE_MEDIUM` or `HIGH`. Without
  them, a single fault elsewhere in the bootloader is an easier way in.

## Sizes, RAM and code

**Image.** The unprotected TLV area grows by `4 + hash size` (key hash) plus
`4 + signature length`: about 2.5 KB, 3.4 KB and 4.7 KB for ML-DSA-44, -65 and
-87 with SHA-256. Leave room for it when sizing images and slots.

**Bootloader.** Measured with `ci/pqc_docker/run.sh footprint`: an
arm-none-eabi-gcc 14.2 build with `-mcpu=cortex-m4 -mthumb -Os`, verify-only,
using mldsa-native at `dc29c507`. That commit is 15 commits after v2.1.0, the
pinned release, and differs from it only in AArch64 and Apple assembly
macros, which this C-only build does not use.

| | ML-DSA-44 | ML-DSA-65 | ML-DSA-87 |
|---|---|---|---|
| `.text` | 6.9 KB | 6.7 KB | 6.7 KB |
| `.rodata` | 1.4 KB | 1.4 KB | 1.4 KB |
| Stack, worst case (`REDUCE_RAM`, default) | 11.4 KB | 12.4 KB | 14.7 KB |
| Stack, worst case (`MCUBOOT_MLDSA_REDUCE_RAM=0`) | 28.8 KB | 44.2 KB | 73.2 KB |
| Signature buffer (static, `.bss`) | 2.4 KB | 3.3 KB | 4.6 KB |

The stack figure is the deepest static call chain from the verify entry point.
Add the bootloader's own usage on top of it, and **size the bootloader stack
for it**: this is the main cost of enabling ML-DSA on small parts. The signature
is read from flash into a static buffer in `image_mldsa.c`, so it does not add
to the stack.

Verification time depends on the core and on whether SHA-3 is accelerated.
mldsa-native spends most of its time in Keccak, so a hardware SHAKE
implementation passed in through `MCUBOOT_MLDSA_FIPS202_CUSTOM_HEADER` helps
most. `MCUBOOT_MLDSA_DOUBLE_VERIFY` doubles it.

## Providing the public keys

ML-DSA keys live in their own table, next to the classical one:

```c
#include "bootutil/sign_key.h"

/* SubjectPublicKeyInfo DER, e.g. from `imgtool getpub -k root-mldsa-65.pem` */
static const unsigned char mldsa65_pub_key[] = { 0x30, 0x82, 0x07, 0xb2, /* ... */ };
static const unsigned int mldsa65_pub_key_len = sizeof(mldsa65_pub_key);

const struct bootutil_key bootutil_mldsa_keys[] = {
    { .key = mldsa65_pub_key, .len = &mldsa65_pub_key_len },
};
const int bootutil_mldsa_key_cnt = 1;
```

`imgtool getpub -k <key>` prints the array (named `mldsa65_pub_key`). Every key
must be an SPKI for the configured level. Before verifying, the bootloader
checks the 22-byte DER prefix (algorithm OID) and the exact length. A hybrid
build also needs the usual `bootutil_keys[]` for the classical algorithm.

## Crypto backend

Verification uses [mldsa-native](https://github.com/pq-code-package/mldsa-native)
(PQ Code Package, Apache-2.0 OR ISC OR MIT), a C90 implementation tested
against the ACVP and Wycheproof vectors. It is the `ext/mldsa-native` submodule.

- It is compiled through `boot/bootutil/src/bootutil_mldsa_native.c`, a single
  compilation unit. It is built verify-only (no key generation or signing
  code), for one parameter set, and with C code only (no native back ends).
- Its symbols carry the prefix `mcuboot_mldsa_`, so it can be linked next to
  another copy of mldsa-native, for example the one inside TF-PSA-Crypto.
- The configuration is in
  `boot/bootutil/include/bootutil/crypto/mldsa_config.h`. The only call
  is made from `boot/bootutil/include/bootutil/crypto/mldsa.h`.

The submodule is **pinned to the v2.1.0 release** (`c9999d77`). CI and the
Docker test harness build that commit, the one that ships. To move to a newer
release, check it out in `ext/mldsa-native`, run the tests (`MLDSA_REF=<tag>
ci/pqc_docker/run.sh all` does both) and commit the new submodule commit.

**Custom crypto.** With `MCUBOOT_USE_CUSTOM_CRYPTO`, mldsa-native is not
compiled. The port's custom crypto headers must then provide:

```c
/* Pure ML-DSA verify (FIPS 204 ML-DSA.Verify). Returns 0 if the signature is valid. */
int bootutil_mldsa_verify(const uint8_t *pk,   /* raw key, BOOTUTIL_MLDSA_PK_LEN bytes */
                          const uint8_t *msg, size_t mlen,
                          const uint8_t *ctx,  /* MCUBOOT_MLDSA_CONTEXT */
                          size_t ctxlen,       /* at most 255 */
                          const uint8_t *sig); /* BOOTUTIL_MLDSA_SIG_LEN bytes */
```

This is the hook for a hardware or secure-element implementation. See
[custom_crypto.md](custom_crypto.md).

**TF-PSA-Crypto / PSA.** TF-PSA-Crypto bundles mldsa-native as well, but it does
not yet expose ML-DSA through the PSA API. A PSA back end
(`psa_verify_message()` with ML-DSA) can be added behind the same
`bootutil_mldsa_verify()` hook once it does.

## Signing with imgtool

ML-DSA needs the `cryptography` package 48 or newer with OpenSSL 3.5 or newer.
The binary wheels bundle a suitable OpenSSL. With older versions, classical
signing works as before and the ML-DSA commands print an error.

Generate keys:

    imgtool keygen -k root-mldsa-65.pem -t ml-dsa-65      # also ml-dsa-44, ml-dsa-87
    imgtool getpub -k root-mldsa-65.pem                   # C array for bootutil_mldsa_keys[]

Sign an ML-DSA-only image by passing the ML-DSA key as `-k`:

    imgtool sign -k root-mldsa-65.pem --sha 512 \
        --header-size 0x200 --align 8 --version 1.2.3 --slot-size 0x60000 \
        app.bin app-signed.bin

Sign a hybrid image: the classical key goes in `-k` and the ML-DSA key in
`--pq-key`:

    imgtool sign -k root-ed25519.pem --pq-key root-mldsa-65.pem \
        --header-size 0x200 --align 8 --version 1.2.3 --slot-size 0x60000 \
        app.bin app-signed.bin

Verify. With `--pq-key`, both signatures must verify:

    imgtool verify -k root-ed25519.pem --pq-key root-mldsa-65.pem app-signed.bin

If the bootloader sets `MCUBOOT_MLDSA_CONTEXT`, add `--mldsa-context` with the
same text to `sign` and `verify` (see [Context string](#context-string)).

`imgtool dumpinfo` shows the ML-DSA TLVs as `MLDSA44`, `MLDSA65` or `MLDSA87`.

These options are not supported with ML-DSA yet and are rejected: `--pure`,
`--public-key-format full`, `--compression`, and, together with `--pq-key`,
`--fix-sig` and `--vector-to-sign`.

## Testing

The ML-DSA support is tested with MCUboot's own simulator and imgtool test
suites. A single configuration runs like any other simulator row:

    git submodule update --init ext/mldsa-native
    cd sim && cargo test --features "sig-ed25519 sig-mldsa65"

The simulator features are `sig-mldsa44`, `sig-mldsa65` and `sig-mldsa87`
(one at a time, alone for ML-DSA-only or with one classical `sig-*` feature
for hybrid), `sig-hybrid-allow-single`, `mldsa-context` (builds and signs with
the context `MCUboot-sim`), `mldsa-double-verify`, `mldsa-no-reduce-ram`
(`MCUBOOT_MLDSA_REDUCE_RAM=0`) and, for ML-DSA-only builds, `sha512`.

The whole set runs inside a pinned Docker image, so a run is reproducible:

    git submodule update --init --recursive
    ci/pqc_docker/run.sh all          # or: sim, regress, imgtool, interop, footprint

What is covered:

- **Simulator** (`sim-mldsa*` rows): every ML-DSA level, SHA-512, every
  upgrade mode, RAM load, direct XIP, multi-image, encryption, and hybrid with
  RSA, ECDSA P-256/P-384 and Ed25519.
  - The usual upgrade, revert and power-fail tests run with ML-DSA signatures.
  - `mldsa_policy` checks the acceptance rules. It damages or rearranges the
    signatures (corrupted, truncated, missing, unknown key, a second bad or
    unknown signature, an empty signature from an unknown key, a missing or
    short key hash, a run of key hashes, a trusted key hash followed by an
    unknown one, ML-DSA first, signed with another context) and expects the
    result the build's mode calls for. RAM load and direct XIP install
    nothing, so there it checks which slot boots (and, with RAM load, which
    image is in RAM).
  - The simulator signs with RustCrypto's `ml-dsa`, a different
    implementation from the verifier.
- **imgtool**: key handling, ML-DSA-only and hybrid signing and verifying, TLV
  layout, and rejected option combinations.
- **Interop**: images signed by imgtool (pyca/OpenSSL) are booted by simulator
  builds, both valid and tampered, in strict and transition modes
  (`ci/pqc_docker/interop.sh`, run by the Sim workflow's `imgtool-interop`
  job).
- **Regress**: the classical simulator rows keep passing unchanged.
- **Fault injection** (`ci/pqc_docker/fih.sh`): MCUboot's FIH kit runs on TF-M
  for the emulated AN521 board at `MCUBOOT_FIH_PROFILE=MEDIUM`. Each row
  damages an image: the classical signature, the ML-DSA signature or the
  ML-DSA key hash of a hybrid image, or both signatures in transition mode.
  It then skips 2, 4 or 6 bytes of instructions, one place at a time, and
  checks that the damaged image never boots. The places are every instruction
  around each `FIH_CALL`, and every instruction of `bootutil_verify_sig()`,
  `bootutil_verify_sig_mldsa()` and `bootutil_hybrid_sig_policy()`. Two
  classical-only rows, with built-in keys and with key hashes as in the
  ML-DSA rows, are the baseline: boots they have are in code this branch does
  not change. A row fails on any other boot; with mldsa-native `dc29c507`
  (the same C code as v2.1.0), no ML-DSA row has one. The harness also fixes the kit, which built every
  profile as `OFF` and could not see a boot; see `ci/pqc_docker/README.md`.

The harness tests the pinned mldsa-native commit by default. Its commit is
printed at the start of the run and stored in the log under
`ci/pqc_docker/out/`. `MLDSA_REF=<tag or commit>` or `MLDSA_REF=upstream`
(the tip of upstream `main`) tries another one before updating the pin;
`git submodule update ext/mldsa-native` goes back to the pinned commit.

## Limitations

These are possible follow-ups:

- No pure ML-DSA over the whole image (external-mu streaming).
- No `MCUBOOT_HW_KEY` / `MCUBOOT_BUILTIN_KEY` with ML-DSA.
- No PSA crypto back end.
- No hybrid signing through `--fix-sig` / `--vector-to-sign` (HSM flows that
  need two external signatures).
- No compressed images signed with ML-DSA.
- The default context string is empty. Whether MCUboot should define a fixed
  default (for example `"MCUboot"`) is an image-format decision for upstream,
  like the TLV numbers.
- No run-time way out of transition mode. How a device leaves it (a bit in
  eFuse or OTP, a security counter threshold, a flag in protected storage)
  depends on the platform and the fleet, so it is left to the integrator's own
  code; see [Transition mode](#transition-mode).
- The shared boot information is per build, not per image.
  `BLINFO_SIGNATURE_TYPE` reports the build's rule. A per-image entry would
  record which of the classical and ML-DSA signatures verified for each image,
  as `BLINFO_*_IMAGE_n` entries like `BLINFO_SECURITY_COUNTER_IMAGE_n`, so an
  application in transition mode could see that it runs a classical-only image.
  It is not implemented, for three reasons:
  - the entry numbers need to be reserved upstream, and each port has to
    expose them;
  - in swap and overwrite modes without `MCUBOOT_VALIDATE_PRIMARY_SLOT`, the
    running image is not verified on a normal boot, so there would be nothing
    to report;
  - in strict hybrid mode the build's rule already says that both signatures
    verified.
- The measured-boot signer ID of a hybrid image is the hash of the classical
  key only. imgtool writes it into the boot record when signing. Adding the
  ML-DSA key would change the PSA attestation claims.
- Key hashes are not cached. The ML-DSA key is looked up when an ML-DSA
  signature TLV is reached: every key in `bootutil_mldsa_keys[]` (1.3-2.6 KB
  each) is hashed and compared with the last `IMAGE_TLV_KEYHASH`. A normal
  image has one ML-DSA signature, so that is one lookup per image per boot.
  Because the lookup waits for a signature TLV of the right length (2.4 KB or
  more; any other length rejects the image first), an image filled with key
  hash TLVs cannot multiply it: the 64 KB TLV area holds at most 27 ML-DSA
  signature TLVs. Classical keys are still looked up at every
  `IMAGE_TLV_KEYHASH`, as in classical-only builds.
- No Zephyr, Mynewt, Espressif or other port configuration options: ports set
  the macros above directly.
- The TLV numbers `0x26`-`0x28` are proposed and must be confirmed upstream
  before images are shipped: renumbering them later would make existing images
  unbootable. They are defined in `boot/bootutil/include/bootutil/image.h`,
  `scripts/imgtool/image.py` and `sim/src/tlv.rs`.
