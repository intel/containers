# Copyright (c) 2026 Intel Corporation
# SPDX-License-Identifier: MIT

ARG INTEL_REGISTRY=intel

ARG PUBLIC_REGISTRY=library
FROM ${PUBLIC_REGISTRY}/ubuntu:26.04

# Install required packages
RUN set -xe && \
    apt-get update && \
    apt-get install -y --fix-missing --no-install-recommends \
        ca-certificates \
        gnupg \
        unzip \
        wget && \
    rm -rf /var/lib/apt/lists/*


########################################
# Install Python and create a virtual environment
########################################

RUN apt-get update && \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        python3 \
        python3-dev \
        python3-pip \
        python3-venv && \
    python3 --version && \
    rm -rf /var/lib/apt/lists/* && \
    mkdir -p /opt && \
    python3 -m venv /opt/venv

ENV PATH="/opt/venv/bin:$PATH"
RUN --mount=type=cache,target=/root/.cache/pip pip install --no-cache-dir --upgrade pip 'setuptools>=83.0.0' wheel
# A C++ compiler is required at runtime by torch.compile. Intel® OMIX images additionally need libjpeg and libpng, the runtime
# libraries behind torchvision image decoding.
RUN apt-get update && \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        g++ \
        git && \
    rm -rf /var/lib/apt/lists/*


########################################
# Install PyTorch for the CPU device backend
########################################

# DEVICE = <'cpu' or 'xpu'>
ENV DEVICE=cpu \
    TORCH_VERSION=2.16.0 \
    TORCH_AUDIO_VERSION=2.11.0 \
    TORCH_VISION_VERSION=0.29.1

# Upstream PyTorch: install the published torch/torchvision/torchaudio wheels for the cpu device backend.
# The cache mount keeps the downloaded wheels out of the image layer, so pip's own cache is left enabled.
# pillow is a torchvision dependency; it is pinned explicitly to 13.0.0 instead of the release pip would resolve.
RUN --mount=type=cache,target=/root/.cache/pip \
    pip install --index-url https://download.pytorch.org/whl/${DEVICE} \
        torch==${TORCH_VERSION} \
        torchvision==${TORCH_VISION_VERSION} \
        torchaudio==${TORCH_AUDIO_VERSION} \
        pillow==13.0.0 \
    && rm -rf /tmp/pip-*