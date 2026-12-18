# Copyright (c) 2026 Intel Corporation
# SPDX-License-Identifier: MIT
ARG INTEL_REGISTRY=intel


# Only XPUMD binary artefacts for the XPUM project releases are (signed)
# images pushed to GHCR registry.
#
# Therefore options are either:
# - Building XPUMD using Ubuntu Go version in separate build stage, or
# - Taking official release binary from the published GHCR registry image
#
# Latter is chosen for simplicity and to avoid having multiple binary
# versions for the same XPUM(D) release.
#
# This should be safe because Golang binaries are statically compiled,
# and only dynamic dependency is through the generated Level-Zero Sysman
# Go bindings, to L0 driver (and system dependencies related to that).
#
# I.e. there should be problems only when "driver-base" image's Level-Zero loader
# (libze1) version differs from the L0 header version that was used to generate
# XPUMD L0 Go bindings.

# hadolint ignore=DL3026
FROM ghcr.io/intel/xpumanager/xpumd:v2.4.0 AS xpumd


# Final image based on driver base image
FROM ${INTEL_REGISTRY}/compute-runtime:latest-runtime-ubuntu24.04 AS driver-base

# verify that driver image has L0 loader version compatible with XPUMD
SHELL ["/bin/bash", "-o", "pipefail", "-c"]
RUN PKG_VERSION=$(dpkg -s libze1 2>/dev/null | awk '/^Version/ {print $2}'); \
    if ! dpkg --compare-versions "$PKG_VERSION" ge "1.34.0"; then \
        echo "ERROR: bad 'libze1' version: $PKG_VERSION < 1.34.0"; \
        exit 1; \
    fi

# one sees "xpu-smi" version from its package, and used package repo may have
# any version of it, so this is just for the (reliably known) "xpumd" version
LABEL image.xpumd.version=v2.4.0

# XPUMD binaries, component licenses, config files
COPY --from=xpumd /usr/local/bin/ /usr/local/bin/
COPY --from=xpumd /usr/share/doc/xpumd/ /usr/share/doc/xpumd/
COPY --from=xpumd /etc/xpumd/ /etc/xpumd/
# Sysman mock/stub library for XPUMD testing on HW without GPU
#COPY --from=xpumd /usr/local/lib/ /usr/local/lib/

# Install XPU-SMI and few small low-level debugging tools listed in doc

# Project Hadolint & Trivy rules block installing Recommends, so optional
# driver dependencies for accessing kernel APIs (required for full Level-Zero
# GPU management functionality), have to be installed explicitly instead of
# relying on "xpu-smi" package "Recommends":
# + intel-metrics-* - HW OA counter access
# + libnl-genl-* - GPU error metrics (netlink)
# + libtracefs - GPU error logging
# + libudev - GPU events
# (Add also few minimal tools for debugging monitoring & management issues)
RUN apt-get update && \
    apt-get install -y --no-install-recommends xpu-smi \
      intel-metrics-discovery intel-metrics-library libnl-genl-3-200 libtracefs1 libudev1 \
      pciutils strace && \
    rm -rf /var/lib/apt/lists/*

# TODO: this version of XPUMD does not yet ship minimal config.
#
# Having "EOF" in quotes, avoids variable expansion for the script.
# ------------------------------------
RUN cat <<"EOF" > /etc/xpumd/config-minimal.yaml
# Minimal XPUMD config, similar to the XPUM v1.x daemon / exporter.
# Just Sysman (GPU metrics) receiver and Prometheus exporter, with
# no logs handling, device watch or OTel (metrics, traces, logs)
# API support enabled.

receivers:
  intel_xpu:
    fail_on_sysman_init_error: true
    collection_interval: 5s
    sampling_interval: 1s
    initial_delay: 1s
    timeout: 0

exporters:
  prometheus:
    endpoint: "0.0.0.0:8080"

service:
  telemetry:
    logs:
      level: info
      disable_stacktrace: true
  pipelines:
    metrics:
      receivers: [intel_xpu]
      exporters: [prometheus]
EOF

# ------------------------------------
# ^ Hadolint requires extra empty line after terminating EOF:
# https://github.com/hadolint/hadolint/issues/1137

# default "intel_xpu_info" socket dir
ENV XDG_RUNTIME_DIR=/run/xpumd

# Add entrypoint wrapper script that avoids need to use
# "--entrypoint" option when user wants to run something
# else than "xpumd".
RUN cat <<"EOF" > /entrypoint.sh
#!/bin/sh
if [ "$#" -eq 0 ] || [ "${1#-}" != "$1" ]; then
	set -- xpumd "$@"
fi
exec "$@"
EOF

# support running XPUMD also with default non-root user
# when XPUMD config enables "intel_xpu_info" exporter
RUN install -d -o 65534 -g 0 -m 0770 "$XDG_RUNTIME_DIR" && \
    chmod 755 /entrypoint.sh

# "nobody" by default
USER 65534:65534

# Support / configure "health_check" extension (added in XPUMD v2.4.0)
# also for Docker, instead of using it just in Kubernetes deployments?
HEALTHCHECK NONE

ENTRYPOINT ["/entrypoint.sh"]

# Run XPUMD with minimal setup offering similar functionality
# to the XPUM v1.x image (except for metrics being modeled after
# OTel development spec, and support for the Intel specific APIs
# being dropped in v2.x).
CMD ["--config", "/etc/xpumd/config-minimal.yaml"]

#CMD ["xpu-smi", "-h"]