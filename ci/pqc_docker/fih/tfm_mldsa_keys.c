/*
 * SPDX-License-Identifier: Apache-2.0
 *
 * bootutil_mldsa_keys[] for the fault-injection test build of TF-M's BL2
 * (see tfm-mldsa.patch).  One ML-DSA TEST key, root-mldsa-<level>.pem,
 * shared by the secure and non-secure images.  Never use it in products.
 */

#include "bootutil/sign_key.h"

/*
 * Defines mldsa_root_pub_der[] for MCUBOOT_SIGN_MLDSA_LEVEL.  Included by
 * path: that directory also holds the simulator's mcuboot_config.h, which
 * must not shadow TF-M's on BL2's include path.
 */
#include "../../../sim/mcuboot-sys/csupport/mldsa_keys.h"

const struct bootutil_key bootutil_mldsa_keys[] = {
    {
        .key = mldsa_root_pub_der,
        .len = &mldsa_root_pub_der_len,
    },
};
const int bootutil_mldsa_key_cnt =
    sizeof(bootutil_mldsa_keys) / sizeof(bootutil_mldsa_keys[0]);
