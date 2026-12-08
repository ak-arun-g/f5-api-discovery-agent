#!/usr/bin/env bash
# ==============================================================================
# packaging/build-rpm.sh
# Reproducible, unprivileged RPM build orchestrator for:
#   f5-api-discovery-agent-<version>-<release><dist>.<arch>.rpm
#   dist/f5-api-discovery-agent.rpm
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
INPUTS_DIR="${SCRIPT_DIR}/inputs"
SOURCES_DIR="${SCRIPT_DIR}/SOURCES"
SPECS_DIR="${SCRIPT_DIR}/SPECS"
MANIFEST_FILE="${INPUTS_DIR}/inputs.manifest.env"
DIST_DIR="${DIST_DIR:-$(cd "${SCRIPT_DIR}/../.." && pwd)/dist}"

log_info()  { printf '[BUILD] %s\n' "$*"; }
log_ok()    { printf '[PASS]  %s\n' "$*"; }
log_error() { printf '[ERROR] %s\n' "$*" >&2; }

compute_sha256() {
    local target_file="$1"
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "${target_file}" | awk '{print $1}'
    else
        shasum -a 256 "${target_file}" | awk '{print $1}'
    fi
}

# 1. Enforce unprivileged build execution
if [ "$(id -u)" -eq 0 ]; then
    log_error "Refusing to run rpmbuild as root. Build as an unprivileged user."
    exit 1
fi

# 2. Check required build host tools
for tool in rpmbuild rpm rpm2cpio cpio tar gzip file readelf awk sed; do
    if ! command -v "${tool}" >/dev/null 2>&1; then
        log_error "Required RPM build tool '${tool}' is missing."
        log_error "Install prerequisites as administrator: sudo dnf install -y rpm-build rpmdevtools cpio binutils file gnupg2 coreutils"
        exit 1
    fi
done

if [ ! -f "${MANIFEST_FILE}" ]; then
    log_error "Missing input manifest: ${MANIFEST_FILE}"
    exit 1
fi

# shellcheck disable=SC1090
source "${MANIFEST_FILE}"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/f5-agent-build.XXXXXX")"
cleanup() {
    rm -rf "${WORK_DIR}"
}
trap cleanup EXIT

EXTRACT_DIR="${WORK_DIR}/upstream-extracted"

# 3. Run input verification and safe extraction
log_info "Verifying inputs and safely extracting upstream Fluent Bit RPM..."
"${SCRIPT_DIR}/scripts/verify-inputs.sh" --extract-to "${EXTRACT_DIR}"

# Locate extracted Fluent Bit binary
FLB_BIN=""
for candidate in \
    "${EXTRACT_DIR}/opt/fluent-bit/bin/fluent-bit" \
    "${EXTRACT_DIR}/usr/bin/fluent-bit"; do
    if [ -f "${candidate}" ]; then
        FLB_BIN="${candidate}"
        break
    fi
done

if [ -z "${FLB_BIN}" ]; then
    log_error "Fluent Bit binary not found in extracted payload."
    exit 1
fi

ORIG_BIN_SHA256="$(compute_sha256 "${FLB_BIN}")"
log_info "Original upstream Fluent Bit binary SHA-256: ${ORIG_BIN_SHA256}"

# 4. Assemble clean payload staging tree (excluding upstream configs, systemd units, scriptlets)
STAGE_NAME="${PACKAGE_NAME}-${PACKAGE_VERSION}-payload"
STAGE_ROOT="${WORK_DIR}/${STAGE_NAME}"
mkdir -p \
    "${STAGE_ROOT}/payload/bin" \
    "${STAGE_ROOT}/payload/lib" \
    "${STAGE_ROOT}/configs" \
    "${STAGE_ROOT}/systemd" \
    "${STAGE_ROOT}/docs"

# Copy binary unchanged
cp -p "${FLB_BIN}" "${STAGE_ROOT}/payload/bin/f5-api-discovery-agent"
chmod 0755 "${STAGE_ROOT}/payload/bin/f5-api-discovery-agent"
printf '%s  f5-api-discovery-agent\n' "${ORIG_BIN_SHA256}" > "${STAGE_ROOT}/payload/ORIG_BINARY.sha256"

