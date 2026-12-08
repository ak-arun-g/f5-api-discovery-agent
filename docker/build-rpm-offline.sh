#!/usr/bin/env bash
# docker/build-rpm-offline.sh
# Builds the f5-api-discovery-agent RPM inside Docker and copies it to ./dist/.
#
# Environment / flags (all optional; the Makefile passes these through):
#   FLB_VERSION   Fluent Bit version to repackage      (default 5.1.5)
#   DISTRO        rocky9 rocky8 alma9 alma8 centos9 al2023 al2   (default rocky9)
#   ARCH          x86_64 | aarch64                       (default x86_64)
#   OUT_DIR       output directory                       (default <repo>/dist)
#
# Usage:
#   bash docker/build-rpm-offline.sh [--version 5.1.5] [--distro rocky9] [--arch x86_64]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
OUT_DIR="${OUT_DIR:-${REPO_ROOT}/dist}"
FLB_VERSION="${FLB_VERSION:-5.1.5}"
DISTRO="${DISTRO:-rocky9}"
ARCH="${ARCH:-x86_64}"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --version) FLB_VERSION="$2"; shift 2 ;;
        --distro)  DISTRO="$2"; shift 2 ;;
        --arch)    ARCH="$2"; shift 2 ;;
        *) echo "Usage: $0 [--version <fluent-bit>] [--distro <name>] [--arch x86_64|aarch64]" >&2; exit 1 ;;
    esac
done

case "${ARCH}" in
    x86_64)  PLATFORM=linux/amd64; TARGETARCH=amd64 ;;
    aarch64) PLATFORM=linux/arm64; TARGETARCH=arm64 ;;
    *) echo "Unsupported ARCH='${ARCH}' (x86_64|aarch64)" >&2; exit 1 ;;
esac
# shellcheck source=docker/distros.sh
source "${SCRIPT_DIR}/distros.sh"
distro_lookup "${DISTRO}"

IMAGE_TAG="f5-api-discovery-agent-builder:${FLB_VERSION}-${DISTRO}-${ARCH}"
CONTAINER_NAME="f5-rpm-extract-$$"
trap 'docker rm -f "${CONTAINER_NAME}" >/dev/null 2>&1 || true' EXIT

echo "==> Building RPM: fluent-bit ${FLB_VERSION}, ${DISTRO} (${BASE_IMAGE}), ${ARCH}"
docker build \
    --platform "${PLATFORM}" \
    --target rpm-builder \
    --build-arg "FLB_VERSION=${FLB_VERSION}" \
    --build-arg "TARGETARCH=${TARGETARCH}" \
    --build-arg "BASE_IMAGE=${BASE_IMAGE}" \
    --build-arg "FLB_REPO_PATH=${FLB_REPO_PATH}" \
    --build-arg "PKG_DIST=${PKG_DIST}" \
    --tag "${IMAGE_TAG}" \
    --file "${SCRIPT_DIR}/Dockerfile.shipper" \
    "${REPO_ROOT}"

mkdir -p "${OUT_DIR}"
docker create --name "${CONTAINER_NAME}" "${IMAGE_TAG}" /bin/true >/dev/null
docker cp "${CONTAINER_NAME}:/build/dist/." "${OUT_DIR}/"

if command -v sha256sum >/dev/null 2>&1; then SUM="sha256sum"; else SUM="shasum -a 256"; fi
( cd "${OUT_DIR}" && ${SUM} f5-api-discovery-agent.rpm > f5-api-discovery-agent.rpm.sha256 )

echo
echo "RPM(s) written to ${OUT_DIR}:"
ls -1 "${OUT_DIR}"/*.rpm
echo "Install: sudo dnf install -y ./dist/f5-api-discovery-agent.rpm"
