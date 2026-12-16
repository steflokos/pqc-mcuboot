# SPDX-License-Identifier: Apache-2.0
#
# Reproducible test environment for MCUboot's ML-DSA (FIPS 204) support:
# the Rust simulator, the imgtool pytest suite, imgtool -> simulator
# interop, and a board-agnostic Cortex-M footprint report.
#
# Build and run it through ci/pqc_docker/run.sh, which mounts the checkout
# at /work and keeps Cargo caches and build output in named volumes.

# Debian 13 (trixie): Python 3.13, OpenSSL 3.5 (ML-DSA-aware CLI), gcc 14.
FROM rust:1.100.1-trixie@sha256:df62ac7989cb1de3fe91497ed50fdb5148534baafcb75bdabef0a5f7b965f7a2 AS pqc

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        python3 \
        python3-venv \
        cmake \
        git \
        openssl \
        gcc-arm-none-eabi \
        libnewlib-arm-none-eabi \
        binutils-arm-none-eabi && \
    rm -rf /var/lib/apt/lists/*

COPY requirements.lock /tmp/requirements.lock
RUN python3 -m venv /opt/venv && \
    /opt/venv/bin/pip install --no-cache-dir -r /tmp/requirements.lock && \
    rm /tmp/requirements.lock

ENV PATH=/opt/venv/bin:$PATH \
    PYTHONDONTWRITEBYTECODE=1 \
    CARGO_TARGET_DIR=/cache/target \
    CARGO_TERM_COLOR=always

# The checkout is bind-mounted and owned by the host user.
RUN git config --system --add safe.directory '*'

WORKDIR /work
ENTRYPOINT ["/work/ci/pqc_docker/pqc_run.sh"]
CMD ["help"]

# --- Fault-injection hardening (FIH) kit -----------------------------------
# MCUboot's ci/fih_test_docker scripts build TF-M for the emulated MPS2 AN521
# board with this checkout as BL2, then skip instructions with GDB under QEMU.
# Built with: docker build --target fih (ci/pqc_docker/fih.sh does this).
FROM pqc AS fih

RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        qemu-system-arm \
        gdb-multiarch \
        file \
        libncurses6 && \
    rm -rf /var/lib/apt/lists/*

# TF-M's build needs a few Python packages the base image lacks.
COPY fih/requirements.lock /tmp/fih-requirements.lock
RUN /opt/venv/bin/pip install --no-cache-dir -r /tmp/fih-requirements.lock && \
    rm /tmp/fih-requirements.lock

# The kit expects its venv at /root/work/.venv and the sources under
# /root/work/tfm (see ci/fih_test_docker/paths.sh).
RUN mkdir -p /root/work/tfm && ln -s /opt/venv /root/work/.venv

WORKDIR /root/work/tfm
ENTRYPOINT []
CMD ["bash"]
