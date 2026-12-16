# CMakeLists.txt for building MCUboot as a Zephyr project
#
# Copyright (c) 2017 Open Source Foundries Limited
# Copyright (c) 2023-2026 Nordic Semiconductor ASA
#
# SPDX-License-Identifier: Apache-2.0

cmake_minimum_required(VERSION 3.13.1)

# This sample shows usage of an external module and we need to set the
# set the extra module path before calling find_package(Zephyr).
if(TEST_RUNTIME_SOURCE_HOOKS)
  set(EXTRA_ZEPHYR_MODULES "${CMAKE_SOURCE_DIR}/../../samples/runtime-source/zephyr/hooks")
endif()

# find_package(Zephyr) in order to load application boilerplate:
# http://docs.zephyrproject.org/application/application.html
find_package(Zephyr REQUIRED HINTS $ENV{ZEPHYR_BASE})
project(MCUboot)

# Path to "boot" subdirectory of repository root.
get_filename_component(BOOT_DIR ${APPLICATION_SOURCE_DIR} DIRECTORY)
# Path to top-level repository root directory.
get_filename_component(MCUBOOT_DIR ${BOOT_DIR} DIRECTORY)
# Path to tinycrypt library source subdirectory of MCUBOOT_DIR.
set(TINYCRYPT_DIR "${MCUBOOT_DIR}/ext/tinycrypt/lib")
assert_exists(TINYCRYPT_DIR)
set(TINYCRYPT_SHA512_DIR "${MCUBOOT_DIR}/ext/tinycrypt-sha512/lib")
assert_exists(TINYCRYPT_SHA512_DIR)
# Path to crypto-fiat
set(FIAT_DIR "${MCUBOOT_DIR}/ext/fiat")
assert_exists(FIAT_DIR)
# Path to mbed-tls' asn1 parser library.
if(NOT CONFIG_MBEDTLS_BUILTIN AND NOT CONFIG_BOOT_KEY_IMPORT_BYPASS_ASN)
  set(MBEDTLS_ASN1_DIR "${MCUBOOT_DIR}/ext/mbedtls-asn1")
  assert_exists(MBEDTLS_ASN1_DIR)
endif()
set(NRF_DIR "${MCUBOOT_DIR}/ext/nrf")

