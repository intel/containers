# Copyright (c) 2026 Intel Corporation
# SPDX-License-Identifier: MIT

# NOTE: Xe3P GPUs require FORCE_XE3P_KERNEL=1 in the runtime environment, e.g.:
#   docker run -e FORCE_XE3P_KERNEL=1 ... <image> <model>

# Global ARG (before the first FROM) so it can be used in the FROM lines of every stage.
ARG INTEL_REGISTRY=intel

######################### RUST BUILD IMAGE #########################
# Build the Rust frontend (`vllm-rs`) in a dedicated stage so the main image
# doesn't need the rust toolchain. Runs in parallel with vllm-base.
#
# Unlike upstream Dockerfile.xpu (which COPYs the rust build inputs from the
# host build context), this stage clones the vLLM repo so nothing is copied
# from the host. It uses the same OS as the target image.
FROM ubuntu:26.04 AS rust-build-cache

RUN apt-get update && \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        git \
        gcc \
        g++ \
        make \
        perl \
        python3 \
        python3-pip \
        python3-venv && \
    rm -rf /var/lib/apt/lists/*

# Ubuntu's Python is externally managed (PEP 668) and its apt-installed packages (e.g. packaging) cannot be upgraded by
# pip, so the Rust build requirements go into a virtualenv.
RUN python3 -m venv /opt/rust-venv
ENV PATH="/opt/rust-venv/bin:${PATH}"

WORKDIR /workspace

# Full clone (no --depth) so setuptools_scm can derive the exact version from
# tags/history during the relink stage below.
# Then install the Rust build requirements published in the cloned tree.
RUN git clone --branch v0.35.0 https://github.com/vllm-project/vllm.git . && \
    python3 -m pip install --no-cache-dir -r requirements/build/rust.txt

ENV CARGO_BUILD_JOBS=4

RUN --mount=type=cache,target=/root/.cargo/registry,sharing=locked \
    --mount=type=cache,target=/root/.cargo/git,sharing=locked \
    SETUPTOOLS_SCM_PRETEND_VERSION="0.0.0+docker.cache" bash tools/build_rust.sh

FROM rust-build-cache AS rust-build

RUN --mount=type=cache,target=/root/.cargo/registry,sharing=locked \
    --mount=type=cache,target=/root/.cargo/git,sharing=locked \
    SETUPTOOLS_SCM_PRETEND_METADATA="{dirty=false}" bash tools/build_rust.sh

######################### XPU KERNELS BUILD STAGE #########################
# Build vllm-xpu-kernels from source on the OMIX devel PyTorch image, so the kernels are compiled against the exact
# OMIX-built torch and system oneAPI instead of the prebuilt wheel (built against upstream torch and upstream oneAPI).
FROM ${INTEL_REGISTRY}/pytorch:xpu-2.16.0-omix0.6.0-devel-ubuntu26.04-downstream_preview AS xpu-kernels-build

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# Build tunables. MAX_JOBS caps parallel compile jobs; TORCH_XPU_ARCH_LIST selects the AOT-compiled GPU targets.
ARG MAX_JOBS=12
ARG TORCH_XPU_ARCH_LIST=cri,bmg,pvc,xe3
ARG XPU_KERNELS_GIT_URL=https://github.com/vllm-project/vllm-xpu-kernels
ARG XPU_KERNELS_GIT_REF=v0.1.18

RUN apt-get update && \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends git gcc g++ make && \
    rm -rf /var/lib/apt/lists/*

WORKDIR /workspace/vllm-xpu-kernels
RUN git clone --branch "${XPU_KERNELS_GIT_REF}" --depth 1 "${XPU_KERNELS_GIT_URL}" .

# vllm-xpu-kernels pins a sycl-tla commit (CUTLASS_REVISION in CMakeLists.txt) that no branch or tag may point to, so
# CMake's FetchContent clone + checkout can fail ("unable to read tree"). Read the pinned SHA from the checked-out
# kernels source, fetch it by SHA, and hand it to CMake through VLLM_CUTLASS_SRC_DIR so it skips its own clone. The
# pinned revision must provide the intel_gpu_cri target (CRI/Xe3P support).
ARG SYCL_TLA_GIT_URL=https://github.com/intel/sycl-tla.git
RUN SYCL_TLA_REVISION="$(sed -n '/set(CUTLASS_REVISION/{n;s/^[[:space:]]*"\([0-9a-f]\{40\}\)".*/\1/p;q}' CMakeLists.txt)" && \
    test -n "${SYCL_TLA_REVISION}" && echo "sycl-tla revision: ${SYCL_TLA_REVISION}" && \
    git init /workspace/sycl-tla && \
    git -C /workspace/sycl-tla fetch --depth 1 "${SYCL_TLA_GIT_URL}" "${SYCL_TLA_REVISION}" && \
    git -C /workspace/sycl-tla checkout --detach FETCH_HEAD && \
    grep -q intel_gpu_cri /workspace/sycl-tla/CMakeLists.txt

