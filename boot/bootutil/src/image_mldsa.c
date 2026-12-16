/*
 * SPDX-License-Identifier: Apache-2.0
 *
 * ML-DSA (FIPS 204) image signature verification.
 *
 * The signature is a pure ML-DSA signature over the image hash, the same
 * message the classical algorithms sign, with the context string
 * MCUBOOT_MLDSA_CONTEXT (empty by default).  Keys come
 * from bootutil_mldsa_keys[], which holds SubjectPublicKeyInfo encodings
 * (RFC 9881); the verifier accepts only the encoding of the parameter set
 * this build was configured for.
 *
 * With MCUBOOT_MLDSA_DOUBLE_VERIFY the signature is verified twice, so a
 * fault has to defeat both verifications to accept an image.
 *
 * In a hybrid build (ML-DSA plus one classical type) this file also holds
 * the rule that combines both results; see docs/pqc.md.
 */

#include <string.h>

#include "mcuboot_config/mcuboot_config.h"

#if defined(MCUBOOT_SIGN_MLDSA)

#include "bootutil/bootutil_log.h"
#include "bootutil/crypto/mldsa.h"
#include "bootutil/crypto/sha.h"
#include "bootutil/fault_injection_hardening.h"
#include "bootutil/sign_key.h"
#include "bootutil_priv.h"

BOOT_LOG_MODULE_DECLARE(mcuboot);

#if defined(MCUBOOT_SIGN_HYBRID_ALLOW_SINGLE)
/* Transition mode boots images that carry only a classical signature, so
 * it gives no protection against a broken classical algorithm.  Use it only
 * while a fleet moves to hybrid-signed images (docs/pqc.md).
 */
#warning "MCUBOOT_SIGN_HYBRID_ALLOW_SINGLE disables quantum resistance"
#endif

static const uint8_t mldsa_spki_prefix[BOOTUTIL_MLDSA_SPKI_PREFIX_LEN] =
    BOOTUTIL_MLDSA_SPKI_PREFIX;

/* The context is fixed at build time and never taken from the image.  The
 * empty literals around it make anything but a string literal fail to
 * compile, and the typedef rejects one longer than FIPS 204 allows.
 */
static const char mldsa_ctx[] = "" MCUBOOT_MLDSA_CONTEXT "";
typedef char mldsa_ctx_len_check[(sizeof(mldsa_ctx) - 1 <= 255) ? 1 : -1];

/* The signature (up to 4627 bytes) is kept off the bootloader stack.  The
 * simulator runs bootloaders on parallel threads, so there it is a local.
 */
#if !defined(__BOOTSIM__)
static uint8_t mldsa_sig_buf[BOOTUTIL_MLDSA_SIG_LEN];
#endif

fih_ret
bootutil_verify_sig_mldsa(const uint8_t *hash, uint32_t hlen,
                          const uint8_t *sig, size_t slen, uint8_t key_id)
{
    FIH_DECLARE(fih_rc, FIH_FAILURE);
    const uint8_t *key;
    unsigned int key_len;
    volatile int rc;
#if defined(MCUBOOT_MLDSA_DOUBLE_VERIFY)
    /* Read through a volatile pointer, so the compiler cannot tell that the
     * second call has the same arguments and merge it with the first.
     */
    const uint8_t *volatile key_again;
    volatile int rc_again;
#endif

    BOOT_LOG_DBG("bootutil_verify_sig_mldsa: ML-DSA-%d key_id %d",
                 MCUBOOT_SIGN_MLDSA_LEVEL, (int)key_id);

    if (hlen != IMAGE_HASH_SIZE) {
        BOOT_LOG_DBG("bootutil_verify_sig_mldsa: expected hash len %d, got %u",
                     IMAGE_HASH_SIZE, (unsigned int)hlen);
        goto out;
    }

    if (slen != BOOTUTIL_MLDSA_SIG_LEN) {
        BOOT_LOG_DBG("bootutil_verify_sig_mldsa: expected slen %d, got %u",
                     BOOTUTIL_MLDSA_SIG_LEN, (unsigned int)slen);
        goto out;
    }

    if ((int)key_id >= bootutil_mldsa_key_cnt) {
        goto out;
    }

    key = bootutil_mldsa_keys[key_id].key;
    key_len = *bootutil_mldsa_keys[key_id].len;

    /* Accept only a SubjectPublicKeyInfo for the configured parameter set. */
    if (key_len != BOOTUTIL_MLDSA_SPKI_LEN ||
        memcmp(key, mldsa_spki_prefix, sizeof(mldsa_spki_prefix)) != 0) {
        BOOT_LOG_ERR("ML-DSA key %d is not an ML-DSA-%d public key",
                     (int)key_id, MCUBOOT_SIGN_MLDSA_LEVEL);
        goto out;
    }

    rc = bootutil_mldsa_verify(key + BOOTUTIL_MLDSA_SPKI_PREFIX_LEN,
                               hash, hlen, (const uint8_t *)mldsa_ctx,
                               sizeof(mldsa_ctx) - 1, sig);
#if defined(MCUBOOT_MLDSA_DOUBLE_VERIFY)
    /* A fault that skips one call can leave 0, "valid", in the result
     * register.  The second, independent verification must agree.
     */
    key_again = key;
    rc_again = bootutil_mldsa_verify(key_again + BOOTUTIL_MLDSA_SPKI_PREFIX_LEN,
                                     hash, hlen, (const uint8_t *)mldsa_ctx,
                                     sizeof(mldsa_ctx) - 1, sig);
    if (rc == 0 && rc_again == 0) {
        FIH_SET(fih_rc, FIH_SUCCESS);
    }
    if (rc != 0 || rc_again != 0) {
        FIH_SET(fih_rc, FIH_FAILURE);
    }
#else
    /* rc is volatile and tested twice, so skipping one branch cannot turn a
     * failed verification into a success.
     */
    if (rc == 0) {
        FIH_SET(fih_rc, FIH_SUCCESS);
    }
    if (rc != 0) {
        FIH_SET(fih_rc, FIH_FAILURE);
    }
#endif

out:
    FIH_RET(fih_rc);
}

