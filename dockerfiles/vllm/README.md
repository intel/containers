# Optimize LLM serving with vLLM on Intel® GPUs

vLLM is a fast and easy-to-use library for LLM inference and serving. It has evolved into a community-driven project with contributions from both academia and industry. Intel, as one of the community contributors, is working actively to bring satisfying performance with vLLM on Intel® platforms, including Intel® Xeon® Scalable Processors, Intel® discrete GPUs, as well as Intel® Gaud® AI accelerators. This blog focuses on Intel® discrete GPUs at this time and brings you the necessary information to get the workloads running well on your Intel® graphics cards.

Please refer to the [guides](https://github.com/intel/containers/tree/main/dockerfiles/vllm) for detailed info of docker image versions!

## Downstream preview Dockerfiles

The following preview Dockerfiles build vLLM `0.35.0` for Ubuntu\* 26.04, Ubuntu\* 24.04, and UBI 10.2. Each is built
on the matching PyTorch\* downstream preview image (e.g. `xpu-2.16.0-omix0.6.0-ubi10-downstream_preview`), which
provides PyTorch\* `2.16.0` built from source with Intel® OMIX `0.6.0`. vllm-xpu-kernels `0.1.18` is compiled from
source against that PyTorch\* build.

* [0.35.0-torch2.16.0-omix0.6.0-ubuntu26.04-downstream_preview.dockerfile](0.35.0-torch2.16.0-omix0.6.0-ubuntu26.04-downstream_preview.dockerfile)
* [0.35.0-torch2.16.0-omix0.6.0-ubuntu24.04-downstream_preview.dockerfile](0.35.0-torch2.16.0-omix0.6.0-ubuntu24.04-downstream_preview.dockerfile)
* [0.35.0-torch2.16.0-omix0.6.0-ubi10.2-downstream_preview.dockerfile](0.35.0-torch2.16.0-omix0.6.0-ubi10.2-downstream_preview.dockerfile)

> **Important:** Intel® Xe3P GPUs require `FORCE_XE3P_KERNEL=1` in the container environment:
>
> ```bash
> docker run -e FORCE_XE3P_KERNEL=1 ... intel/vllm:0.35.0-torch2.16.0-omix0.6.0-ubi10.2-downstream_preview <model>
> ```