/*
 * SPDX-License-Identifier: Apache-2.0
 *
 * Builds mldsa-native (ext/mldsa-native) as part of bootutil, as a single
 * translation unit with MCUboot's verify-only configuration
 * (bootutil/crypto/mldsa_config.h).  Only the namespaced verify API
 * (mcuboot_mldsa_*) is exported.
 *
 * Compiles to nothing unless MCUBOOT_SIGN_MLDSA is set, and is skipped when
 * the port supplies ML-DSA through MCUBOOT_USE_CUSTOM_CRYPTO.  Requires
 * ext/mldsa-native/mldsa on the include path.
 */

#include "mcuboot_config/mcuboot_config.h"

#if defined(MCUBOOT_SIGN_MLDSA) && !defined(MCUBOOT_USE_CUSTOM_CRYPTO)

#define MLD_CONFIG_FILE "bootutil/crypto/mldsa_config.h"
#include "mldsa_native.c"

#else

/* ISO C forbids an empty translation unit. */
typedef int bootutil_mldsa_native_unused;

#endif
