/*
 * SPDX-License-Identifier: Apache-2.0
 *
 * ML-DSA (FIPS 204) signature verification for MCUboot.
 *
 * MCUBOOT_SIGN_MLDSA enables ML-DSA image signatures and
 * MCUBOOT_SIGN_MLDSA_LEVEL selects the parameter set (44, 65 or 87).  One
 * parameter set is supported per build.
 *
 * MCUBOOT_MLDSA_CONTEXT is the FIPS 204 context string, a string literal of
 * at most 255 bytes (default: empty).  imgtool must sign with the same
 * value (--mldsa-context), otherwise no image verifies.
 *
 * Backends:
 *  - default: mldsa-native (ext/mldsa-native), built verify-only through
 *    boot/bootutil/src/bootutil_mldsa_native.c with the configuration in
 *    bootutil/crypto/mldsa_config.h.  Add ext/mldsa-native/mldsa to
 *    the include path.
 *  - MCUBOOT_USE_CUSTOM_CRYPTO: the port's custom crypto header provides
 *    bootutil_mldsa_verify() with the contract below (for example to use a
 *    hardware accelerator or secure element).
 *
 * This is the only file that calls into the ML-DSA implementation.
 */

#ifndef __BOOTUTIL_CRYPTO_MLDSA_H_
#define __BOOTUTIL_CRYPTO_MLDSA_H_

#include <stddef.h>
#include <stdint.h>

#include "mcuboot_config/mcuboot_config.h"
#include "bootutil/image.h"

#if defined(MCUBOOT_SIGN_MLDSA)

#if !defined(MCUBOOT_SIGN_MLDSA_LEVEL)
#error "MCUBOOT_SIGN_MLDSA requires MCUBOOT_SIGN_MLDSA_LEVEL (44, 65 or 87)"
#endif

/*
 * Per-level sizes (FIPS 204 Table 2) and the SubjectPublicKeyInfo DER prefix
 * (RFC 9881) that precedes the raw public key in an embedded key.  The prefix
 * is fixed for each level because DER is canonical and the algorithm
 * identifier has no parameters:
 *   SEQUENCE { SEQUENCE { OID id-ml-dsa-NN }, BIT STRING { 0x00, pk } }
 */
#if MCUBOOT_SIGN_MLDSA_LEVEL == 44
#  define BOOTUTIL_MLDSA_SIG_TLV        IMAGE_TLV_MLDSA44
#  define BOOTUTIL_MLDSA_SIG_LEN        2420
#  define BOOTUTIL_MLDSA_PK_LEN         1312
#  define BOOTUTIL_MLDSA_SPKI_PREFIX \
    { 0x30, 0x82, 0x05, 0x32, 0x30, 0x0b, 0x06, 0x09, 0x60, 0x86, 0x48, \
      0x01, 0x65, 0x03, 0x04, 0x03, 0x11, 0x03, 0x82, 0x05, 0x21, 0x00 }
#elif MCUBOOT_SIGN_MLDSA_LEVEL == 65
#  define BOOTUTIL_MLDSA_SIG_TLV        IMAGE_TLV_MLDSA65
#  define BOOTUTIL_MLDSA_SIG_LEN        3309
#  define BOOTUTIL_MLDSA_PK_LEN         1952
#  define BOOTUTIL_MLDSA_SPKI_PREFIX \
    { 0x30, 0x82, 0x07, 0xb2, 0x30, 0x0b, 0x06, 0x09, 0x60, 0x86, 0x48, \
      0x01, 0x65, 0x03, 0x04, 0x03, 0x12, 0x03, 0x82, 0x07, 0xa1, 0x00 }
#elif MCUBOOT_SIGN_MLDSA_LEVEL == 87
#  define BOOTUTIL_MLDSA_SIG_TLV        IMAGE_TLV_MLDSA87
#  define BOOTUTIL_MLDSA_SIG_LEN        4627
#  define BOOTUTIL_MLDSA_PK_LEN         2592
#  define BOOTUTIL_MLDSA_SPKI_PREFIX \
    { 0x30, 0x82, 0x0a, 0x32, 0x30, 0x0b, 0x06, 0x09, 0x60, 0x86, 0x48, \
      0x01, 0x65, 0x03, 0x04, 0x03, 0x13, 0x03, 0x82, 0x0a, 0x21, 0x00 }
#else
#  error "MCUBOOT_SIGN_MLDSA_LEVEL must be 44, 65 or 87"
#endif

#define BOOTUTIL_MLDSA_SPKI_PREFIX_LEN  22
#define BOOTUTIL_MLDSA_SPKI_LEN \
    (BOOTUTIL_MLDSA_SPKI_PREFIX_LEN + BOOTUTIL_MLDSA_PK_LEN)

#if !defined(MCUBOOT_MLDSA_CONTEXT)
#define MCUBOOT_MLDSA_CONTEXT ""
#endif

#if !defined(MCUBOOT_USE_CUSTOM_CRYPTO)

#define MLD_CONFIG_FILE "bootutil/crypto/mldsa_config.h"
#include "mldsa_native.h"

#if MLDSA_BYTES(MLD_CONFIG_PARAMETER_SET) != BOOTUTIL_MLDSA_SIG_LEN || \
    MLDSA_PUBLICKEYBYTES(MLD_CONFIG_PARAMETER_SET) != BOOTUTIL_MLDSA_PK_LEN
#error "mldsa-native sizes do not match MCUboot's ML-DSA definitions"
#endif

/*
 * mldsa_native.h #undefs its own MLD_API_NAMESPACE_PREFIX at the end, so the
 * namespaced name is rebuilt here from the configured prefix.
 */
#define BOOTUTIL_MLDSA_CONCAT_(x, y) x##_##y
#define BOOTUTIL_MLDSA_CONCAT(x, y)  BOOTUTIL_MLDSA_CONCAT_(x, y)
#define BOOTUTIL_MLDSA_NATIVE_VERIFY \
    BOOTUTIL_MLDSA_CONCAT(MLD_CONFIG_NAMESPACE_PREFIX, verify)

#ifdef __cplusplus
extern "C" {
#endif

/**
 * Verify a pure ML-DSA signature (FIPS 204 ML-DSA.Verify).
 *
 * @param pk      raw public key, BOOTUTIL_MLDSA_PK_LEN bytes
 * @param msg     message (MCUboot passes the image digest)
 * @param mlen    message length
 * @param ctx     context string (MCUBOOT_MLDSA_CONTEXT)
 * @param ctxlen  context string length, at most 255
 * @param sig     signature, BOOTUTIL_MLDSA_SIG_LEN bytes
 *
 * @return 0 if the signature is valid, non-zero otherwise.
 */
static inline int
bootutil_mldsa_verify(const uint8_t *pk, const uint8_t *msg, size_t mlen,
                      const uint8_t *ctx, size_t ctxlen, const uint8_t *sig)
{
    return BOOTUTIL_MLDSA_NATIVE_VERIFY(sig, msg, mlen, ctx, ctxlen, pk);
}

#ifdef __cplusplus
}
#endif

#endif /* !MCUBOOT_USE_CUSTOM_CRYPTO */

#endif /* MCUBOOT_SIGN_MLDSA */

#endif /* __BOOTUTIL_CRYPTO_MLDSA_H_ */
