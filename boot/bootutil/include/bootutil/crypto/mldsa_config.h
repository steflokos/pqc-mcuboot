/*
 * SPDX-License-Identifier: Apache-2.0
 *
 * mldsa-native configuration used by MCUboot (MLD_CONFIG_FILE).
 *
 * MCUboot only verifies signatures, so key generation and signing are
 * compiled out.  Options not set here keep the upstream defaults: this file
 * includes mldsa-native's own mldsa_native_config.h at the end, so new
 * upstream options get their default values without changes here.  (This
 * file must not be named mldsa_native_config.h: the quoted include below
 * would then find this file again instead of mldsa-native's.)
 *
 * Port-facing knobs (all optional, set in mcuboot_config.h):
 *   MCUBOOT_MLDSA_REDUCE_RAM            1 (default) trades speed for RAM;
 *                                       0 uses the faster, larger variant.
 *   MCUBOOT_MLDSA_FIPS202_CUSTOM_HEADER header with a SHAKE/Keccak
 *                                       implementation to use instead of
 *                                       mldsa-native's (e.g. hardware).
 *   MCUBOOT_MLDSA_FIPS202X4_CUSTOM_HEADER  4-way variant of the above.
 */

#ifndef __BOOTUTIL_CRYPTO_MLDSA_CONFIG_H_
#define __BOOTUTIL_CRYPTO_MLDSA_CONFIG_H_

#include "mcuboot_config/mcuboot_config.h"

#define MLD_CONFIG_PARAMETER_SET            MCUBOOT_SIGN_MLDSA_LEVEL
#define MLD_CONFIG_NAMESPACE_PREFIX         mcuboot_mldsa

/* Verify-only build. */
#define MLD_CONFIG_NO_KEYPAIR_API
#define MLD_CONFIG_NO_SIGN_API
#define MLD_CONFIG_NO_RANDOMIZED_API

/* The library is built as one translation unit; keep internals private. */
#define MLD_CONFIG_INTERNAL_API_QUALIFIER   static

#if !defined(MCUBOOT_MLDSA_REDUCE_RAM) || MCUBOOT_MLDSA_REDUCE_RAM
#define MLD_CONFIG_REDUCE_RAM
#endif

#if defined(MCUBOOT_MLDSA_FIPS202_CUSTOM_HEADER)
#define MLD_CONFIG_FIPS202_CUSTOM_HEADER    MCUBOOT_MLDSA_FIPS202_CUSTOM_HEADER
#endif
#if defined(MCUBOOT_MLDSA_FIPS202X4_CUSTOM_HEADER)
#define MLD_CONFIG_FIPS202X4_CUSTOM_HEADER \
    MCUBOOT_MLDSA_FIPS202X4_CUSTOM_HEADER
#endif

/* Upstream defaults for everything else (ext/mldsa-native/mldsa). */
#include "mldsa_native_config.h"

#endif /* __BOOTUTIL_CRYPTO_MLDSA_CONFIG_H_ */
