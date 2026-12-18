# AI Container Stack

## Introduction

This repository provides Dockerfiles and build scripts for creating container images with Intel<sup>®</sup> Graphics Compute Runtime for oneAPI Level Zero and OpenCL<sup>™</sup> Driver,
PyTorch\* (with XPU support), and Intel<sup>®</sup> Open Middleware X<sup>e</sup> (Intel<sup>®</sup> OMIX). The stack is designed for
high-performance deep learning workloads on Intel GPUs.

## Repository Structure

- `dockerfiles/`: contains folders for each image in the stack. Under each folder, you will find one or more Dockerfiles.

## About the Stack
The stack consists of the following images:
### **PyTorch\* on Intel<sup>®</sup> Hardware**
#### `dockerfiles/pytorch/`

The PyTorch\* container images are optimized for Intel<sup>®</sup> CPUs and GPUs, providing a seamless experience for developers to build and deploy AI applications.

Below is an example command that can be used to build this image:
```shell
docker build -t intel/pytorch:xpu-2.16.0-ubuntu26.04 -f dockerfiles/pytorch/xpu-2.16.0-ubuntu26.04.dockerfile .
```
### **Intel<sup>®</sup> Graphics Compute Runtime for oneAPI Level Zero and OpenCL<sup>™</sup> Driver**
#### `dockerfiles/compute-runtime/`

The Intel<sup>®</sup> Graphics Compute Runtime for oneAPI Level Zero and OpenCL<sup>™</sup> Driver is an open source project providing compute API support (Level Zero, OpenCL) for Intel graphics hardware architectures (HD Graphics, Xe).

Below is an example command that can be used to build this image:
```shell
docker build -t intel/compute-runtime:26.48.41415.14-devel-ubuntu26.04 -f dockerfiles/compute-runtime/26.48.41415.14-devel-ubuntu26.04.dockerfile .
```
### **vLLM with Intel(R) GPUs support**
#### `dockerfiles/vllm/`

vLLM is a high-throughput and memory-efficient inference and serving engine for LLMs. This configuration provides vLLM with Intel(R) GPUs support for Intel® Client GPUs and Intel® Data Center GPUs.

Below is an example command that can be used to build this image:
```shell
docker build -t intel/vllm:0.21.0-ubuntu24.04 -f dockerfiles/vllm/0.21.0-ubuntu24.04.dockerfile .
```
### **Intel<sup>®</sup> XPU Manager**
#### `dockerfiles/xpumanager/`

Intel<sup>®</sup> XPU Manager (XPUM) is a free and open-source tool for monitoring and managing Intel<sup>®</sup> Data Center GPUs.

Below is an example command that can be used to build this image:
```shell
docker build -t intel/xpumanager:v2.4.0-runtime-ubuntu24.04 -f dockerfiles/xpumanager/v2.4.0-runtime-ubuntu24.04.dockerfile .
```
### **Intel<sup>®</sup> Open Middleware X<sup>e</sup>**
#### `dockerfiles/omix/`

Intel<sup>®</sup> Open Middleware X<sup>e</sup> is a set of highly optimized deep learning frameworks and tools for Intel GPUs to accelerate AI workloads.

Below is an example command that can be used to build this image:
```shell
docker build -t intel/omix:0.6.0-devel-ubuntu26.04 -f dockerfiles/omix/0.6.0-devel-ubuntu26.04.dockerfile .
```

## Prerequisites

To utilize containers with Intel GPU driver support, the host system must meet the following requirements:

- **Operating System**: A supported Linux distribution is required. Refer to [Supported Linux Kernels](https://dgpu-docs.intel.com/driver/client/overview.html#selecting-the-right-operating-system-version) for specific version details.
- **Kernel Mode Driver (KMD)**: The system must have the appropriate KMD driver installed.

## How to provide feedback

Use [GitHub Issues](/issues) for feature requests, bug reports, and minor inquiries. For broader questions and development-related discussions, use [GitHub Discussions](/discussions).

### Security

To report a vulnerability, refer to [Intel vulnerability reporting policy](https://www.intel.com/content/www/us/en/security-center/default.html).

## Default container user

In most use-cases we expect that customers may want to install additional software on top of our containers. With this, the default user in these containers would be
root.
If your flow does not require root (e.g. git clone, build and test your application, push to your project artifactory), we recommend creating a dedicated non-root user,
setting up appropriate environment, and running the steps from that user rather than as root.

## License

This project is licensed under the terms of the MIT license. See [LICENSE](LICENSE) for more information.

## Notices and Disclaimers

© Intel Corporation. Intel, the Intel logo, and other Intel marks are trademarks of Intel Corporation or its subsidiaries.
OpenCL and the OpenCL logo are trademarks of Apple Inc. used by permission by Khronos.
Other names and brands may be claimed as the property of others.