# Preserve upstream plugins / shared libraries if present (never copy upstream .service or /etc/fluent-bit/*.conf)
for lib_candidate in \
    "${EXTRACT_DIR}/opt/fluent-bit/lib" \
    "${EXTRACT_DIR}/usr/lib64/fluent-bit" \
    "${EXTRACT_DIR}/usr/lib/fluent-bit"; do
    if [ -d "${lib_candidate}" ] && [ -n "$(ls -A "${lib_candidate}" 2>/dev/null)" ]; then
        cp -a "${lib_candidate}/." "${STAGE_ROOT}/payload/lib/"
    fi
done

# Copy hardened configs and systemd unit
cp -p "${SOURCES_DIR}/agent.conf.example" "${STAGE_ROOT}/configs/agent.conf.example"
cp -p "${SOURCES_DIR}/agent.env.example" "${STAGE_ROOT}/configs/agent.env.example"
cp -p "${SOURCES_DIR}/parsers.conf" "${STAGE_ROOT}/configs/parsers.conf"
cp -p "${SOURCES_DIR}/logrotate-f5-api-discovery-agent.conf.example" \
    "${STAGE_ROOT}/configs/logrotate-f5-api-discovery-agent.conf.example"
cp -p "${SOURCES_DIR}/f5-api-discovery-entrypoint" \
    "${STAGE_ROOT}/configs/f5-api-discovery-entrypoint"
cp -p "${SOURCES_DIR}/f5-api-discovery-agent.service" \
    "${STAGE_ROOT}/systemd/f5-api-discovery-agent.service"

# Prepare license and notice documents with verified provenance metadata
cp -p "${SOURCES_DIR}/LICENSE-APACHE-2.0.txt" "${STAGE_ROOT}/docs/LICENSE-APACHE-2.0.txt"
cp -p "${SOURCES_DIR}/README.md" "${STAGE_ROOT}/docs/README.md"
cp -p "${INPUTS_DIR}/${UPSTREAM_LICENSE_FILE}" "${STAGE_ROOT}/docs/UPSTREAM_LICENSE.txt"

if [ "${UPSTREAM_NOTICE_FILE}" = "NONE_IN_UPSTREAM" ]; then
    UPSTREAM_NOTICE_STATUS="Inspected upstream release ${FLUENT_BIT_VERSION} (${UPSTREAM_RPM_FILENAME}, SHA-256: ${UPSTREAM_RPM_SHA256}); no upstream NOTICE file was present in the upstream distribution."
else
    if [ ! -s "${INPUTS_DIR}/${UPSTREAM_NOTICE_FILE}" ]; then
        log_error "UPSTREAM_NOTICE_FILE='${UPSTREAM_NOTICE_FILE}' does not exist or is empty in ${INPUTS_DIR}."
        exit 1
    fi
    cp -p "${INPUTS_DIR}/${UPSTREAM_NOTICE_FILE}" "${STAGE_ROOT}/docs/UPSTREAM_NOTICE.txt"
    UPSTREAM_NOTICE_STATUS="Included verbatim from upstream release ${FLUENT_BIT_VERSION} at UPSTREAM_NOTICE.txt."
fi

cat > "${STAGE_ROOT}/docs/UPSTREAM_NOTICE_STATUS.txt" <<EOF
Upstream Component: Fluent Bit ${FLUENT_BIT_VERSION}
Upstream Artifact:  ${UPSTREAM_RPM_FILENAME}
Upstream SHA-256:   ${UPSTREAM_RPM_SHA256}
Upstream Binary:    ${ORIG_BIN_SHA256}
NOTICE Status:      ${UPSTREAM_NOTICE_STATUS}
EOF

sed \
    -e "s|__FLUENT_BIT_VERSION__|${FLUENT_BIT_VERSION}|g" \
    -e "s|__FLUENT_BIT_SOURCE_URL__|${FLUENT_BIT_SOURCE_URL}|g" \
    -e "s|__UPSTREAM_RPM_SHA256__|${UPSTREAM_RPM_SHA256}|g" \
    -e "s|__UPSTREAM_NOTICE_STATUS__|${UPSTREAM_NOTICE_STATUS}|g" \
    "${SOURCES_DIR}/THIRD_PARTY_NOTICES.txt" > "${STAGE_ROOT}/docs/THIRD_PARTY_NOTICES.txt"