fih_ret
bootutil_img_verify_mldsa(struct image_header *hdr,
                          const struct flash_area *fap,
                          uint32_t off, uint16_t len,
                          const uint8_t *hash, uint32_t hlen, uint8_t key_id)
{
    FIH_DECLARE(fih_rc, FIH_FAILURE);
#if defined(__BOOTSIM__)
    uint8_t mldsa_sig_buf[BOOTUTIL_MLDSA_SIG_LEN];
#endif
    int rc;

    /* LOAD_IMAGE_DATA reads from flash (fap) or from RAM (hdr). */
    (void)hdr;
    (void)fap;

    if (len != BOOTUTIL_MLDSA_SIG_LEN) {
        BOOT_LOG_DBG("bootutil_img_verify_mldsa: bad signature length %u",
                     (unsigned int)len);
        goto out;
    }

    /* Read the fixed length, not len, so the buffer cannot overflow. */
    rc = LOAD_IMAGE_DATA(hdr, fap, off, mldsa_sig_buf, sizeof(mldsa_sig_buf));
    if (rc != 0) {
        goto out;
    }

    FIH_CALL(bootutil_verify_sig_mldsa, fih_rc, hash, hlen,
             mldsa_sig_buf, sizeof(mldsa_sig_buf), key_id);

out:
    FIH_RET(fih_rc);
}

#if defined(BOOTUTIL_SIGN_HYBRID)
fih_ret
bootutil_hybrid_sig_policy(const fih_ret *classical, const fih_ret *mldsa)
{
    FIH_DECLARE(fih_rc, FIH_FAILURE);

#if !defined(MCUBOOT_SIGN_HYBRID_ALLOW_SINGLE)
    /* The result is the ML-DSA value itself and the classical one is
     * checked twice, so skipping one branch is not enough to accept.
     */
    if (FIH_NOT_EQ(*classical, FIH_SUCCESS)) {
        BOOT_LOG_ERR("Image has no valid classical signature "
                     "(hybrid mode needs both)");
    } else if (FIH_NOT_EQ(*mldsa, FIH_SUCCESS)) {
        BOOT_LOG_ERR("Image has no valid ML-DSA signature "
                     "(hybrid mode needs both)");
    } else if (FIH_EQ(*classical, FIH_SUCCESS)) {
        FIH_SET(fih_rc, *mldsa);
    }
#else
    if (FIH_EQ(*classical, FIH_SUCCESS) && FIH_EQ(*mldsa, FIH_SUCCESS)) {
        FIH_SET(fih_rc, *mldsa);
    } else if (FIH_EQ(*mldsa, FIH_SUCCESS)) {
        BOOT_LOG_WRN("Hybrid transition mode: image accepted with an ML-DSA "
                     "signature only (no classical signature)");
        FIH_SET(fih_rc, *mldsa);
    } else if (FIH_EQ(*classical, FIH_SUCCESS)) {
        BOOT_LOG_WRN("Hybrid transition mode: image accepted with a "
                     "classical signature only (no ML-DSA signature, not "
                     "quantum-resistant)");
        FIH_SET(fih_rc, *classical);
    } else {
        BOOT_LOG_ERR("Image has no valid signature");
    }
#endif

    FIH_RET(fih_rc);
}
#endif /* BOOTUTIL_SIGN_HYBRID */

#endif /* MCUBOOT_SIGN_MLDSA */
