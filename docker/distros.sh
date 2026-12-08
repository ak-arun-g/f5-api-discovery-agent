#!/usr/bin/env bash
# docker/distros.sh — single source of truth for supported target distributions.
# Sourced by build-rpm-offline.sh and test-rpm-install.sh.
#
#   DISTRO   BASE_IMAGE (build + test)       FLB_REPO_PATH (packages.fluentbit.io)   PKG_DIST
SUPPORTED_DISTROS="rocky9 rocky8 alma9 alma8 centos9 al2023 al2"

# BASE_IMAGE, FLB_REPO_PATH and PKG_DIST are consumed by the scripts that source this file.
# shellcheck disable=SC2034
distro_lookup() {
    case "$1" in
        rocky9)  BASE_IMAGE="rockylinux:9";                 FLB_REPO_PATH="rockylinux/9";     PKG_DIST=".el9" ;;
        rocky8)  BASE_IMAGE="rockylinux:8";                 FLB_REPO_PATH="rockylinux/8";     PKG_DIST=".el8" ;;
        alma9)   BASE_IMAGE="almalinux:9";                  FLB_REPO_PATH="almalinux/9";      PKG_DIST=".el9" ;;
        alma8)   BASE_IMAGE="almalinux:8";                  FLB_REPO_PATH="almalinux/8";      PKG_DIST=".el8" ;;
        centos9) BASE_IMAGE="quay.io/centos/centos:stream9"; FLB_REPO_PATH="centos/9";        PKG_DIST=".el9" ;;
        al2023)  BASE_IMAGE="amazonlinux:2023";             FLB_REPO_PATH="amazonlinux/2023"; PKG_DIST=".amzn2023" ;;
        al2)     BASE_IMAGE="amazonlinux:2";                FLB_REPO_PATH="amazonlinux/2";    PKG_DIST=".amzn2" ;;
        *) echo "Unsupported DISTRO='$1' (supported: ${SUPPORTED_DISTROS})" >&2; return 1 ;;
    esac
}
