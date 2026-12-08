# Generating RPMs for Different Versions, OS Distributions & Architectures

This guide explains how to build the `f5-api-discovery-agent` RPM from scratch and how to generate packages for different **Fluent Bit versions**, **Agent package versions**, **Linux distributions (RHEL 9, RHEL 8, Rocky, AlmaLinux, CentOS, Amazon Linux 2023)**, and **CPU architectures (`x86_64`, `aarch64`)**.

---

## 1. Install Build Prerequisites (One-Time Setup)

Run the build on a Linux host (or container) matching your target OS family. Install the required RPM build tools as root:

```bash
sudo dnf install -y \
  rpm-build \
  rpmdevtools \
  dnf-plugins-core \
  cpio \
  binutils \
  file \
  gnupg2 \
  python3 \
  openssl \
  coreutils \
  findutils \
  gawk \
  grep \
  sed \
  curl
```

> **Note:** Always run `./packaging/agent/build-rpm.sh` as a **normal (non-root) user**. The build script intentionally blocks running `rpmbuild` as `root`.

---

## 2. Standard 3-Step RPM Build Process (Default: RHEL 9 `x86_64`)

### Step 1: Download the Upstream Fluent Bit RPM & GPG Key
Run [packaging/agent/scripts/fetch-fluentbit-el9.sh](../../packaging/agent/agent/scripts/fetch-fluentbit-el9.sh) to download the official Fluent Bit RPM, GPG key (`https://packages.fluentbit.io/fluentbit.key`), and upstream `LICENSE` into `packaging/agent/inputs/`:

```bash
FLB_VERSION=3.1.9 ./packaging/agent/scripts/fetch-fluentbit-el9.sh
```

At the end of the download, the script prints the exact values for [packaging/agent/inputs/inputs.manifest.env](../../packaging/agent/agent/inputs/inputs.manifest.env):

```ini
FLUENT_BIT_VERSION="3.1.9"
FLUENT_BIT_SOURCE_URL="https://packages.fluentbit.io/rockylinux/9/x86_64/fluent-bit-3.1.9-1.x86_64.rpm"
UPSTREAM_RPM_FILENAME="fluent-bit-3.1.9-1.x86_64.rpm"
UPSTREAM_RPM_SHA256="<64-char-sha256-printed-by-script>"
UPSTREAM_GPG_KEY_FILENAME="fluentbit.key"
UPSTREAM_GPG_KEY_FINGERPRINT="C3C0A28534B9293EAF51FABD9F9DDC083888C1CD"
UPSTREAM_LICENSE_FILE="fluent-bit-3.1.9-LICENSE.txt"
UPSTREAM_NOTICE_FILE="NONE_IN_UPSTREAM"
```

### Step 2: Update `packaging/agent/inputs/inputs.manifest.env`
Paste those printed lines into [packaging/agent/inputs/inputs.manifest.env](../../packaging/agent/agent/inputs/inputs.manifest.env).

### Step 3: Build & Verify the RPM
```bash
./packaging/agent/build-rpm.sh
```

Your generated RPMs and SHA-256 checksums will be placed in `dist/`:
- `dist/f5-api-discovery-agent-0.1.0-0.1.beta1.el9.x86_64.rpm` (and `.sha256`)
- `dist/f5-api-discovery-agent.rpm` (and `.sha256`)
- `dist/SHA256SUMS`

---

## 3. Building for Different Fluent Bit Versions

To bundle a different upstream Fluent Bit version (for example, `3.1.10`, `3.2.2`, or `4.0.0`):

1. Fetch the desired Fluent Bit version:
   ```bash
   FLB_VERSION=3.2.2 ./packaging/agent/scripts/fetch-fluentbit-el9.sh
   ```
2. Update `FLUENT_BIT_VERSION`, `FLUENT_BIT_SOURCE_URL`, `UPSTREAM_RPM_FILENAME`, `UPSTREAM_RPM_SHA256`, and `UPSTREAM_LICENSE_FILE` in [packaging/agent/inputs/inputs.manifest.env](../../packaging/agent/agent/inputs/inputs.manifest.env) with the output from the script.
3. Run the build:
   ```bash
   ./packaging/agent/build-rpm.sh
   ```

---

## 4. Building for Different Agent Package Versions & Releases

The RPM version and release are controlled by `PACKAGE_VERSION` and `PACKAGE_RELEASE_BASE` in [packaging/agent/inputs/inputs.manifest.env](../../packaging/agent/agent/inputs/inputs.manifest.env).

You can either edit [packaging/agent/inputs/inputs.manifest.env](../../packaging/agent/agent/inputs/inputs.manifest.env) or pass them on the command line when running `build-rpm.sh`:

### Example A: Build Beta 2 (`0.1.0-0.2.beta2.el9`)
```bash
PACKAGE_VERSION=0.1.0 PACKAGE_RELEASE_BASE=0.2.beta2 ./packaging/agent/build-rpm.sh
# Output: dist/f5-api-discovery-agent-0.1.0-0.2.beta2.el9.x86_64.rpm
```

### Example B: Build GA Release `1.0.0-1.el9`
```bash
PACKAGE_VERSION=1.0.0 PACKAGE_RELEASE_BASE=1 ./packaging/agent/build-rpm.sh
# Output: dist/f5-api-discovery-agent-1.0.0-1.el9.x86_64.rpm
```

---

## 5. Building for Different Operating Systems (RHEL 9, RHEL 8, AlmaLinux, Rocky, CentOS, Amazon Linux)

Fluent Bit publishes OS-specific RPM repositories at `https://packages.fluentbit.io/<FLB_DISTRO_FLAVOR>/<FLB_RELEASE_VER>/<FLB_ARCH>/`.

