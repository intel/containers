# Intel<sup>®</sup> XPU Manager

## Introduction

Intel<sup>®</sup> XPU Manager (XPUM) is a free and open-source tool
for monitoring and managing Intel<sup>®</sup> Data Center GPUs.

Container image includes both:

* XPU-SMI CLI tool for local GPU monitoring and management:
  https://github.com/intel/xpumanager/#readme

* XPU daemon (XPUMD) for remote GPU monitoring:
  https://github.com/intel/xpumanager/tree/main/xpumd#readme


## Running

Select which version to run:

```bash
TAG=latest
```

### CLI

Start container CLI with basic access to the GPU device information:

```bash
docker run -it --rm --user 0 --cap-drop ALL --device /dev/dri docker.io/intel/xpumanager:$TAG bash
```

Or full GPU info + administration access (see [Constraints](#constraints)):

```bash
docker run -it --rm --user 0 --cap-drop ALL --cap-add PERFMON --cap-add NET_ADMIN \
  --device /dev/dri $(for dev in /dev/mei[0-9]*; do [ -e "$dev" ] && echo "--device $dev"; done) \
  --volume /sys/kernel/tracing:/sys/kernel/tracing --security-opt apparmor=unconfined --security-opt label=disable \
  docker.io/intel/xpumanager:$TAG  bash
```

Then follow normal `xpu-smi` documentation: https://intel.github.io/xpumanager/

## Daemon

Start daemon with minimal configuration and normal access rights
(first on foreground, so one sees its logs):

```bash
docker run -it --rm --name xpumd \
  --device /dev/dri --user 0 --cap-drop ALL --cap-add PERFMON \
  --publish 127.0.0.1:8080:8080 docker.io/intel/xpumanager:$TAG
```

Then query metrics from the local Prometheus exporter endpoint:

```bash
curl 127.0.0.1:8080/metrics
```

> [!NOTE]
> By default image runs XPUM daemon with only GPU metrics receiver and
> Prometheus exporter enabled, similarly to XPUM v1.x image at DockerHub.

Append `xpumd --config /etc/xpumd/config-example.yaml` to Docker
command to use XPUMD example config instead of the minimal config (and
add `print-config` argument to see the resulting config). That enables
local gRPC socket for the daemon, and one can then query GPU status
(from within the already running `xpumd` container) using:

```bash
docker exec -it xpumd xpuinfo-cli
```

Alternatively, one can provide configuration from the current host
directory with `-v $PWD/conf.yaml:/conf.yaml ... xpumd --config
/conf.yaml`.  Example config from corresponding XPUMD release can be
used as a template for that, for example:
https://github.com/intel/xpumanager/blob/v2.4.0/xpumd/config-example.yaml

> [!NOTE]
> Container may require additional `--security-opt label=disable`
> Docker option on SELinux enabled hosts, before it can access host
> volume files.

XPUMD configuration options can also be overridden from the command line.
For example, to specify that (only) host 192.168.101.118 can connect to
its Prometheus endpoint, use
`xpumd ... --set exporters.prometheus.endpoint=192.168.101.118:8080`.

To secure the connection, see upstream OpenTelemetry collector documentation:

* [Prometheus exporter](https://github.com/open-telemetry/opentelemetry-collector-contrib/tree/main/exporter/prometheusexporter#readme)
* [Security best practices](https://opentelemetry.io/docs/security/config-best-practices/)

## Constraints

What operations and metrics are supported for a given device, depends
on the underlying host Intel<sup>®</sup> GPU hardware, firmware, host
kernel and its GPU driver, the user-space Level-Zero driver (included
on this image through the `compute-runtime` base image) and their
versions. See:

* [Driver release notes](https://github.com/intel/compute-runtime/releases)
* [Supported hardware](https://dgpu-docs.intel.com/overview/hardware-table.html)

That set is further constrained by the host kernel, depending on the
privileges and device files specified for the container:

* Writable GPU device files (with default container capabilities dropped):
  - Docker base options: `--device /dev/dri --cap-drop ALL`
  - Needed for all metrics
* User or group that can write to GPU device files:
  - Docker options: `--user 65534:$(awk -F: '/render/{print $3}' /etc/group)`
  - Adds metrics: power, frequency, memory usage
* User `0`:
  - Docker options: `--user 0`
  - Adds metrics: temperature, memory + PCIe bandwidth
    - Some setups may require user `0` also for power metrics
* `PERFMON` (or `SYS_ADMIN`) capability:
  - Docker options: `--cap-add PERFMON`
  - Adds PMU metrics: GPU engine utilization
* `NET_ADMIN` capability:
  - Docker options: `--cap-add NET_ADMIN`
  - Adds DRM netlink access: RAS metrics / events
  - Without it, event listening fails and all events are lost
* Writable host tracefs, without AppArmor / SELinux confinement:
  - Docker options: `--user 0 --volume /sys/kernel/tracing:/sys/kernel/tracing
    --security-opt apparmor=unconfined --security-opt label=disable`
  - Adds GPU info logs (CPER records), when enabled in the
    [`intel_xpu` receiver config](https://github.com/intel/xpumanager/blob/v2.4.0/xpumd/receiver/intelxpu/README.md#gpu-info-logs)
  - The default AppArmor profile and SELinux label deny the tracefs writes
  - Requires also `NET_ADMIN`, for listening to the info log events
* Writable MEI device files:
  - Docker options: `--user 0 $(for dev in /dev/mei[0-9]*; do [ -e "$dev" ] && echo "--device $dev"; done)`
  - Required for information and access for some firmware types

Older systems may require wider `SYS_ADMIN` capability instead of `PERFMON`.
If engine utilization information is missing, use `SYS_ADMIN` instead.

Container can also be tested / debugged with unconstrained privileges,
but that should not be used[^1] in production:

```bash
sudo docker run -it --rm --user 0 --privileged intel/xpumanager:latest ...
```

[^1]: https://docs.docker.com/reference/cli/docker/container/run/#privileged

## Debugging

Information useful both for verifying SW features support and for potential bug reports.

### Inside container CLI

Host OS & kernel and GPU device info:

```bash
uname -a
lspci -vnn -d :*:0300
```

Version of XPU-SMI:

```bash
dpkg -l xpu-smi
```

And its dependencies:

```bash
ldd /usr/bin/xpu-smi
```

Component versions for the Level-Zero GPU driver stack (used by both XPU-SMI & XPUMD):

```bash
apt list --installed '*intel*'
```

Check which OS calls fail for given container use-case, e.g. GPU discovery

```bash
strace -f xpu-smi discovery
```

### On the host

List XPUMD version & build tags, its Go dependencies & their hashes
(by exporting container binary to be accessible by the host Go):

```bash
sudo apt install go
docker create --name temp-container docker.io/intel/xpumanager:$TAG
docker cp temp-container:/usr/local/bin/xpumd xpumd && docker rm temp-container
go version -m xpumd && rm xpumd
```

## Limitations

GPU recovery workflows may require restarting the container before their impact is visible.

(Container gets just a copy of the host GPU device files, but host kernel may recreate them.)

## License Agreement

By downloading and using these container images and the included software, you agree to the terms and conditions of
the [software license agreements](https://github.com/intel/containers/tree/main/LICENSE).

In accordance with the terms and conditions of these licenses, particularly those requiring source code availability (such as GPL),
the source code for all such open-source components included in these container images can be obtained from [here](https://iotdk.intel.com/container-sources).

## Notes

All Ubuntu container images are intended for demo purposes only and not intended for production use. To receive expanded
security maintenance from Canonical on the Ubuntu base layer, you may follow the [how-to guide to enable Ubuntu Pro in a
Dockerfile](https://documentation.ubuntu.com/pro-client/en/docs/howtoguides/enable_in_dockerfile/) which will require the image to be rebuilt.


---

Intel and the Intel logo are trademarks of Intel Corporation or its subsidiaries.<br>
OpenCL and the OpenCL logo are trademarks of Apple Inc. used by permission by Khronos.<br>
Other names and brands may be claimed as the property of others.<br>