if(CONFIG_BOOT_USE_NRF_CC310_BL)
  if(NOT ZEPHYR_NRFXLIB_MODULE_DIR OR NOT EXISTS ${ZEPHYR_NRFXLIB_MODULE_DIR})
    message(FATAL_ERROR "
      ------------------------------------------------------------------------
      No such file or directory: ${ZEPHYR_NRFXLIB_MODULE_DIR}
      The current configuration enables nRF CC310 crypto accelerator hardware
      with the `CONFIG_BOOT_USE_NRF_CC310_BL` option. Please follow
      `ext/nrf/README.md` guide to fix your setup or use tinycrypt instead of
      the HW accelerator.
      To use the tinycrypt set `CONFIG_BOOT_ECDSA_TINYCRYPT` to y.
      ------------------------------------------------------------------------")
  endif()

  # Don't include this if we are using west
  add_subdirectory(${ZEPHYR_NRFXLIB_MODULE_DIR} ${PROJECT_BINARY_DIR}/nrfxlib)
endif()

zephyr_include_directories(include)

if(DEFINED CONFIG_MBEDTLS)
  zephyr_include_directories(
    ${ZEPHYR_MBEDTLS_MODULE_DIR}/include
    ${ZEPHYR_MBEDTLS_MODULE_DIR}/library
  )
endif()

# Zephyr port-specific sources.
target_sources(app PRIVATE
  main.c
  io.c
  flash_map_extended.c
  os.c
  keys.c
  watchdog.c
)

if(CONFIG_ARM)
  target_sources(app PRIVATE arch/arm.c)
elseif(CONFIG_SOC_FAMILY_ESPRESSIF_ESP32)
  target_sources(app PRIVATE arch/esp32.c)
elseif(CONFIG_RISCV)
  target_sources(app PRIVATE arch/riscv.c)
elseif(CONFIG_XTENSA)
  target_sources(app PRIVATE arch/xtensa.c)
elseif(CONFIG_ARC)
  target_sources(app PRIVATE arch/arc.c)
else()
  target_sources(app PRIVATE arch/default.c)
endif()

if(CONFIG_BOOT_SHARE_BACKEND_RETENTION)
  zephyr_sources(shared_data.c)
endif()

# Generic bootutil sources and includes.
zephyr_include_directories(${BOOT_DIR}/bootutil/include)
zephyr_sources(
  ${BOOT_DIR}/bootutil/src/image_validate.c
  ${BOOT_DIR}/bootutil/src/bootutil_find_key.c
  ${BOOT_DIR}/bootutil/src/bootutil_img_hash.c
  ${BOOT_DIR}/bootutil/src/bootutil_img_security_cnt.c
  ${BOOT_DIR}/bootutil/src/tlv.c
  ${BOOT_DIR}/bootutil/src/encrypted.c
  ${BOOT_DIR}/bootutil/src/image_rsa.c
  ${BOOT_DIR}/bootutil/src/image_ecdsa.c
  ${BOOT_DIR}/bootutil/src/image_ed25519.c
  ${BOOT_DIR}/bootutil/src/bootutil_misc.c
  ${BOOT_DIR}/bootutil/src/bootutil_area.c
  ${BOOT_DIR}/bootutil/src/bootutil_loader.c
  ${BOOT_DIR}/bootutil/src/fault_injection_hardening.c
)

if((CONFIG_BOOT_ENCRYPT_X25519 AND CONFIG_BOOT_ED25519_PSA)
  OR (CONFIG_BOOT_ENCRYPT_EC256 AND CONFIG_BOOT_ECDSA_PSA))
  zephyr_sources(${BOOT_DIR}/bootutil/src/encrypted_psa.c)
endif()

if(CONFIG_MEASURED_BOOT OR CONFIG_BOOT_SHARE_DATA)
  zephyr_sources(
    ${BOOT_DIR}/bootutil/src/boot_record.c
  )

  # Set a define for this file which will allow inclusion of the Zephyr version
  # include file
  set_source_files_properties(
    ${BOOT_DIR}/bootutil/src/boot_record.c
    TARGET_DIRECTORY zephyr
    PROPERTIES COMPILE_FLAGS -DZEPHYR_VER_INCLUDE=1
  )
endif()

# library which might be common source code for MCUBoot and an application
zephyr_link_libraries(MCUBOOT_BOOTUTIL)

if(CONFIG_BOOT_FIH_PROFILE_HIGH)
  if(CONFIG_BOOT_USE_PSA_CRYPTO)
    zephyr_sources(${BOOT_DIR}/bootutil/src/fault_injection_hardening_delay_rng_psa.c)
  else()
    zephyr_sources(${BOOT_DIR}/bootutil/src/fault_injection_hardening_delay_rng_mbedtls.c)
  endif()
endif()

if(CONFIG_SINGLE_APPLICATION_SLOT_RAM_LOAD)
  zephyr_sources(
    ${BOOT_DIR}/zephyr/single_loader.c
    ${BOOT_DIR}/bootutil/src/ram_load.c
  )
  zephyr_include_directories(${BOOT_DIR}/bootutil/src)
elseif(CONFIG_SINGLE_APPLICATION_SLOT)
  zephyr_sources(${BOOT_DIR}/zephyr/single_loader.c)
  zephyr_include_directories(${BOOT_DIR}/bootutil/src)
elseif(CONFIG_BOOT_FIRMWARE_LOADER)
  zephyr_sources(${BOOT_DIR}/zephyr/firmware_loader.c)
  zephyr_include_directories(${BOOT_DIR}/bootutil/src)
else()
  zephyr_sources(
    ${BOOT_DIR}/bootutil/src/loader.c
    ${BOOT_DIR}/bootutil/src/swap_misc.c
    ${BOOT_DIR}/bootutil/src/caps.c
  )

  if(CONFIG_BOOT_SWAP_USING_MOVE)
    zephyr_sources(
      ${BOOT_DIR}/bootutil/src/swap_move.c
    )
  elseif(CONFIG_BOOT_SWAP_USING_OFFSET)
    zephyr_sources(
      ${BOOT_DIR}/bootutil/src/swap_offset.c
    )
  else()
    zephyr_sources(
      ${BOOT_DIR}/bootutil/src/swap_scratch.c
    )

    if(CONFIG_BOOT_RAM_LOAD)
      zephyr_sources(
        ${BOOT_DIR}/bootutil/src/ram_load.c
      )
    endif()
  endif()
endif()

if(CONFIG_BOOT_SIGNATURE_TYPE_ECDSA_P256 OR CONFIG_BOOT_ENCRYPT_EC256)
  # When ECDSA PSA is used, do not pull in additional ASN.1 include
  # directories or sources, as it would cause incorrect header files
  # to be included.
  if(MBEDTLS_ASN1_DIR AND NOT CONFIG_BOOT_ECDSA_PSA)
    zephyr_include_directories(${MBEDTLS_ASN1_DIR}/include)
    zephyr_sources(
      # Additionally pull in just the ASN.1 parser from mbedTLS.
      ${MBEDTLS_ASN1_DIR}/src/asn1parse.c
      ${MBEDTLS_ASN1_DIR}/src/platform_util.c
    )
  endif()
  if(CONFIG_BOOT_USE_TINYCRYPT)
    # When using ECDSA signatures, pull in our copy of the tinycrypt library.
    zephyr_include_directories(
      ${BOOT_DIR}/zephyr/include
      ${TINYCRYPT_DIR}/include
    )
    zephyr_include_directories(${TINYCRYPT_DIR}/include)

    zephyr_sources(
      ${TINYCRYPT_DIR}/source/ecc.c
      ${TINYCRYPT_DIR}/source/ecc_dsa.c
      ${TINYCRYPT_DIR}/source/sha256.c
      ${TINYCRYPT_DIR}/source/utils.c
    )
  elseif(CONFIG_BOOT_USE_NRF_CC310_BL)
    zephyr_sources(${NRF_DIR}/cc310_glue.c)
    zephyr_include_directories(
      ${NRF_DIR}
      ${ZEPHYR_HAL_NORDIC_MODULE_DIR}/nrfx/bsp/stable/mdk
    )
    zephyr_link_libraries(nrfxlib_crypto)
  endif()

  if(CONFIG_MBEDTLS_CONFIG_FILE)
    # Since here we are not using Zephyr's mbedTLS but rather our own, we need
    # to set MBEDTLS_CONFIG_FILE ourselves. When using Zephyr's copy, this
    # variable is set by its Kconfig in the Zephyr codebase.
    zephyr_compile_definitions(MBEDTLS_CONFIG_FILE="${CONFIG_MBEDTLS_CONFIG_FILE}")
  endif()
elseif(CONFIG_BOOT_SIGNATURE_TYPE_NONE)
  zephyr_include_directories(
    ${BOOT_DIR}/zephyr/include
    ${TINYCRYPT_DIR}/include
  )

  zephyr_sources(
    ${TINYCRYPT_DIR}/source/sha256.c
    ${TINYCRYPT_DIR}/source/utils.c
  )

  if(CONFIG_BOOT_IMG_HASH_ALG_SHA512)
    # SHA-512 image hash, available with ML-DSA only.
    zephyr_include_directories(${TINYCRYPT_SHA512_DIR}/include)
    zephyr_sources(${TINYCRYPT_SHA512_DIR}/source/sha512.c)
  endif()
elseif(CONFIG_BOOT_SIGNATURE_TYPE_RSA)
  # Use mbedTLS provided by Zephyr for RSA signatures. (Its config file
  # is set using Kconfig.)
  if(CONFIG_BOOT_ENCRYPT_RSA)
    set_source_files_properties(${BOOT_DIR}/bootutil/src/encrypted.c
      PROPERTIES
        INCLUDE_DIRECTORIES ${ZEPHYR_MBEDTLS_MODULE_DIR}/library
    )
  endif()
elseif(CONFIG_BOOT_SIGNATURE_TYPE_ED25519 OR CONFIG_BOOT_ENCRYPT_X25519)
  if(CONFIG_BOOT_USE_TINYCRYPT)
    if(MBEDTLS_ASN1_DIR)
      zephyr_include_directories(
        ${MBEDTLS_ASN1_DIR}/include
      )
      zephyr_sources(
        # Additionally pull in just the ASN.1 parser from mbedTLS.
        ${MBEDTLS_ASN1_DIR}/src/asn1parse.c
        ${MBEDTLS_ASN1_DIR}/src/platform_util.c
      )
    endif()
    zephyr_include_directories(
      ${BOOT_DIR}/zephyr/include
      ${TINYCRYPT_DIR}/include
      ${TINYCRYPT_SHA512_DIR}/include
    )
    zephyr_sources(
      ${TINYCRYPT_DIR}/source/sha256.c
      ${TINYCRYPT_DIR}/source/utils.c
      ${TINYCRYPT_SHA512_DIR}/source/sha512.c
    )
    zephyr_compile_definitions(MBEDTLS_CONFIG_FILE="${CONFIG_MBEDTLS_CONFIG_FILE}")
  endif()

  zephyr_include_directories(
    ${BOOT_DIR}/zephyr/include
    ${FIAT_DIR}/include/
  )

  if(NOT CONFIG_BOOT_ED25519_PSA)
    zephyr_sources(${FIAT_DIR}/src/curve25519.c)
  else()
    if(MBEDTLS_ASN1_DIR)
      zephyr_sources(${MBEDTLS_ASN1_DIR}/src/asn1parse.c)
    endif()

    zephyr_sources(${BOOT_DIR}/bootutil/src/ed25519_psa.c)
  endif()
endif()

if(NOT CONFIG_BOOT_ED25519_PSA AND NOT CONFIG_BOOT_ECDSA_PSA)
  if(CONFIG_BOOT_USE_TINYCRYPT)
    if(CONFIG_BOOT_ENCRYPT_EC256 OR CONFIG_BOOT_ENCRYPT_X25519)
      zephyr_sources(
        ${TINYCRYPT_DIR}/source/aes_encrypt.c
        ${TINYCRYPT_DIR}/source/aes_decrypt.c
        ${TINYCRYPT_DIR}/source/ctr_mode.c
        ${TINYCRYPT_DIR}/source/hmac.c
        ${TINYCRYPT_DIR}/source/ecc_dh.c
      )
    endif()
  endif()
endif()

if(CONFIG_BOOT_USE_TINYCRYPT)
  if(CONFIG_BOOT_ENCRYPT_EC256 AND NOT CONFIG_BOOT_ECDSA_PSA)
    zephyr_sources(
      ${TINYCRYPT_DIR}/source/ecc_dh.c
      )
  endif()
endif()

if(CONFIG_BOOT_SIGNATURE_MLDSA)
  # ML-DSA (FIPS 204) signature verification with mldsa-native, alone or
  # hybrid with the classical signature type. See docs/pqc.md.

  # Options ML-DSA does not support. Kconfig lets them be set with ML-DSA on
  # purpose: a "depends on" would turn ML-DSA off with only a warning.
  foreach(option BOOT_SIGNATURE_TYPE_PURE BOOT_HW_KEY BOOT_BUILTIN_KEY
                 BOOT_DECOMPRESSION)
    if(CONFIG_${option})
      message(FATAL_ERROR "CONFIG_${option} is not supported with "
        "CONFIG_BOOT_SIGNATURE_MLDSA. See docs/pqc.md.")
    endif()
  endforeach()
  set(MCUBOOT_MLDSA_NATIVE_DIR "${MCUBOOT_DIR}/ext/mldsa-native" CACHE PATH
    "mldsa-native source tree used to verify ML-DSA signatures")
  if(NOT EXISTS "${MCUBOOT_MLDSA_NATIVE_DIR}/mldsa/mldsa_native.c")
    message(FATAL_ERROR "
      ------------------------------------------------------------------------
      No such file: ${MCUBOOT_MLDSA_NATIVE_DIR}/mldsa/mldsa_native.c
      CONFIG_BOOT_SIGNATURE_MLDSA needs the mldsa-native sources. Either run
        git submodule update --init ext/mldsa-native
      in the MCUboot repository, or, in a west workspace, list the submodule
      on the mcuboot project in west.yml:
        submodules:
          - path: ext/mldsa-native
      and run 'west update'. MCUBOOT_MLDSA_NATIVE_DIR selects another copy.
      ------------------------------------------------------------------------")
  endif()

  # mldsa/ holds only mldsa_native.{c,h}, mldsa_native_config.h and the
  # library's own src/ tree, so it is safe on the global include path.
  zephyr_include_directories(${MCUBOOT_MLDSA_NATIVE_DIR}/mldsa)
  zephyr_sources(
    ${BOOT_DIR}/bootutil/src/image_mldsa.c
    ${BOOT_DIR}/bootutil/src/bootutil_mldsa_native.c
  )

  if(CONFIG_BOOT_SIGNATURE_HYBRID_ALLOW_SINGLE)
    message(WARNING "CONFIG_BOOT_SIGNATURE_HYBRID_ALLOW_SINGLE is enabled: this "
      "bootloader also accepts images with only one valid signature and is NOT "
      "quantum-resistant. Never ship it in a bootloader that cannot be updated.")
    # image_mldsa.c repeats this with #warning; keep it a warning in builds
    # that treat warnings as errors.
    set_source_files_properties(${BOOT_DIR}/bootutil/src/image_mldsa.c
      TARGET_DIRECTORY zephyr
      PROPERTIES COMPILE_OPTIONS -Wno-error=cpp
    )
  endif()

  if(NOT CONFIG_BOOT_MLDSA_44 AND NOT CONFIG_BOOT_IMG_HASH_ALG_SHA512)
    if(CONFIG_BOOT_IMG_HASH_ALG_SHA512_ALLOW)
      message(NOTICE "ML-DSA-${CONFIG_BOOT_MLDSA_LEVEL} with a SHA-256 image hash: "
        "SHA-512 matches its security level better (CONFIG_BOOT_IMG_HASH_ALG_SHA512; "
        "the application must then be signed with imgtool --sha 512, e.g. with "
        "CONFIG_MCUBOOT_BOOTLOADER_USES_SHA512).")
    else()
      message(NOTICE "ML-DSA-${CONFIG_BOOT_MLDSA_LEVEL} with a SHA-256 image hash: "
        "this classical signature type and crypto backend allow no SHA-512 "
        "image hash, which would match ML-DSA-${CONFIG_BOOT_MLDSA_LEVEL} "
        "better (see CONFIG_BOOT_IMG_HASH_ALG_SHA512 in docs/pqc.md).")
    endif()
  endif()

  # The ML-DSA verification runs on the main stack. Worst-case stack of the
  # verification alone (docs/pqc.md) and the CONFIG_MAIN_STACK_SIZE default,
  # which adds MCUboot's own frames.
  if(CONFIG_BOOT_MLDSA_REDUCE_RAM)
    set(mldsa_stack_44 11674 16384)
    set(mldsa_stack_65 12698 18432)
    set(mldsa_stack_87 15053 20480)
  else()
    set(mldsa_stack_44 29491 36864)
    set(mldsa_stack_65 45261 51200)
    set(mldsa_stack_87 74957 81920)
  endif()
  list(GET mldsa_stack_${CONFIG_BOOT_MLDSA_LEVEL} 0 mldsa_verify_stack)
  list(GET mldsa_stack_${CONFIG_BOOT_MLDSA_LEVEL} 1 mldsa_default_stack)
  if(CONFIG_MAIN_STACK_SIZE LESS mldsa_verify_stack)
    message(FATAL_ERROR "CONFIG_MAIN_STACK_SIZE=${CONFIG_MAIN_STACK_SIZE} is smaller "
      "than the ML-DSA-${CONFIG_BOOT_MLDSA_LEVEL} verification alone needs "
      "(about ${mldsa_verify_stack} bytes); the bootloader would crash on the "
      "first signed image. Use at least ${mldsa_default_stack}.")
  elseif(CONFIG_MAIN_STACK_SIZE LESS mldsa_default_stack)
    message(WARNING "CONFIG_MAIN_STACK_SIZE=${CONFIG_MAIN_STACK_SIZE} is below "
      "the ML-DSA-${CONFIG_BOOT_MLDSA_LEVEL} default of ${mldsa_default_stack}. "
      "Measure the stack high-water mark before relying on it.")
  endif()
endif()

if(CONFIG_MCUBOOT_SERIAL)
  zephyr_sources(
    ${BOOT_DIR}/zephyr/serial_adapter.c
    ${BOOT_DIR}/boot_serial/src/boot_serial.c
    ${BOOT_DIR}/boot_serial/src/zcbor_bulk.c
  )

  zephyr_include_directories(
    ${BOOT_DIR}/bootutil/include
    ${BOOT_DIR}/boot_serial/include
  )

  zephyr_include_directories_ifdef(CONFIG_BOOT_ERASE_PROGRESSIVELY
    ${BOOT_DIR}/bootutil/src
  )

  if(CONFIG_BOOT_ENCRYPT_IMAGE)
    zephyr_sources(${BOOT_DIR}/boot_serial/src/boot_serial_encryption.c)
  endif()

  if(CONFIG_ENABLE_MGMT_PERUSER)
    zephyr_sources(boot_serial_extensions.c)
    zephyr_linker_sources(SECTIONS include/boot_serial/boot_serial.ld)

    if(CONFIG_BOOT_MGMT_CUSTOM_STORAGE_ERASE)
      zephyr_sources(boot_serial_extension_zephyr_basic.c)
    endif()
  endif()

  if(CONFIG_BOOT_SERIAL_CDC_ACM)
    zephyr_sources(usbd_cdc_serial.c)
  endif()
endif()

if(CONFIG_BOOT_USB_DFU)
  zephyr_sources(usbd_dfu.c)
endif()

# Generates C sources with the public keys of a comma-separated list of PEM
# files (imgtool getpub), adds them to the build and defines COUNT_DEFINE as
# the number of keys. The first key is written to OUTPUT_PREFIX.c; key N >= 1
# is written to OUTPUT_PREFIX-N.c with "_N" appended to its symbol names, and
# must be a public key. Relative paths are resolved against
# APPLICATION_CONFIG_DIR first, then against the MCUboot repository root.
#
#   mcuboot_generate_pubkeys(KEY_FILES <list> OUTPUT_PREFIX <name>
#                            COUNT_DEFINE <macro> [LABEL <text>]
#                            [DEFAULT_KEYS <path>...])
function(mcuboot_generate_pubkeys)
  cmake_parse_arguments(ARG "" "KEY_FILES;OUTPUT_PREFIX;COUNT_DEFINE;LABEL" "DEFAULT_KEYS" ${ARGN})

  # Keys are comma-separated (semicolons do not survive sysbuild); convert to
  # a CMake list (semicolon-separated) here.
  string(REPLACE "," ";" key_files "${ARG_KEY_FILES}")
  list(LENGTH key_files key_count)

  set(key_index 0)
  foreach(raw_key_path IN LISTS key_files)
    string(CONFIGURE "${raw_key_path}" key_path)

    if(IS_ABSOLUTE ${key_path})
      set(resolved_key_path ${key_path})
    elseif(EXISTS ${APPLICATION_CONFIG_DIR}/${key_path})
      set(resolved_key_path ${APPLICATION_CONFIG_DIR}/${key_path})
    else()
      set(resolved_key_path ${MCUBOOT_DIR}/${key_path})
    endif()

    if(key_index EQUAL 0)
      set(name_suffix_arg "")
      set(generated_pubkey ${ZEPHYR_BINARY_DIR}/${ARG_OUTPUT_PREFIX}.c)
      set(keyinfo_check_command "")
      message("MCUBoot bootloader${ARG_LABEL} key file: ${resolved_key_path}")
      if(${resolved_key_path} IN_LIST ARG_DEFAULT_KEYS)
        message(WARNING "WARNING: Using default MCUboot signing key file, this file is for debug use only and is not secure!")
      endif()
    else()
      set(name_suffix_arg "--name-suffix" "_${key_index}")
      set(generated_pubkey ${ZEPHYR_BINARY_DIR}/${ARG_OUTPUT_PREFIX}-${key_index}.c)
      set(keyinfo_check_command
        COMMAND ${PYTHON_EXECUTABLE} ${MCUBOOT_DIR}/scripts/imgtool.py
          keyinfo --key ${resolved_key_path} --require public
      )
      message("MCUBoot bootloader${ARG_LABEL} verification key file #${key_index}: ${resolved_key_path}")
      if(${resolved_key_path} IN_LIST ARG_DEFAULT_KEYS)
        message(WARNING "WARNING: Using default MCUboot signing key file for verification key #${key_index}, this file is for debug use only and is not secure!")
      endif()
    endif()

    add_custom_command(
      OUTPUT ${generated_pubkey}
      ${keyinfo_check_command}
      COMMAND
      ${PYTHON_EXECUTABLE}
      ${MCUBOOT_DIR}/scripts/imgtool.py
      getpub
      -k
      ${resolved_key_path}
      ${name_suffix_arg}
      > ${generated_pubkey}
      DEPENDS ${resolved_key_path}
    )
    target_sources(app PRIVATE ${generated_pubkey})
    math(EXPR key_index "${key_index} + 1")
  endforeach()
  target_compile_definitions(app PRIVATE ${ARG_COUNT_DEFINE}=${key_count})
endfunction()

if(NOT CONFIG_BOOT_SIGNATURE_TYPE_NONE AND NOT CONFIG_BOOT_BUILTIN_KEY AND NOT
  CONFIG_BOOT_SIGNATURE_KEY_FILE STREQUAL "")

  set(mcuboot_default_signature_files
    ${MCUBOOT_DIR}/root-ec-p256-pkcs8.pem
    ${MCUBOOT_DIR}/root-ec-p384.pem
    ${MCUBOOT_DIR}/root-ec-p384-pkcs8.pem
    ${MCUBOOT_DIR}/root-ed25519.pem
    ${MCUBOOT_DIR}/root-rsa-2048.pem
    ${MCUBOOT_DIR}/root-rsa-3072.pem
    ${MCUBOOT_DIR}/root-ec-p256.pem
  )

  mcuboot_generate_pubkeys(
    KEY_FILES "${CONFIG_BOOT_SIGNATURE_KEY_FILE}"
    OUTPUT_PREFIX autogen-pubkey
    COUNT_DEFINE MCUBOOT_SIGN_KEY_COUNT
    DEFAULT_KEYS ${mcuboot_default_signature_files}
  )
elseif(CONFIG_BOOT_BUILTIN_KEY)
  target_compile_definitions(app PRIVATE MCUBOOT_SIGN_KEY_COUNT=1)
endif()

if(CONFIG_BOOT_SIGNATURE_MLDSA AND NOT CONFIG_BOOT_MLDSA_KEY_FILE STREQUAL "")
  string(REPLACE "," ";" mcuboot_mldsa_key_files "${CONFIG_BOOT_MLDSA_KEY_FILE}")
  list(LENGTH mcuboot_mldsa_key_files mcuboot_mldsa_key_count)
  if(CONFIG_BOOT_BYPASS_KEY_MATCH AND mcuboot_mldsa_key_count GREATER 1)
    message(FATAL_ERROR "CONFIG_BOOT_BYPASS_KEY_MATCH uses only the first ML-DSA key, "
      "but CONFIG_BOOT_MLDSA_KEY_FILE lists ${mcuboot_mldsa_key_count} keys.")
  endif()

  # Every key must be of the configured parameter set: imgtool names a key
  # mldsa<level>_pub_key after its own level, so a key of another level fails
  # to link with "undefined reference to mldsa<level>_pub_key".
  mcuboot_generate_pubkeys(
    KEY_FILES "${CONFIG_BOOT_MLDSA_KEY_FILE}"
    OUTPUT_PREFIX autogen-mldsa-pubkey
    COUNT_DEFINE MCUBOOT_MLDSA_KEY_COUNT
    LABEL " ML-DSA"
    DEFAULT_KEYS
      ${MCUBOOT_DIR}/root-mldsa-44.pem
      ${MCUBOOT_DIR}/root-mldsa-44-2.pem
      ${MCUBOOT_DIR}/root-mldsa-44-2-pub.pem
      ${MCUBOOT_DIR}/root-mldsa-65.pem
      ${MCUBOOT_DIR}/root-mldsa-87.pem
  )
endif()

if(CONFIG_BOOT_ENCRYPTION_KEY_FILE AND NOT CONFIG_BOOT_ENCRYPTION_KEY_FILE STREQUAL "")
  set(key_file "${CONFIG_BOOT_ENCRYPTION_KEY_FILE}")
  string(CONFIGURE "${key_file}" key_file)

  if(IS_ABSOLUTE ${key_file})
    set(encryption_key_file ${key_file})
  elseif(EXISTS ${APPLICATION_CONFIG_DIR}/${key_file})
    set(encryption_key_file ${APPLICATION_CONFIG_DIR}/${key_file})
  else()
    set(encryption_key_file ${MCUBOOT_DIR}/${key_file})
  endif()
  message("MCUBoot bootloader encryption key file: ${encryption_key_file}")

  # Emit a warning if using one of the default MCUboot key files
  set(mcuboot_default_encryption_files
    ${MCUBOOT_DIR}/enc-ec256-priv.pem
    ${MCUBOOT_DIR}/enc-ec256-pub.pem
    ${MCUBOOT_DIR}/enc-rsa2048-priv.pem
    ${MCUBOOT_DIR}/enc-rsa2048-pub.pem
    ${MCUBOOT_DIR}/enc-x25519-priv.pem
    ${MCUBOOT_DIR}/enc-x25519-pub.pem
  )

  if(${encryption_key_file} IN_LIST mcuboot_default_encryption_files)
    message(WARNING "WARNING: Using default MCUboot encryption key file, this file is for debug use only and is not secure!")
  endif()

  set(generated_enckey ${ZEPHYR_BINARY_DIR}/autogen-enckey.c)
  add_custom_command(
    OUTPUT ${generated_enckey}
    COMMAND
    ${PYTHON_EXECUTABLE}
    ${MCUBOOT_DIR}/scripts/imgtool.py
    getpriv
    -k
    ${encryption_key_file}
    > ${generated_enckey}
    DEPENDS ${encryption_key_file}
  )
  target_sources(app PRIVATE
    ${generated_enckey}
  )
endif()

if(CONFIG_MCUBOOT_CLEANUP_ARM_CORE)
  # ARM Cortex-M
  zephyr_sources_ifdef(CONFIG_CPU_CORTEX_M
    ${BOOT_DIR}/zephyr/cleanup/arm_cortex_m.c
  )

  # ARM Cortex-R
  zephyr_sources_ifdef(CONFIG_ARMV7_R
    ${BOOT_DIR}/zephyr/cleanup/arm_cortex_r.c
  )
endif()

if(CONFIG_MCUBOOT_BOOT_BANNER)
  # Replace Zephyr's boot banner with the MCUboot one
  zephyr_sources(kernel/banner.c)
endif()

function(align_up num align result)
  math(EXPR out "(((${num}) + ((${align}) - 1)) & ~((${align}) - 1))")
  set(${result} "${out}" PARENT_SCOPE)
endfunction()

# Takes a node path to a partition and goes up until a parent with the soc-nv-flash compatible
# is found, then reads the erase and write block sizes from it
function(dt_get_erase_write_block_sizes node erase_block_size write_block_size)
  string(FIND "${node}" "/" node_first_slash)
  string(FIND "${node}" "/" node_final_slash REVERSE)
  string(SUBSTRING "${node}" 0 ${node_final_slash} current_path)

  while(${node_final_slash} GREATER ${node_first_slash})
    set(current_compatible)
    dt_prop(current_compatible PATH "${current_path}" PROPERTY "compatible")

    if("soc-nv-flash" IN_LIST current_compatible)
      dt_prop(write_size PATH "${current_path}" PROPERTY "write-block-size")
      set(${write_block_size} ${write_size} PARENT_SCOPE)

      if(CONFIG_MCUBOOT_LOGICAL_SECTOR_SIZE GREATER 0)
        set(${erase_block_size} ${CONFIG_MCUBOOT_LOGICAL_SECTOR_SIZE} PARENT_SCOPE)
      else()
        dt_prop(erase_size PATH "${current_path}" PROPERTY "erase-block-size")
        set(${erase_block_size} ${erase_size} PARENT_SCOPE)
      endif()

      break()
    endif()

    string(FIND "${current_path}" "/" node_final_slash REVERSE)
    string(SUBSTRING "${current_path}" 0 ${node_final_slash} current_path)
  endwhile()
endfunction()

# Takes a node path to a partition and goes up until a parent with the soc-nv-flash compatible
# is found, then returns the path for that device
function(dt_get_nvm_device node nvm_device)
  string(FIND "${node}" "/" node_first_slash)
  string(FIND "${node}" "/" node_final_slash REVERSE)
  string(SUBSTRING "${node}" 0 ${node_final_slash} current_path)

  while(${node_final_slash} GREATER ${node_first_slash})
    set(current_compatible)
    dt_prop(current_compatible PATH "${current_path}" PROPERTY "compatible")

    if("soc-nv-flash" IN_LIST current_compatible)
      set(${nvm_device} ${current_path} PARENT_SCOPE)
      break()
    elseif("fixed-partitions" IN_LIST current_compatible)
      string(FIND "${current_path}" "/" node_final_slash REVERSE)
      string(SUBSTRING "${current_path}" 0 ${node_final_slash} current_path)
      set(${nvm_device} ${current_path} PARENT_SCOPE)
      break()
    endif()

    string(FIND "${current_path}" "/" node_final_slash REVERSE)
    string(SUBSTRING "${current_path}" 0 ${node_final_slash} current_path)
  endwhile()
endfunction()

# Calculate erase/write sizes and provide definitions for them as well as calculating the maximum
# sectors (if the feature is enabled)
set(image 0)
set(auto_min_sectors 0)

while(${image} LESS ${CONFIG_UPDATEABLE_IMAGE_NUMBER})
  set(slot1_flash)
  set(slot1_size)
  set(erase_size_slot1)
  set(write_size_slot1)
  math(EXPR primary_slot "${image} * 2")

  dt_nodelabel(slot0_flash NODELABEL "slot${primary_slot}_partition" REQUIRED)
  dt_prop(slot0_size PATH "${slot0_flash}" PROPERTY "reg" INDEX 1)
  dt_get_erase_write_block_sizes(${slot0_flash} erase_size_slot0 write_size_slot0)

  if(CONFIG_BOOT_SWAP_USING_MOVE OR CONFIG_BOOT_SWAP_USING_OFFSET)
    if(DEFINED erase_size_slot0)
      zephyr_compile_definitions("MCUBOOT_SLOT${primary_slot}_EXPECTED_ERASE_SIZE=${erase_size_slot0}")
    endif()

    if(DEFINED write_size_slot0)
      zephyr_compile_definitions("MCUBOOT_SLOT${primary_slot}_EXPECTED_WRITE_SIZE=${write_size_slot0}")
    endif()
  endif()

  if(CONFIG_BOOT_MAX_IMG_SECTORS_AUTO)
    if(DEFINED slot0_size AND DEFINED erase_size_slot0)
      math(EXPR slot_min_sectors "${slot0_size} / ${erase_size_slot0}")

      if(${slot_min_sectors} GREATER ${auto_min_sectors})
        set(auto_min_sectors ${slot_min_sectors})

        if(${image} EQUAL 0)
          set(image_0_min_sectors ${slot_min_sectors})
        endif()
      endif()
    else()
      message(WARNING "Unable to determine erase size/total size of slot${primary_slot} partition")
    endif()
  endif()

  if(NOT CONFIG_SINGLE_APPLICATION_SLOT AND NOT CONFIG_SINGLE_APPLICATION_SLOT_RAM_LOAD)
    set(slot1_flash)
    set(slot1_size)
    set(erase_size_slot1)
    set(write_size_slot1)
    math(EXPR secondary_slot "${primary_slot} + 1")

    dt_nodelabel(slot1_flash NODELABEL "slot${secondary_slot}_partition" REQUIRED)
    dt_prop(slot1_size PATH "${slot1_flash}" PROPERTY "reg" INDEX 1)
    dt_get_erase_write_block_sizes(${slot1_flash} erase_size_slot1 write_size_slot1)

    if(CONFIG_BOOT_SWAP_USING_MOVE OR CONFIG_BOOT_SWAP_USING_OFFSET)
      if(DEFINED erase_size_slot1)
        zephyr_compile_definitions("MCUBOOT_SLOT${secondary_slot}_EXPECTED_ERASE_SIZE=${erase_size_slot1}")
      endif()

      if(DEFINED write_size_slot1)
        zephyr_compile_definitions("MCUBOOT_SLOT${secondary_slot}_EXPECTED_WRITE_SIZE=${write_size_slot1}")
      endif()
    endif()

    if(CONFIG_BOOT_MAX_IMG_SECTORS_AUTO)
      if(DEFINED slot1_size AND DEFINED erase_size_slot1)
        math(EXPR slot_min_sectors "${slot1_size} / ${erase_size_slot1}")

        if(${slot_min_sectors} GREATER ${auto_min_sectors})
          set(auto_min_sectors ${slot_min_sectors})

          if(${image} EQUAL 0)
            set(image_0_min_sectors ${slot_min_sectors})
          endif()
        endif()
      else()
        message(WARNING "Unable to determine erase size/total size of slot${secondary_slot} partition")
      endif()
    endif()
  endif()

  math(EXPR image "${image} + 1")
endwhile()

if(CONFIG_BOOT_MAX_IMG_SECTORS_AUTO)
  if("${auto_min_sectors}" GREATER "0")
    zephyr_compile_definitions("MIN_SECTOR_COUNT=${auto_min_sectors}")
    message("Calculated maximum number of sectors: ${auto_min_sectors}")
  else()
    message(WARNING "Unable to calculate minimum number of sector sizes, falling back to 128 sector default. Please disable CONFIG_BOOT_MAX_IMG_SECTORS_AUTO and set CONFIG_BOOT_MAX_IMG_SECTORS to the required value")
  endif()
endif()

if((CONFIG_BOOT_SWAP_USING_SCRATCH OR CONFIG_BOOT_SWAP_USING_MOVE OR CONFIG_BOOT_SWAP_USING_OFFSET) AND (DEFINED write_size_slot0 OR DEFINED write_size_slot1))
  zephyr_sources(flash_check.c)
endif()

if(SYSBUILD)
  if(CONFIG_SINGLE_APPLICATION_SLOT OR CONFIG_BOOT_FIRMWARE_LOADER OR CONFIG_BOOT_SWAP_USING_SCRATCH OR CONFIG_BOOT_SWAP_USING_MOVE OR CONFIG_BOOT_SWAP_USING_OFFSET OR CONFIG_BOOT_UPGRADE_ONLY OR CONFIG_BOOT_DIRECT_XIP OR CONFIG_BOOT_RAM_LOAD)
    # TODO: RAM LOAD support
    dt_nodelabel(slot0_flash NODELABEL "slot0_partition" REQUIRED)
    dt_get_nvm_device(${slot0_flash} slot0_device)

    if(NOT CONFIG_SINGLE_APPLICATION_SLOT)
      dt_nodelabel(slot1_flash NODELABEL "slot1_partition" REQUIRED)
      dt_get_nvm_device(${slot1_flash} slot1_device)

      if(NOT "${slot0_device}" STREQUAL "${slot1_device}")
        # Check both slots for the one with the largest write/erase block size
        dt_prop(write_size_slot0 PATH "${slot0_device}" PROPERTY "write-block-size")
        dt_prop(write_size_slot1 PATH "${slot1_device}" PROPERTY "write-block-size")

        if(CONFIG_MCUBOOT_LOGICAL_SECTOR_SIZE GREATER 0)
          set(erase_size_slot0 ${CONFIG_MCUBOOT_LOGICAL_SECTOR_SIZE})
          set(erase_size_slot1 ${CONFIG_MCUBOOT_LOGICAL_SECTOR_SIZE})
        else()
          dt_prop(erase_size_slot0 PATH "${slot0_device}" PROPERTY "erase-block-size")
          dt_prop(erase_size_slot1 PATH "${slot1_device}" PROPERTY "erase-block-size")
        endif()

        if(DEFINED erase_size_slot0 AND DEFINED erase_size_slot1)
          if(${erase_size_slot0} GREATER ${erase_size_slot1})
            set(erase_size ${erase_size_slot0})
          else()
            set(erase_size ${erase_size_slot1})
          endif()
        elseif(DEFINED erase_size_slot0)
          set(erase_size ${erase_size_slot0})
        elseif(DEFINED erase_size_slot1)
          set(erase_size ${erase_size_slot1})
        endif()

        if(DEFINED write_size_slot0 AND DEFINED write_size_slot1)
          if(${write_size_slot0} GREATER ${write_size_slot1})
            set(write_size ${write_size_slot0})
          else()
            set(write_size ${write_size_slot1})
          endif()
        elseif(DEFINED write_size_slot0)
          set(write_size ${write_size_slot0})
        elseif(DEFINED write_size_slot1)
          set(write_size ${write_size_slot1})
        endif()
      else()
        dt_prop(write_size PATH "${slot0_device}" PROPERTY "write-block-size")

        if(CONFIG_MCUBOOT_LOGICAL_SECTOR_SIZE GREATER 0)
          set(erase_size ${CONFIG_MCUBOOT_LOGICAL_SECTOR_SIZE})
        else()
          dt_prop(erase_size PATH "${slot0_device}" PROPERTY "erase-block-size")
        endif()
      endif()
    else()
      dt_prop(write_size PATH "${slot0_device}" PROPERTY "write-block-size")

      if(CONFIG_MCUBOOT_LOGICAL_SECTOR_SIZE GREATER 0)
        set(erase_size ${CONFIG_MCUBOOT_LOGICAL_SECTOR_SIZE})
      else()
        dt_prop(erase_size PATH "${slot0_device}" PROPERTY "erase-block-size")
      endif()
    endif()

    if(NOT DEFINED erase_size)
      message(WARNING "Unable to determine erase size of slot0 or slot1 partition, setting to 1 (this is probably wrong)")
      set(erase_size 1)
    endif()

    if(NOT DEFINED write_size)
      message(WARNING "Unable to determine write size of slot0 or slot1 partition, setting to 8 (this is probably wrong)")
      set(write_size 8)
    endif()

    if(${write_size} LESS 8)
      set(max_align_size 8)
    else()
      set(max_align_size ${write_size})
    endif()

    set(key_size 0)

    # Boot trailer magic size
    set(boot_magic_size 16)

    # Estimates for trailer TLV data size, this was taken from hello world builds for nrf52840dk
    if(CONFIG_BOOT_SIGNATURE_TYPE_RSA)
      if(CONFIG_BOOT_SIGNATURE_TYPE_RSA_LEN EQUAL 3072)
        set(boot_tlv_estimate 464)
      else()
        set(boot_tlv_estimate 336)
      endif()
    elseif(CONFIG_BOOT_SIGNATURE_TYPE_ECDSA_P256)
      # TLV info, SHA-256, key hash and a DER signature of up to 72 bytes.
      set(boot_tlv_estimate 152)
    elseif(CONFIG_BOOT_SIGNATURE_TYPE_ED25519)
      set(boot_tlv_estimate 144)
    else()
      set(boot_tlv_estimate 40)
    endif()

    if(CONFIG_BOOT_SIGNATURE_MLDSA)
      # ML-DSA key hash TLV and signature TLV, on top of the classical ones.
      if(CONFIG_BOOT_IMG_HASH_ALG_SHA512)
        set(mldsa_hash_size 64)
      else()
        set(mldsa_hash_size 32)
      endif()
      if(CONFIG_BOOT_MLDSA_44)
        set(mldsa_sig_size 2420)
      elseif(CONFIG_BOOT_MLDSA_65)
        set(mldsa_sig_size 3309)
      else()
        set(mldsa_sig_size 4627)
      endif()
      math(EXPR boot_tlv_estimate
        "${boot_tlv_estimate} + 4 + ${mldsa_hash_size} + 4 + ${mldsa_sig_size}")
      if(CONFIG_BOOT_IMG_HASH_ALG_SHA512)
        # The estimates above assume SHA-256 image and key hashes.
        math(EXPR boot_tlv_estimate "${boot_tlv_estimate} + 64")
      endif()
    endif()

    if(CONFIG_BOOT_ENCRYPT_RSA OR CONFIG_BOOT_ENCRYPT_EC256 OR CONFIG_BOOT_ENCRYPT_X25519)
      # 128-bit AES key size
      set(boot_enc_key_size 16)

      if(CONFIG_BOOT_SWAP_SAVE_ENCTLV)
        if(CONFIG_BOOT_ENCRYPT_RSA)
          set(key_size 256)
        elseif(CONFIG_BOOT_ENCRYPT_EC256)
          math(EXPR key_size "65 + 32 + ${boot_enc_key_size}")
        elseif(CONFIG_BOOT_ENCRYPT_X25519)
          math(EXPR key_size "32 + 32 + ${boot_enc_key_size}")
        endif()
      else()
        set(key_size "${boot_enc_key_size}")
      endif()

      align_up(${key_size} ${max_align_size} key_size)
      math(EXPR key_size "${key_size} * 2")
    endif()

    align_up(${boot_magic_size} ${write_size} boot_magic_size)

    if(CONFIG_SINGLE_APPLICATION_SLOT OR CONFIG_BOOT_FIRMWARE_LOADER)
      set(boot_swap_data_size 0)
    else()
      math(EXPR boot_swap_data_size "${max_align_size} * 4")
    endif()

    if(CONFIG_BOOT_SWAP_USING_SCRATCH OR CONFIG_BOOT_SWAP_USING_MOVE)
      if(CONFIG_BOOT_MAX_IMG_SECTORS_AUTO AND DEFINED image_0_min_sectors AND "${image_0_min_sectors}" GREATER "0")
        math(EXPR boot_status_data_size "${image_0_min_sectors} * (3 * ${write_size})")
      else()
        if(CONFIG_BOOT_MAX_IMG_SECTORS)
          math(EXPR boot_status_data_size "${CONFIG_BOOT_MAX_IMG_SECTORS} * (3 * ${write_size})")
        else()
          message(WARNING "CONFIG_BOOT_MAX_IMG_SECTORS is not defined, falling back to 128 sector default. Please set CONFIG_BOOT_MAX_IMG_SECTORS to the required value")
          math(EXPR boot_status_data_size "128 * (3 * ${write_size})")
        endif()
      endif()
    elseif(CONFIG_BOOT_SWAP_USING_OFFSET)
      if(CONFIG_BOOT_MAX_IMG_SECTORS_AUTO AND DEFINED image_0_min_sectors AND "${image_0_min_sectors}" GREATER "0")
        math(EXPR boot_status_data_size "${image_0_min_sectors} * (2 * ${write_size})")
      else()
        if(CONFIG_BOOT_MAX_IMG_SECTORS)
          math(EXPR boot_status_data_size "${CONFIG_BOOT_MAX_IMG_SECTORS} * (2 * ${write_size})")
        else()
          message(WARNING "CONFIG_BOOT_MAX_IMG_SECTORS is not defined, falling back to 128 sector default. Please set CONFIG_BOOT_MAX_IMG_SECTORS to the required value")
          math(EXPR boot_status_data_size "128 * (2 * ${write_size})")
        endif()
      endif()
    else()
      set(boot_status_data_size 0)
    endif()

    math(EXPR trailer_size "${key_size} + ${boot_magic_size} + ${boot_swap_data_size} + ${boot_status_data_size}")

    if(CONFIG_BOOT_SWAP_USING_MOVE OR CONFIG_BOOT_SWAP_USING_OFFSET)
      align_up(${trailer_size} ${erase_size} trailer_size)
    endif()

    math(EXPR required_size "${trailer_size} + ${boot_tlv_estimate}")

    if(CONFIG_SINGLE_APPLICATION_SLOT OR CONFIG_BOOT_FIRMWARE_LOADER)
      set(required_upgrade_size "0")
    else()
      math(EXPR required_upgrade_size "${boot_magic_size} + ${boot_swap_data_size} + ${boot_status_data_size}")

      if(CONFIG_BOOT_SWAP_USING_MOVE OR CONFIG_BOOT_SWAP_USING_OFFSET)
        align_up(${required_upgrade_size} ${erase_size} required_upgrade_size)
      endif()
    endif()

    # For swap methods, check if the extra sector has been included in the images, if not then
    # reduce the available image size by a sector to account for this
    if((CONFIG_BOOT_SWAP_USING_MOVE OR CONFIG_BOOT_SWAP_USING_OFFSET) AND erase_size_slot0 AND erase_size_slot1)
      dt_prop(slot0_size PATH "${slot0_flash}" PROPERTY "reg" INDEX 1)
      dt_prop(slot1_size PATH "${slot1_flash}" PROPERTY "reg" INDEX 1)

      if(${slot0_size} EQUAL ${slot1_size})
        math(EXPR required_size "${required_size} + ${erase_size}")
        math(EXPR required_upgrade_size "${required_upgrade_size} + ${erase_size}")
      endif()
    endif()
  else()
    set(required_size 0)
    set(required_upgrade_size 0)
  endif()

  set(mcuboot_image_footer_size ${required_size} CACHE INTERNAL "Estimated MCUboot image trailer size" FORCE)
  set(mcuboot_image_upgrade_footer_size ${required_upgrade_size} CACHE INTERNAL "Estimated MCUboot update image trailer size" FORCE)
endif()
