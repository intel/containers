# Copyright (c) 2026 Intel Corporation
# SPDX-License-Identifier: MIT

ARG INTEL_REGISTRY=intel

########################################
# torch-build: compile the PyTorch XPU wheel from sources against the OMIX devel image
########################################
FROM ${INTEL_REGISTRY}/omix:0.6.0-devel-ubi10 AS torch-build

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

ARG MAX_JOBS=12
ARG TORCH_XPU_ARCH_LIST=cri,pvc,bmg,dg2,arl-h,mtl-h,lnl-m
ARG PYTORCH_GIT_URL=https://github.com/pytorch/pytorch

WORKDIR /workspace

RUN dnf install -y \
        gcc \
        gcc-c++ \
        make \
        git \
        libatomic \
        python3.12 \
        python3.12-devel \
        python3.12-pip \
        libjpeg-turbo-devel \
        libpng-devel && \
    dnf clean all && \
    rm -rf /var/cache/dnf && \
    python3.12 -m venv /opt/build-venv
ENV PATH="/opt/build-venv/bin:$PATH"

# Clone PyTorch at the release tag matching TORCH_VERSION with submodules, and prepare torch-xpu-ops.
#
# torch-xpu-ops is NOT a pytorch submodule: caffe2/CMakeLists.txt clones it at the commit pinned in
# third_party/xpu.txt. Pre-clone it at that exact pin so cmake finds HEAD == pin, skips its own clone and keeps our
# edits. It hardcodes -Werror after the env CXXFLAGS, so a compile-time -Wno-error cannot win (last flag wins); strip
# -Werror so newer-GCC false positives stay warnings.
WORKDIR /workspace/pytorch-src
RUN git clone --recursive --branch v2.16.0 ${PYTORCH_GIT_URL} . && \
    git submodule sync && \
    git submodule update --init --recursive && \
    XPU_OPS_DIR=third_party/torch-xpu-ops && \
    XPU_OPS_COMMIT="$(tr -d '[:space:]' < third_party/xpu.txt)" && \
    git clone --quiet https://github.com/intel/torch-xpu-ops.git "${XPU_OPS_DIR}" && \
    git -C "${XPU_OPS_DIR}" checkout --quiet "${XPU_OPS_COMMIT}" && \
    find "${XPU_OPS_DIR}" \( -name '*.cmake' -o -name 'CMakeLists.txt' \) \
        -exec sed -i -E 's/-Werror(=[^ "'"'"']+)?//g' {} +

RUN --mount=type=cache,target=/root/.cache/pip \
    python -m pip install --upgrade pip && \
    python -m pip install -r requirements.txt && \
    python -m pip install "setuptools>=83.0.0" build

# Compile the wheel. The oneAPI env is sourced so the build links the system oneAPI. The wheel carries no Intel runtime
# dependencies: the final OMIX image provides the system oneAPI that the wheel links against at runtime.
# -Wno-error demotes warnings so PyTorch's -Werror cannot fail the build on newer-GCC false positives.
RUN --mount=type=cache,target=/root/.cache/pip \
    source /opt/intel/oneapi/compiler/latest/env/vars.sh && \
    source /opt/intel/oneapi/umf/latest/env/vars.sh && \
    source /opt/intel/oneapi/mkl/latest/env/vars.sh && \
    source /opt/intel/oneapi/pti/latest/env/vars.sh && \
    source /opt/intel/oneapi/ccl/latest/env/vars.sh && \
    source /opt/intel/oneapi/tcm/latest/env/vars.sh && \
    source /opt/intel/oneapi/libfabric/latest/env/vars.sh && \
    export MAX_JOBS=${MAX_JOBS} TORCH_XPU_ARCH_LIST=${TORCH_XPU_ARCH_LIST} && \
    export USE_XPU=1 USE_ONEMKL=1 USE_XCCL=1 USE_STATIC_MKL=1 USE_CUDA=0 && \
    export _GLIBCXX_USE_CXX11_ABI=1 && \
    export CXXFLAGS="${CXXFLAGS} -Wno-error" && \
    export PYTORCH_BUILD_VERSION="2.16.0+xpu" && \
    export PYTORCH_BUILD_NUMBER=1 && \
    rm -rf build dist torch.egg-info && \
    python -m build --wheel --no-isolation 2>&1 | tee pytorch_build.log && \
    if grep -q "Cannot find a library with LAPACK API. Not using LAPACK." pytorch_build.log; then \
        echo "[ERROR] LAPACK support is not enabled in PyTorch build." && exit 1; fi && \
    if grep -q "oneCCL library not found!!" pytorch_build.log; then \
        echo "[ERROR] XCCL support is not enabled in PyTorch build." && exit 1; fi && \
    ls -lh dist/torch-*.whl

