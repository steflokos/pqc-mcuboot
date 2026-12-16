- Added ML-DSA (FIPS 204) image signature verification, both alone and as a
  hybrid with RSA, ECDSA or Ed25519 (`MCUBOOT_SIGN_MLDSA`,
  `MCUBOOT_SIGN_MLDSA_LEVEL` = 44, 65 or 87). Hybrid builds require both
  signatures by default; `MCUBOOT_SIGN_HYBRID_ALLOW_SINGLE` is an opt-in,
  warned transition mode. Verification uses the mldsa-native library
  (new submodule `ext/mldsa-native`, pinned to v2.1.0). New TLVs `IMAGE_TLV_MLDSA44` (0x26),
  `IMAGE_TLV_MLDSA65` (0x27) and `IMAGE_TLV_MLDSA87` (0x28). The ML-DSA
  context string is empty unless `MCUBOOT_MLDSA_CONTEXT` sets one, and
  `MCUBOOT_MLDSA_DOUBLE_VERIFY` verifies each ML-DSA signature twice against
  fault injection. imgtool
  gains the `ml-dsa-44/65/87` key types, `sign/verify --pq-key` and
  `--mldsa-context`. See `docs/pqc.md`.
- Zephyr: ML-DSA is a separate option next to the classical signature type
  (`CONFIG_BOOT_SIGNATURE_MLDSA`, `CONFIG_BOOT_MLDSA_44/65/87`,
  `CONFIG_BOOT_MLDSA_KEY_FILE`, `CONFIG_BOOT_MLDSA_CONTEXT`,
  `CONFIG_BOOT_MLDSA_REDUCE_RAM`, `CONFIG_BOOT_MLDSA_DOUBLE_VERIFY`,
  `CONFIG_BOOT_SIGNATURE_HYBRID_ALLOW_SINGLE`); signature type NONE with
  ML-DSA is ML-DSA only, and may use SHA-512. `CONFIG_MAIN_STACK_SIZE` now
  defaults to 10240 in Kconfig instead of `prj.conf`, and to more with ML-DSA.
  The image trailer estimate includes the ML-DSA TLVs.