# Do not install the repo's requirements.txt: it pins upstream torch==2.15.0+xpu and would replace the OMIX torch. Only
# its build tools are installed. The constraint makes pip fail instead of touching torch/triton.
RUN --mount=type=cache,target=/root/.cache/pip \
    pip list --format=freeze | grep -iE '^(torch|triton)==' > /tmp/torch-constraint.txt && \
    test -s /tmp/torch-constraint.txt && cat /tmp/torch-constraint.txt && \
    pip install -c /tmp/torch-constraint.txt \
        regex "cmake>=3.26" "packaging>=24.2" scipy "setuptools-scm>=8" "setuptools>=77.0.3,<80.0.0" wheel build ninja psutil

# SYCL_HOME is required by torch.utils.cpp_extension (the kernels' setup.py asserts it is set).
RUN --mount=type=cache,target=/root/.cache/pip \
    source /opt/intel/oneapi/compiler/latest/env/vars.sh && \
    source /opt/intel/oneapi/umf/latest/env/vars.sh && \
    source /opt/intel/oneapi/mkl/latest/env/vars.sh && \
    source /opt/intel/oneapi/pti/latest/env/vars.sh && \
    source /opt/intel/oneapi/ccl/latest/env/vars.sh && \
    source /opt/intel/oneapi/tcm/latest/env/vars.sh && \
    source /opt/intel/oneapi/libfabric/latest/env/vars.sh && \
    export SYCL_HOME=/opt/intel/oneapi/compiler/latest && \
    export VLLM_CUTLASS_SRC_DIR=/workspace/sycl-tla && \
    export MAX_JOBS="${MAX_JOBS}" TORCH_XPU_ARCH_LIST="${TORCH_XPU_ARCH_LIST}" && \
    export SETUPTOOLS_SCM_PRETEND_VERSION=0.1.18 && \
    pip wheel --no-build-isolation --no-deps -w /workspace/wheels . 2>&1 | tee /workspace/xpu_kernels_build.log && \
    ls -lh /workspace/wheels/vllm_xpu_kernels-*.whl


######################### BASE IMAGE #########################
# The OMIX runtime PyTorch image already provides OMIX/oneAPI, the /opt/venv virtualenv (on PATH), the OMIX-built
# torch, triton, torchvision and torchaudio, and the oneAPI LD_LIBRARY_PATH.
FROM ${INTEL_REGISTRY}/pytorch:xpu-2.16.0-omix0.6.0-ubuntu26.04-downstream_preview AS vllm-base

WORKDIR /workspace/

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