> **Important Note on Shared Library Dependencies:** Because `AutoReqProv: yes` inspects the binary's `DT_NEEDED` libraries (`libssl.so.3` on EL9 vs. `libssl.so.1.1` on EL8), always fetch the upstream RPM matching your target OS major version and run `build-rpm.sh` on a matching OS host or container.

### Supported OS Target Matrix

| Target Operating System | `FLB_DISTRO_FLAVOR` | `FLB_RELEASE_VER` | `TARGET_DIST` | Upstream Repo URL |
| :--- | :--- | :--- | :--- | :--- |
| **RHEL 9 / Rocky 9** *(Recommended for RHEL 9)* | `rockylinux` | `9` | `.el9` | `https://packages.fluentbit.io/rockylinux/9/<arch>/` |
| **RHEL 9 / AlmaLinux 9** | `almalinux` | `9` | `.el9` | `https://packages.fluentbit.io/almalinux/9/<arch>/` |
| **CentOS Stream 9** | `centos` | `9` | `.el9` | `https://packages.fluentbit.io/centos/9/<arch>/` |
| **RHEL 8 / Rocky 8 / AlmaLinux 8 / CentOS 8** | `centos` | `8` | `.el8` | `https://packages.fluentbit.io/centos/8/<arch>/` |
| **Amazon Linux 2023** | `amazonlinux` | `2023` | `.amzn2023` | `https://packages.fluentbit.io/amazonlinux/2023/<arch>/` |
| **Amazon Linux 2** | `amazonlinux` | `2` | `.amzn2` | `https://packages.fluentbit.io/amazonlinux/2/<arch>/` |

### Example 1: Generate RPM for RHEL 8 / Rocky 8 / AlmaLinux 8 (`.el8`)
Run on an EL8 build machine:
```bash
# 1. Stage the EL8 Fluent Bit RPM
FLB_VERSION=3.1.9 \
FLB_DISTRO_FLAVOR=centos \
FLB_RELEASE_VER=8 \
FLB_ARCH=x86_64 \
./packaging/agent/scripts/fetch-fluentbit-el9.sh

# 2. Update packaging/inputs/inputs.manifest.env with the printed SHA-256 and filenames, then build with TARGET_DIST=.el8:
TARGET_DIST=.el8 ./packaging/agent/build-rpm.sh
# Output: dist/f5-api-discovery-agent-0.1.0-0.1.beta1.el8.x86_64.rpm
```

### Example 2: Generate RPM for Amazon Linux 2023 (`.amzn2023`)
Run on an Amazon Linux 2023 build machine:
```bash
# 1. Stage the Amazon Linux 2023 Fluent Bit RPM
FLB_VERSION=3.1.9 \
FLB_DISTRO_FLAVOR=amazonlinux \
FLB_RELEASE_VER=2023 \
FLB_ARCH=x86_64 \
./packaging/agent/scripts/fetch-fluentbit-el9.sh

# 2. Update packaging/inputs/inputs.manifest.env with the printed values, then build:
TARGET_DIST=.amzn2023 ./packaging/agent/build-rpm.sh
# Output: dist/f5-api-discovery-agent-0.1.0-0.1.beta1.amzn2023.x86_64.rpm
```

---

## 6. Building for Different CPU Architectures (`x86_64` vs. `aarch64`)

Both `x86_64` (Intel/AMD 64-bit) and `aarch64` (ARM64 / AWS Graviton) are supported by [verify-inputs.sh](../../packaging/agent/agent/scripts/verify-inputs.sh) and [build-rpm.sh](../../packaging/agent/agent/build-rpm.sh).

### Build for `aarch64` (ARM64) on an ARM64 RHEL 9 Host
```bash
# 1. Fetch the aarch64 upstream Fluent Bit RPM
FLB_VERSION=3.1.9 \
FLB_DISTRO_FLAVOR=rockylinux \
FLB_RELEASE_VER=9 \
FLB_ARCH=aarch64 \
./packaging/agent/scripts/fetch-fluentbit-el9.sh

# 2. Update packaging/inputs/inputs.manifest.env with the printed values and set TARGET_ARCH="aarch64"
TARGET_ARCH=aarch64 ./packaging/agent/build-rpm.sh
# Output: dist/f5-api-discovery-agent-0.1.0-0.1.beta1.el9.aarch64.rpm
```

---

## 7. Building with Changes to Configuration or Service Files

Whenever you modify any file under `packaging/agent/SOURCES/`:
- [packaging/agent/SOURCES/agent.conf.example](../../packaging/agent/agent/SOURCES/agent.conf.example) — Default agent pipeline config
- [packaging/agent/SOURCES/agent.env.example](../../packaging/agent/agent/SOURCES/agent.env.example) — Default environment variable template
- [packaging/agent/SOURCES/parsers.conf](../../packaging/agent/agent/SOURCES/parsers.conf) — JSON parser rules
- [packaging/agent/SOURCES/f5-api-discovery-agent.service](../../packaging/agent/agent/SOURCES/f5-api-discovery-agent.service) — Systemd service definition
- [packaging/agent/SOURCES/logrotate-f5-api-discovery-agent.conf.example](../../packaging/agent/agent/SOURCES/logrotate-f5-api-discovery-agent.conf.example) — Logrotate template

Run the static validator first to ensure no security invariants were broken, then rebuild the RPM:

```bash
# 1. Check configuration and systemd security rules
./packaging/agent/scripts/verify-inputs.sh --static-only

# 2. Rebuild the RPM with your changes (bump PACKAGE_RELEASE_BASE so dnf recognizes the upgrade)
PACKAGE_RELEASE_BASE=0.2.beta1 ./packaging/agent/build-rpm.sh
```