# Build Triton (XPU backend) and torchvision from source in this same stage, against the same Intel OMIX/oneAPI and the torch
# wheel just built, so torch, Triton and torchvision in the final image are all built from source.
# torchaudio is the exception: the final stage installs the upstream binary wheel.
ARG TRITON_XPU_GIT_URL=https://github.com/intel/intel-xpu-backend-for-triton.git
ARG TORCHVISION_GIT_URL=https://github.com/pytorch/vision

# Triton: use the commit PyTorch pins for this release (.ci/docker/ci_commit_pins/triton-xpu.txt) so it matches torch.
# Triton downloads its pinned LLVM during the build; ninja/cmake come from pip.
WORKDIR /workspace/triton-src
RUN --mount=type=cache,target=/root/.cache/pip \
    source /opt/intel/oneapi/compiler/latest/env/vars.sh && \
    source /opt/intel/oneapi/umf/latest/env/vars.sh && \
    source /opt/intel/oneapi/pti/latest/env/vars.sh && \
    source /opt/intel/oneapi/tcm/latest/env/vars.sh && \
    TRITON_COMMIT="$(tr -d '[:space:]' < /workspace/pytorch-src/.ci/docker/ci_commit_pins/triton-xpu.txt)" && \
    git clone --quiet "${TRITON_XPU_GIT_URL}" . && \
    git checkout --quiet "${TRITON_COMMIT}" && \
    git submodule update --init --recursive && \
    python -m pip install cmake ninja pybind11 nanobind lit wheel && \
    export MAX_JOBS=${MAX_JOBS} TRITON_BUILD_PROTON=0 TRITON_BUILD_UT=0 TRITON_BUILD_BINARY=0 && \
    SRC_DIR="$([ -f setup.py ] && echo . || echo python)" && \
    python -m pip wheel --no-build-isolation --no-deps -w /workspace/wheels "${SRC_DIR}" 2>&1 | tee /workspace/triton_build.log && \
    ls -lh /workspace/wheels/

# torchvision: needs the freshly built torch importable (its build imports torch), hence the oneAPI env for libsycl.
WORKDIR /workspace/vision-src
RUN --mount=type=cache,target=/root/.cache/pip \
    source /opt/intel/oneapi/compiler/latest/env/vars.sh && \
    source /opt/intel/oneapi/umf/latest/env/vars.sh && \
    source /opt/intel/oneapi/mkl/latest/env/vars.sh && \
    source /opt/intel/oneapi/pti/latest/env/vars.sh && \
    source /opt/intel/oneapi/ccl/latest/env/vars.sh && \
    source /opt/intel/oneapi/tcm/latest/env/vars.sh && \
    source /opt/intel/oneapi/libfabric/latest/env/vars.sh && \
    git clone --quiet --depth 1 --branch v0.29.1 "${TORCHVISION_GIT_URL}" . && \
    python -m pip install --no-deps /workspace/pytorch-src/dist/torch-*.whl && \
    python -c "import torch; print('build torch', torch.__version__, torch.version.xpu)" && \
    export MAX_JOBS=${MAX_JOBS} BUILD_VERSION="0.29.1" && \
    python -m pip wheel --no-build-isolation --no-deps -w /workspace/wheels . 2>&1 | tee /workspace/vision_build.log && \
    cp /workspace/pytorch-src/dist/torch-*.whl /workspace/wheels/ && \
    ls -lh /workspace/wheels/

########################################
# Final image
########################################
FROM ${INTEL_REGISTRY}/omix:0.6.0-devel-ubi10

########################################
# Install Python and create a virtual environment
########################################