RUN apt-get update && \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        gcc \
        g++ \
        make \
        ca-certificates \
        curl \
        git \
        gnupg \
        libatomic1 \
        libsndfile1 \
        libsm6 \
        libxext6 \
        libaio-dev \
        libgl1 \
        numactl \
        wget \
        vim-tiny && \
    rm -rf /var/lib/apt/lists/*

WORKDIR /workspace/vllm

# Do NOT set PIP_EXTRA_INDEX_URL to the XPU index: anything resolving `torch` from it would replace the OMIX torch.
# Instead, a constraint pins the installed torch stack so pip fails the build rather than replacing it.
# Upstream XPU wheels share the OMIX version strings (e.g. torch 2.16.0+xpu), so each wheel's origin is recorded too
# and re-checked at the end of the build.
RUN git clone --branch v0.35.0 https://github.com/vllm-project/vllm.git . && \
    pip list --format=freeze | grep -iE '^(torch|torchvision|torchaudio|triton)==' > /etc/torch-constraint.txt && \
    test "$(wc -l < /etc/torch-constraint.txt)" -ge 4 && cat /etc/torch-constraint.txt && \
    python -P -c "import importlib.metadata as m; [print(d, m.version(d), m.distribution(d).read_text('direct_url.json')) for d in ('torch', 'torchvision', 'torchaudio', 'triton')]" > /etc/torch-provenance.txt && \
    cat /etc/torch-provenance.txt
ENV PIP_CONSTRAINT=/etc/torch-constraint.txt

# vLLM's own requirements pin upstream torch/triton/torchvision and the prebuilt vllm_xpu_kernels; those are provided by
# the OMIX-built wheels instead, so they are dropped along with the PyTorch XPU index. torchcodec has no OMIX build and
# is installed on its own from that index.
RUN --mount=type=cache,target=/root/.cache/pip \
    grep -vE '^(torch|torchvision|torchaudio|torchcodec|triton|vllm[-_]xpu[-_]kernels)\b|download\.pytorch\.org' requirements/xpu.txt > requirements/xpu-omix.txt && \
    ! grep -q 'download\.pytorch\.org' requirements/xpu-omix.txt && \
    pip install --no-deps --index-url https://download.pytorch.org/whl/xpu "torchcodec>=0.16"

# vllm-xpu-kernels compiled on OMIX (see the xpu-kernels-build stage).
COPY --from=xpu-kernels-build /workspace/wheels /tmp/xpu-kernels-wheels
RUN --mount=type=cache,target=/root/.cache/pip \
    pip install --no-deps /tmp/xpu-kernels-wheels/vllm_xpu_kernels-*.whl && \
    rm -rf /tmp/xpu-kernels-wheels

CMD ["/bin/bash"]


######################### WHEEL BUILD STAGE #########################
# Produces a standalone dist/*.whl artifact (independent of the runtime image
# below).
FROM vllm-base AS vllm-build

ARG GIT_REPO_CHECK=0

RUN --mount=type=cache,target=/root/.cache/pip \
    pip install grpcio-tools protobuf nanobind && \
    pip install -r requirements/xpu-omix.txt

# Drop the pre-built Rust artifacts into the cloned source tree. setup.py
# detects them and ships them as-is, skipping the local Rust build.
COPY --from=rust-build /workspace/vllm/vllm-rs vllm/vllm-rs
# Also ship the Cargo manifest/lockfile so image scanners see the crate versions built into vllm-rs.
COPY --from=rust-build /workspace/rust/Cargo.toml /workspace/rust/Cargo.lock rust/

RUN if [ "$GIT_REPO_CHECK" != 0 ]; then bash tools/check_repo.sh; fi

RUN --mount=type=cache,target=/root/.cache/pip \
    VLLM_TARGET_DEVICE=xpu python3 setup.py bdist_wheel --dist-dir=dist --py-limited-api=cp38


######################### UCX + NIXL BUILD STAGE #########################
# Build UCX and NIXL in a dedicated stage so compiler/autotools layers are
# never included in the final runtime image.
FROM vllm-base AS ucx-nixl-build

# Keep UCX_VERSION aligned with the UCX that NIXL itself builds against for this
# NIXL_VERSION (nixl contrib/Dockerfile.manylinux: ARG UCX_REF), so XPU runs the
# same UCX commit as the released nixl-cu* wheels rather than an untested pairing.
ARG UCX_VERSION=v1.23.x
ARG NIXL_VERSION=v1.5.2

# Build-time only: compiler, autotools, verbs dev headers, and the Level-Zero
# dev headers required by `./configure --with-ze=yes` (base ships only the L0
# runtime). diffutils provides cmp/diff used by libtool/configure.
RUN apt-get update && \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        gcc \
        g++ \
        make \
        autoconf \
        automake \
        libtool \
        diffutils \
        pkg-config \
        libibverbs-dev \
        librdmacm-dev \
        libze-dev && \
    rm -rf /var/lib/apt/lists/*

# Build UCX and a NIXL wheel here so their build dependencies stay out of the final image.
# patchelf (installed via pip) is used by the NIXL wheel build to rewrite
# RPATH entries, making the wheel portable across stages.
# hadolint ignore=DL3003
RUN --mount=type=cache,target=/root/.cache/pip \
    git clone --depth 1 --branch "${UCX_VERSION}" https://github.com/openucx/ucx /tmp/ucx_source && \
    cd /tmp/ucx_source && \
    bash autogen.sh && \
    ./configure --prefix=/opt/ucx --with-ze=yes --enable-examples --enable-mt && \
    make CFLAGS="-Wno-error=incompatible-pointer-types" -j"$(nproc)" && make install && \
    git clone --depth 1 --branch "${NIXL_VERSION}" https://github.com/ai-dynamo/nixl /tmp/nixl_source && \
    cd /tmp/nixl_source && \
    pip install --upgrade meson meson-python pybind11 patchelf build "setuptools>=80.9.0" && \
    pip install -r requirements.txt && \
    PKG_CONFIG_PATH=/opt/ucx/lib/pkgconfig \
    LD_LIBRARY_PATH=/opt/ucx/lib:${LD_LIBRARY_PATH} \
    python -m pip wheel --no-deps . -w /tmp/nixl_wheels/ && \
    find /opt/ucx -type f \( -name '*.a' -o -name '*.la' \) -delete && \
    rm -rf /opt/ucx/include /opt/ucx/share /opt/ucx/etc /opt/ucx/lib/cmake \
           /tmp/ucx_source /tmp/nixl_source

######################### RUNTIME IMAGE #########################
FROM vllm-base AS vllm-runtime
SHELL ["/bin/bash", "-o", "pipefail", "-c"]
ARG PYTHON_VERSION=3.14

# Must match the ucx-nixl-build stage above: ARG does not cross stages, so a
# stale value here installs a meta package that disagrees with the built wheel.
ARG NIXL_VERSION=v1.5.2

# Copy compiled UCX runtime libraries and the pre-built NIXL wheel.
# UCX/NIXL build tools are not installed here; the gcc toolchain from vllm-base remains (Triton needs it at runtime).
COPY --from=ucx-nixl-build /opt/ucx /opt/ucx
COPY --from=ucx-nixl-build /tmp/nixl_wheels /tmp/nixl_wheels

# Appended to (not replacing) the oneAPI library path inherited from the PyTorch image.
ENV LD_LIBRARY_PATH=/opt/ucx/lib:${LD_LIBRARY_PATH}

# Copy credist.txt from the devel image.
COPY --from=xpu-kernels-build /opt/intel/oneapi/compiler/2026.3/share/doc/compiler/credist.txt /opt/intel/oneapi/compiler/2026.3/share/doc/compiler/credist.txt

# Install RDMA runtime libraries (no build tools) and the pre-built NIXL wheel.
RUN --mount=type=cache,target=/root/.cache/pip \
    apt-get update && \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        rdma-core \
        ibverbs-providers \
        libibverbs1 \
        librdmacm1t64 \
        libibumad3 \
        libibmad5 \
        libze-dev && \
    rm -rf /var/lib/apt/lists/* && \
    pip install --no-deps /tmp/nixl_wheels/nixl*.whl && \
    pip install --no-deps "nixl==${NIXL_VERSION}" && \
    rm -rf /tmp/nixl_wheels

RUN --mount=type=cache,target=/root/.cache/pip \
    pip install grpcio-tools protobuf nanobind && \
    pip install -r requirements/xpu-omix.txt

# Drop the pre-built Rust artifacts into the cloned source tree. setup.py
# detects them and ships them as-is, skipping the local Rust build.
COPY --from=rust-build /workspace/vllm/vllm-rs vllm/vllm-rs

ARG GIT_REPO_CHECK=0
RUN if [ "$GIT_REPO_CHECK" != 0 ]; then bash tools/check_repo.sh; fi

ENV VLLM_TARGET_DEVICE=xpu
ENV VLLM_WORKER_MULTIPROC_METHOD=spawn

RUN --mount=type=cache,target=/root/.cache/pip \
    pip install --no-build-isolation --no-deps . && \
    pip install -e tests/vllm_test_utils

# Fail fast: the OMIX torch stack must be intact and the kernels must import against it (no GPU needed).
RUN python -P -c "import torch, vllm, vllm_xpu_kernels; print('torch', torch.__version__); assert torch.__version__.endswith('+xpu')" && \
    diff <(pip list --format=freeze | grep -iE '^(torch|torchvision|torchaudio|triton)==') /etc/torch-constraint.txt && \
    diff <(python -P -c "import importlib.metadata as m; [print(d, m.version(d), m.distribution(d).read_text('direct_url.json')) for d in ('torch', 'torchvision', 'torchaudio', 'triton')]") /etc/torch-provenance.txt && \
    test -f /opt/intel/oneapi/compiler/latest/include/sycl/sycl.hpp && \
    test -e /opt/intel/oneapi/libfabric/latest/lib/libfabric.so.1 && \
    ! ldd /opt/intel/oneapi/libfabric/latest/lib/libfabric.so.1 | grep -q 'not found'

ENTRYPOINT ["vllm", "serve"]