sed \
    -e "s|__PACKAGE_VERSION__|${PACKAGE_VERSION}|g" \
    -e "s|__PACKAGE_RELEASE__|${PACKAGE_RELEASE_BASE}${TARGET_DIST}|g" \
    -e "s|__TARGET_ARCH__|${TARGET_ARCH}|g" \
    -e "s|__FLUENT_BIT_VERSION__|${FLUENT_BIT_VERSION}|g" \
    -e "s|__FLUENT_BIT_SOURCE_URL__|${FLUENT_BIT_SOURCE_URL}|g" \
    -e "s|__UPSTREAM_RPM_FILENAME__|${UPSTREAM_RPM_FILENAME}|g" \
    -e "s|__UPSTREAM_RPM_SHA256__|${UPSTREAM_RPM_SHA256}|g" \
    -e "s|__FLUENT_BIT_BIN_SHA256__|${ORIG_BIN_SHA256}|g" \
    "${SOURCES_DIR}/components.json" > "${STAGE_ROOT}/docs/components.json"

# 5. Create isolated rpmbuild topdir and build binary RPM
RPM_TOPDIR="${WORK_DIR}/rpmbuild"
mkdir -p "${RPM_TOPDIR}"/{BUILD,BUILDROOT,RPMS,SOURCES,SPECS,SRPMS}

(
    cd "${WORK_DIR}"
    tar -czf "${RPM_TOPDIR}/SOURCES/${STAGE_NAME}.tar.gz" "${STAGE_NAME}"
)
cp -p "${SPECS_DIR}/f5-api-discovery-agent.spec" "${RPM_TOPDIR}/SPECS/f5-api-discovery-agent.spec"

log_info "Executing rpmbuild for ${PACKAGE_NAME}-${PACKAGE_VERSION}-${PACKAGE_RELEASE_BASE}${TARGET_DIST}.${TARGET_ARCH}..."
rpmbuild -bb \
    --define "_topdir ${RPM_TOPDIR}" \
    --define "_pkg_version ${PACKAGE_VERSION}" \
    --define "_pkg_release ${PACKAGE_RELEASE_BASE}" \
    --define "dist ${TARGET_DIST}" \
    --target "${TARGET_ARCH}" \
    "${RPM_TOPDIR}/SPECS/f5-api-discovery-agent.spec"

EXPECTED_RPM_NAME="${PACKAGE_NAME}-${PACKAGE_VERSION}-${PACKAGE_RELEASE_BASE}${TARGET_DIST}.${TARGET_ARCH}.rpm"
BUILT_RPM_PATH="${RPM_TOPDIR}/RPMS/${TARGET_ARCH}/${EXPECTED_RPM_NAME}"

if [ ! -f "${BUILT_RPM_PATH}" ]; then
    log_error "Expected RPM artifact not found at: ${BUILT_RPM_PATH}"
    exit 1
fi

# 6. Copy versioned artifact and friendly-named artifact to dist/ + generate SHA-256 files
mkdir -p "${DIST_DIR}"
VERSIONED_DIST_RPM="${DIST_DIR}/${EXPECTED_RPM_NAME}"
FRIENDLY_DIST_RPM="${DIST_DIR}/${PACKAGE_NAME}.rpm"

cp -p "${BUILT_RPM_PATH}" "${VERSIONED_DIST_RPM}"
cp -p "${BUILT_RPM_PATH}" "${FRIENDLY_DIST_RPM}"

RPM_SHA256="$(compute_sha256 "${VERSIONED_DIST_RPM}")"
printf '%s  %s\n' "${RPM_SHA256}" "${EXPECTED_RPM_NAME}" > "${VERSIONED_DIST_RPM}.sha256"
printf '%s  %s\n' "${RPM_SHA256}" "${PACKAGE_NAME}.rpm" > "${FRIENDLY_DIST_RPM}.sha256"
(
    cd "${DIST_DIR}"
    printf '%s  %s\n' "${RPM_SHA256}" "${EXPECTED_RPM_NAME}" > SHA256SUMS
    printf '%s  %s\n' "${RPM_SHA256}" "${PACKAGE_NAME}.rpm" >> SHA256SUMS
)

# 7. Run post-build RPM verification (including byte-for-byte binary comparison)
log_info "Running post-build RPM verification..."
"${SCRIPT_DIR}/scripts/verify-rpm.sh" \
    --rpm "${VERSIONED_DIST_RPM}" \
    --friendly-rpm "${FRIENDLY_DIST_RPM}" \
    --expected-bin-sha256 "${ORIG_BIN_SHA256}"

log_ok "RPM build and verification succeeded!"
log_info "Versioned RPM: ${VERSIONED_DIST_RPM}"
log_info "Friendly RPM:  ${FRIENDLY_DIST_RPM}"
log_info "SHA-256:       ${RPM_SHA256}"
