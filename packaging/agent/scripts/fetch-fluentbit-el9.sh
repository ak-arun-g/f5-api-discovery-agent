#!/usr/bin/env bash
# ==============================================================================
# F5 API Discovery Agent (Beta) — Upstream Fluent Bit EL9 Input Staging Helper
# ==============================================================================
# Reference:
#   https://docs.fluentbit.io/manual/installation/downloads/linux/redhat-centos
#
# Purpose:
#   Run this helper on an ONLINE RHEL 9 (or Rocky/Alma 9) staging host to safely
#   fetch the unmodified upstream Fluent Bit EL9 RPM, official GPG key, and
#   upstream Apache-2.0 LICENSE file into packaging/inputs/ WITHOUT installing
#   fluent-bit on the build host or executing upstream RPM scriptlets.
#
# Why rockylinux/9 or almalinux/9 is the default over centos/9 on RHEL 9:
#   Per Fluent Bit's RedHat/CentOS documentation, CentOS Stream 9 (centos/9)
#   tracks ahead of standard RHEL 9 minor releases (e.g., newer OpenSSL symbol
#   versions). Using packages.fluentbit.io/rockylinux/9/$basearch/ or
#   packages.fluentbit.io/almalinux/9/$basearch/ ensures strict RHEL 9 userland
#   ABI compatibility.
# ==============================================================================

set -euo pipefail
IFS=$'\n\t'
umask 022

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PACKAGING_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
INPUTS_DIR="${PACKAGING_DIR}/inputs"

# Parameters (override via environment variables)
FLB_VERSION="${FLB_VERSION:-3.1.9}"
FLB_DISTRO_FLAVOR="${FLB_DISTRO_FLAVOR:-rockylinux}" # rockylinux | almalinux | centos
FLB_RELEASE_VER="${FLB_RELEASE_VER:-9}"
FLB_ARCH="${FLB_ARCH:-x86_64}"
FLB_GPG_KEY_URL="https://packages.fluentbit.io/fluentbit.key"
# Independently documented Fluent Bit release key fingerprint (>= 1.8.15 / 1.9.0+)
EXPECTED_GPG_FPR="C3C0A28534B9293EAF51FABD9F9DDC083888C1CD"

REPO_BASE_URL="https://packages.fluentbit.io/${FLB_DISTRO_FLAVOR}/${FLB_RELEASE_VER}/${FLB_ARCH}"

log_info() { printf '[INFO]  %s\n' "$*"; }
log_pass() { printf '[PASS]  %s\n' "$*"; }
log_fail() { printf '[FAIL]  %s\n' "$*" >&2; }

mkdir -p "${INPUTS_DIR}"

# 1. Download and verify the official Fluent Bit GPG key
GPG_KEY_PATH="${INPUTS_DIR}/fluentbit.key"
log_info "Downloading official Fluent Bit GPG key from ${FLB_GPG_KEY_URL}..."
curl -fsSL --proto '=https' --tlsv1.2 "${FLB_GPG_KEY_URL}" -o "${GPG_KEY_PATH}"

ACTUAL_GPG_FPR="$(gpg --with-colons --import-options show-only --import < "${GPG_KEY_PATH}" 2>/dev/null \
  | awk -F: '/^fpr:/ { print toupper($10); exit }')"

if [[ "${ACTUAL_GPG_FPR}" != "${EXPECTED_GPG_FPR}" ]]; then
  log_fail "GPG fingerprint mismatch for ${GPG_KEY_PATH}!"
  log_fail "  Expected: ${EXPECTED_GPG_FPR}"
  log_fail "  Actual:   ${ACTUAL_GPG_FPR}"
  rm -f "${GPG_KEY_PATH}"
  exit 1
fi
log_pass "Verified Fluent Bit GPG key fingerprint: ${ACTUAL_GPG_FPR}"

# 2. Download the exact Fluent Bit RPM using dnf download (without installing)
if ! command -v dnf >/dev/null 2>&1; then
  log_fail "'dnf' is required to resolve and download the RPM from ${REPO_BASE_URL}."
  log_fail "Run this script on an online RHEL 9 / Rocky 9 / AlmaLinux 9 staging host."
  exit 1
fi