RUN dnf --disablerepo='intel-graphics-*' install -y \
        python3.12 \
        python3.12-devel \
        python3.12-pip && \
    python3.12 --version && \
    dnf clean all && \
    rm -rf /var/cache/dnf && \
    mkdir -p /opt && \
    python3.12 -m venv /opt/venv

ENV PATH="/opt/venv/bin:$PATH"
RUN --mount=type=cache,target=/root/.cache/pip pip install --no-cache-dir --upgrade pip 'setuptools>=83.0.0' wheel
# A C++ compiler is required at runtime by torch.compile. Intel® OMIX images additionally need libjpeg and libpng, the runtime
# libraries behind torchvision image decoding.
RUN dnf --disablerepo='intel-graphics-*' install -y \
    openssl \
    binutils \
    git \
    libatomic \
    libjpeg-turbo \
    libpng \
    gcc-c++ && \
    dnf clean all && \
    rm -rf /var/cache/dnf
# Triton XPU needs the Level-Zero headers at runtime.
RUN dnf install -y level-zero-devel && \
    dnf clean all && \
    rm -rf /var/cache/dnf


########################################
# Install PyTorch for the XPU device backend
########################################

# DEVICE = <'cpu' or 'xpu'>
ENV DEVICE=xpu \
    TORCH_VERSION=2.16.0 \
    TORCH_AUDIO_VERSION=2.11.0 \
    TORCH_VISION_VERSION=0.29.1

SHELL ["/bin/bash", "-o", "pipefail", "-c"]
# Install torch, Triton and torchvision from the wheels built in the torch-build stage, without dependency resolution.
# There is no torchaudio build for this torch version, so the published torchaudio wheel (an older release) is used. It is
# installed with --no-deps so pip does not replace the torch built here with the version that wheel was built against.
RUN --mount=type=cache,target=/root/.cache/pip \
    --mount=type=bind,from=torch-build,source=/workspace/wheels,target=/tmp/wheels \
    pip install --no-deps /tmp/wheels/torch-*.whl /tmp/wheels/triton*.whl /tmp/wheels/torchvision-*.whl \
    && pip list --format=freeze | grep -i '^torch==' > /tmp/torch-constraint.txt \
    && test -s /tmp/torch-constraint.txt \
    && cat /tmp/torch-constraint.txt \
    && pip install -c /tmp/torch-constraint.txt \
        filelock typing-extensions sympy networkx jinja2 fsspec numpy pyelftools pillow==13.0.0 setuptools \
    && pip install -c /tmp/torch-constraint.txt --no-deps --index-url https://download.pytorch.org/whl/xpu \
        torchaudio==${TORCH_AUDIO_VERSION} \
    && test "$(pip list --format=freeze | grep -i '^torch==')" = "$(cat /tmp/torch-constraint.txt)" \
    && rm -rf /tmp/pip-* /tmp/torch-constraint.txt

