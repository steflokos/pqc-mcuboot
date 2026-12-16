// SPDX-License-Identifier: Apache-2.0

//! Boot an image signed by imgtool.
//!
//! The simulator signs its own test images in Rust.  This test instead takes
//! an image made by `imgtool sign` and checks that the simulated bootloader
//! upgrades to it (or refuses it), so imgtool's ML-DSA/hybrid output and the
//! bootloader's verifier are checked against each other.
//!
//! Driven by environment variables (see ci/pqc_docker/interop.sh):
//!
//! - `MCUBOOT_SIM_EXTERNAL_IMAGE`: path to the signed image.  Without it the
//!   test does nothing.
//! - `MCUBOOT_SIM_EXTERNAL_EXPECT`: `accept` (default) or `reject`.
//!
//! The image must be signed with the simulator's test keys
//! (`root-*.pem` at the repository root) and a 32-byte header
//! (`--header-size 32 --pad-header`).

use bootsim::{testlog, ImagesBuilder};
use std::env;

#[test]
fn imgtool_signed_upgrade() {
    testlog::setup();

    let path = match env::var_os("MCUBOOT_SIM_EXTERNAL_IMAGE") {
        Some(p) => p,
        None => {
            log::warn!("MCUBOOT_SIM_EXTERNAL_IMAGE not set: imgtool interop test skipped");
            return;
        }
    };
    let expect_accept = match env::var("MCUBOOT_SIM_EXTERNAL_EXPECT").as_deref() {
        Err(_) | Ok("accept") => true,
        Ok("reject") => false,
        Ok(other) => panic!(
            "MCUBOOT_SIM_EXTERNAL_EXPECT must be accept or reject, not {:?}",
            other
        ),
    };
    let upgrade = std::fs::read(&path).unwrap_or_else(|e| panic!("reading {:?}: {}", path, e));

    log::info!(
        "Upgrading to {:?} ({} bytes), expecting it to be {}",
        path,
        upgrade.len(),
        if expect_accept {
            "accepted"
        } else {
            "rejected"
        }
    );

    ImagesBuilder::each_device(|r| {
        // One image, one upgrade: multi-image layouts need one file each.
        if r.num_images() != 1 {
            return;
        }
        let image = r.make_external_upgrade_image(&upgrade);
        assert!(!image.run_external_upgrade(expect_accept));
    });
}