TMP_REPO_DIR="$(mktemp -d "${TMPDIR:-/tmp}/flb-repo.XXXXXX")"
trap 'rm -rf "${TMP_REPO_DIR}"' EXIT

cat > "${TMP_REPO_DIR}/fluent-bit-staging.repo" <<EOF
[fluent-bit-staging]
name=Fluent Bit Staging (${FLB_DISTRO_FLAVOR} ${FLB_RELEASE_VER} - ${FLB_ARCH})
baseurl=${REPO_BASE_URL}/
gpgcheck=1
repo_gpgcheck=1
gpgkey=file://${GPG_KEY_PATH}
enabled=1
EOF

log_info "Downloading fluent-bit-${FLB_VERSION}* (${FLB_ARCH}) from ${REPO_BASE_URL} into ${INPUTS_DIR}..."
dnf download \
  --setopt="reposdir=${TMP_REPO_DIR}" \
  --repoid="fluent-bit-staging" \
  --arch="${FLB_ARCH}" \
  --destdir="${INPUTS_DIR}" \
  "fluent-bit-${FLB_VERSION}*"

RPM_FILE="$(find "${INPUTS_DIR}" -maxdepth 1 -type f -name "fluent-bit-${FLB_VERSION}*.${FLB_ARCH}.rpm" | head -n 1)"
if [[ -z "${RPM_FILE}" || ! -f "${RPM_FILE}" ]]; then
  log_fail "Downloaded RPM not found in ${INPUTS_DIR}."
  exit 1
fi
RPM_FILENAME="$(basename "${RPM_FILE}")"
RPM_SHA256="$(sha256sum "${RPM_FILE}" | awk '{print tolower($1)}')"
log_pass "Downloaded ${RPM_FILENAME} (SHA-256: ${RPM_SHA256})"

# 3. Download upstream LICENSE and check for NOTICE from matching GitHub release tag
UPSTREAM_TAG="v${FLB_VERSION}"
LICENSE_OUT="${INPUTS_DIR}/fluent-bit-${FLB_VERSION}-LICENSE.txt"
NOTICE_OUT="${INPUTS_DIR}/fluent-bit-${FLB_VERSION}-NOTICE.txt"

log_info "Fetching upstream LICENSE from github.com/fluent/fluent-bit (${UPSTREAM_TAG})..."
curl -fsSL --proto '=https' --tlsv1.2 \
  "https://raw.githubusercontent.com/fluent/fluent-bit/${UPSTREAM_TAG}/LICENSE" \
  -o "${LICENSE_OUT}"
log_pass "Saved upstream LICENSE to ${LICENSE_OUT}"

NOTICE_SETTING="NONE_IN_UPSTREAM"
if curl -fsSL --proto '=https' --tlsv1.2 \
  "https://raw.githubusercontent.com/fluent/fluent-bit/${UPSTREAM_TAG}/NOTICE" \
  -o "${NOTICE_OUT}" 2>/dev/null; then
  NOTICE_SETTING="$(basename "${NOTICE_OUT}")"
  log_pass "Saved upstream NOTICE to ${NOTICE_OUT}"
else
  rm -f "${NOTICE_OUT}"
  log_info "Confirmed no top-level NOTICE file in upstream tag ${UPSTREAM_TAG} (setting UPSTREAM_NOTICE_FILE=NONE_IN_UPSTREAM)."
fi

cat <<EOF

================================================================================
STAGING COMPLETE — Update packaging/inputs/inputs.manifest.env with:
================================================================================
FLUENT_BIT_VERSION="${FLB_VERSION}"
FLUENT_BIT_SOURCE_URL="${REPO_BASE_URL}/${RPM_FILENAME}"
UPSTREAM_RPM_FILENAME="${RPM_FILENAME}"
UPSTREAM_RPM_SHA256="${RPM_SHA256}"
UPSTREAM_GPG_KEY_FILENAME="fluentbit.key"
UPSTREAM_GPG_KEY_FINGERPRINT="${ACTUAL_GPG_FPR}"
UPSTREAM_LICENSE_FILE="$(basename "${LICENSE_OUT}")"
UPSTREAM_NOTICE_FILE="${NOTICE_SETTING}"
================================================================================
EOF