# Devel image: set the environment that oneAPI's setvars.sh would export, so compilers, CMake, pkg-config and the oneAPI
# libraries work in processes started without sourcing it.
ENV ONEAPI_ROOT=/opt/intel/oneapi \
    CCL_CONFIGURATION=cpu_gpu_dpcpp \
    CCL_CONFIGURATION_PATH= \
    CCL_ROOT=/opt/intel/oneapi/ccl/latest \
    CMAKE_PREFIX_PATH=/opt/intel/oneapi/tbb/latest/env/..:/opt/intel/oneapi/pti/latest/lib/cmake/pti:/opt/intel/oneapi/mkl/latest/lib/cmake:/opt/intel/oneapi/dpl/latest/lib/cmake/oneDPL:/opt/intel/oneapi/compiler/latest:/opt/intel/oneapi/ccl/latest/lib/cmake/oneCCL \
    CMPLR_ROOT=/opt/intel/oneapi/compiler/latest \
    CPATH=/opt/intel/oneapi/umf/latest/include:/opt/intel/oneapi/libfabric/latest/include:/opt/intel/oneapi/ccl/latest/include \
    CPLUS_INCLUDE_PATH=/opt/intel/oneapi/umf/latest/include:/opt/intel/oneapi/tcm/latest/env/../include:/opt/intel/oneapi/tbb/latest/env/../include:/opt/intel/oneapi/pti/latest/include:/opt/intel/oneapi/mkl/latest/include:/opt/intel/oneapi/dpl/latest/include \
    C_INCLUDE_PATH=/opt/intel/oneapi/umf/latest/include:/opt/intel/oneapi/tcm/latest/env/../include:/opt/intel/oneapi/tbb/latest/env/../include:/opt/intel/oneapi/pti/latest/include:/opt/intel/oneapi/mkl/latest/include \
    DIAGUTIL_PATH=/opt/intel/oneapi/compiler/latest/etc/compiler/sys_check/sys_check.sh \
    DPLROOT=/opt/intel/oneapi/dpl/latest \
    DPL_ROOT=/opt/intel/oneapi/dpl/latest \
    FI_PROVIDER_PATH=/opt/intel/oneapi/libfabric/latest/lib/libfabric:/usr/lib64/libfabric \
    GDB_INFO=/opt/intel/oneapi/debugger/latest/share/info/ \
    INFOPATH=/opt/intel/oneapi/debugger/latest/share/info \
    INTEL_PYTHONHOME=/opt/intel/oneapi/debugger/latest/opt/debugger \
    LD_LIBRARY_PATH=/opt/intel/oneapi/tcm/latest/lib:/opt/intel/oneapi/umf/latest/lib:/opt/intel/oneapi/tbb/latest/env/../lib/intel64/gcc4.8:/opt/intel/oneapi/pti/latest/lib:/opt/intel/oneapi/mkl/latest/lib:/opt/intel/oneapi/libfabric/latest/lib:/opt/intel/oneapi/debugger/latest/opt/debugger/lib:/opt/intel/oneapi/compiler/latest/opt/compiler/lib:/opt/intel/oneapi/compiler/latest/lib:/opt/intel/oneapi/ccl/latest/lib/:/opt/intel/oneapi/mpi/latest/opt/mpi/libfabric/lib:/opt/intel/oneapi/ccl/latest/lib:/opt/intel/oneapi/tbb/latest/lib \
    LIBFABRIC_ROOT=/opt/intel/oneapi/libfabric/latest \
    LIBRARY_PATH=/opt/intel/oneapi/tcm/latest/lib:/opt/intel/oneapi/umf/latest/lib:/opt/intel/oneapi/tbb/latest/env/../lib/intel64/gcc4.8:/opt/intel/oneapi/pti/latest/lib:/opt/intel/oneapi/mkl/latest/lib:/opt/intel/oneapi/compiler/latest/lib:/opt/intel/oneapi/ccl/latest/lib/ \
    MANPATH=/opt/intel/oneapi/libfabric/latest/share/man:/opt/intel/oneapi/debugger/latest/share/man:/opt/intel/oneapi/compiler/latest/share/man: \
    MKLROOT=/opt/intel/oneapi/mkl/latest \
    NLSPATH=/opt/intel/oneapi/compiler/latest/lib/compiler/locale/%l_%t/%N \
    OCL_ICD_FILENAMES=/opt/intel/oneapi/compiler/latest/lib/libintelocl.so \
    PATH=/opt/intel/oneapi/mkl/latest/bin:/opt/intel/oneapi/libfabric/latest/bin:/opt/intel/oneapi/debugger/latest/opt/debugger/bin:/opt/intel/oneapi/compiler/latest/bin:$PATH \
    PKG_CONFIG_PATH=/opt/intel/oneapi/tbb/latest/env/../lib/pkgconfig:/opt/intel/oneapi/mkl/latest/lib/pkgconfig:/opt/intel/oneapi/libfabric/latest/lib/pkgconfig:/opt/intel/oneapi/dpl/latest/lib/pkgconfig:/opt/intel/oneapi/compiler/latest/lib/pkgconfig:/opt/intel/oneapi/ccl/latest/lib/pkgconfig/ \
    Pti_DIR=/opt/intel/oneapi/pti/latest/lib/cmake/pti \
    SETVARS_COMPLETED=1 \
    TBBROOT=/opt/intel/oneapi/tbb/latest/env/.. \
    TCMROOT=/opt/intel/oneapi/tcm/latest/env/.. \
    TCM_ROOT=/opt/intel/oneapi/tcm/latest \
    UMF_ROOT=/opt/intel/oneapi/umf/latest
