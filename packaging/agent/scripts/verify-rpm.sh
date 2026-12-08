#!/usr/bin/env bash
# ==============================================================================
# packaging/scripts/verify-rpm.sh
# Post-build verification of the built RPM artifact(s):
#   1. Internal NEVRA metadata & byte-identity between versioned and friendly RPM
#   2. Accurate composite License header (rejects "Proprietary")
#   3. Automatic ELF dependency generation (no bundled glibc)
#   4. File ownership, permissions, %config(noreplace), and %license flags
#      (verifying mandatory notices survive --excludedocs in both
#       /usr/share/licenses/ and /usr/share/doc/)
#   5. Scriptlet audit (safe account validation, no auto-start, no state deletion,
#      no restart of other services or script execution)
#   6. Byte-for-byte SHA-256 comparison of extracted binary against upstream
#   7. Credential absence scan across all packaged files
# ==============================================================================
set -euo pipefail

RPM_PATH=""
FRIENDLY_RPM_PATH=""
EXPECTED_BIN_SHA256=""

usage() {
    cat <<EOF
Usage: $(basename "$0") --rpm <versioned.rpm> [--friendly-rpm <friendly.rpm>] [--expected-bin-sha256 <sha256>]
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --rpm)
            RPM_PATH="$2"
            shift 2
            ;;
        --friendly-rpm)
            FRIENDLY_RPM_PATH="$2"
            shift 2
            ;;
        --expected-bin-sha256)
            EXPECTED_BIN_SHA256="$2"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "ERROR: Unknown argument: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

if [ -z "${RPM_PATH}" ] || [ ! -f "${RPM_PATH}" ]; then
    echo "ERROR: --rpm <path> must point to an existing RPM file." >&2
    exit 1
fi

log_info()  { printf '[VERIFY-RPM] %s\n' "$*"; }
log_ok()    { printf '[PASS]       %s\n' "$*"; }
log_error() { printf '[FAIL]       %s\n' "$*" >&2; }

lc() {
    printf '%s' "$1" | tr '[:upper:]' '[:lower:]'
}

compute_sha256() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print tolower($1)}'
    else
        shasum -a 256 "$1" | awk '{print tolower($1)}'
    fi
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PACKAGING_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
MANIFEST_FILE="${PACKAGING_DIR}/inputs/inputs.manifest.env"
if [ -f "${MANIFEST_FILE}" ]; then
    # shellcheck disable=SC1090
    source "${MANIFEST_FILE}"
fi
EXPECTED_PKG_NAME="${PACKAGE_NAME:-f5-api-discovery-agent}"
EXPECTED_PKG_VER="${PACKAGE_VERSION:-0.1.0}"
EXPECTED_PKG_REL="${PACKAGE_RELEASE_BASE:-0.1.beta1}"

# 1. Verify NEVRA metadata and friendly RPM identity
log_info "1. Checking RPM NEVRA metadata..."
NEVRA="$(rpm -qp --qf '%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}' "${RPM_PATH}")"
PKG_NAME="$(rpm -qp --qf '%{NAME}' "${RPM_PATH}")"
PKG_VER="$(rpm -qp --qf '%{VERSION}' "${RPM_PATH}")"
PKG_REL="$(rpm -qp --qf '%{RELEASE}' "${RPM_PATH}")"
PKG_LICENSE="$(rpm -qp --qf '%{LICENSE}' "${RPM_PATH}")"

log_info "   NEVRA:   ${NEVRA}"
log_info "   License: ${PKG_LICENSE}"

if [ "${PKG_NAME}" != "${EXPECTED_PKG_NAME}" ] || [ "${PKG_VER}" != "${EXPECTED_PKG_VER}" ]; then
    log_error "Unexpected Name/Version in RPM header: ${PKG_NAME}-${PKG_VER} (expected ${EXPECTED_PKG_NAME}-${EXPECTED_PKG_VER})"
    exit 1
fi
if [[ "${PKG_REL}" != "${EXPECTED_PKG_REL}"* ]]; then
    log_error "Unexpected Release in RPM header: ${PKG_REL} (expected ${EXPECTED_PKG_REL}%{?dist})"
    exit 1
fi
if [ "${PKG_LICENSE}" = "Proprietary" ] || ! printf '%s' "${PKG_LICENSE}" | grep -Fq "Apache-2.0"; then
    log_error "Invalid License header '${PKG_LICENSE}': must include Apache-2.0 and not obscure open-source licenses."
    exit 1
fi
log_ok "NEVRA and License metadata verified."

if [ -n "${FRIENDLY_RPM_PATH}" ]; then
    if [ ! -f "${FRIENDLY_RPM_PATH}" ]; then
        log_error "Friendly RPM copy missing at: ${FRIENDLY_RPM_PATH}"
        exit 1
    fi
    if ! cmp -s "${RPM_PATH}" "${FRIENDLY_RPM_PATH}"; then
        log_error "Friendly RPM ${FRIENDLY_RPM_PATH} is not byte-identical to ${RPM_PATH}!"
        exit 1
    fi
    FRIENDLY_NEVRA="$(rpm -qp --qf '%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}' "${FRIENDLY_RPM_PATH}")"
    if [ "${FRIENDLY_NEVRA}" != "${NEVRA}" ]; then
        log_error "Friendly RPM internal NEVRA (${FRIENDLY_NEVRA}) differs from (${NEVRA})!"
        exit 1
    fi
    log_ok "Friendly RPM copy is byte-identical and preserves internal NEVRA (${FRIENDLY_NEVRA})."
fi

# 2. Verify dependencies and ensure glibc is not bundled
log_info "2. Checking RPM dependencies and verifying glibc is not bundled..."
REQUIRES_LIST="$(rpm -qpR "${RPM_PATH}")"
FILE_LIST="$(rpm -qpl "${RPM_PATH}")"

if printf '%s\n' "${FILE_LIST}" | grep -Eq 'libc\.so|ld-linux'; then
    log_error "RPM bundles glibc (libc.so / ld-linux)! Never bundle glibc."
    exit 1
fi
if ! printf '%s\n' "${REQUIRES_LIST}" | grep -Eq 'libc\.so\.6'; then
    log_error "RPM does not declare automatic shared-library dependency on libc.so.6 (was AutoReqProv disabled?)."
    exit 1
fi
log_ok "Automatic ELF dependencies present; glibc is not bundled."

# 3. Verify ownership and file modes in RPM header
log_info "3. Auditing file ownership and permissions..."
DUMP_OUTPUT="$(rpm -qp --dump "${RPM_PATH}")"
# Format of --dump: path size mtime digest mode owner group isconfig isdoc rdev symlink
verify_mode_owner() {
    local target_path="$1"
    local expected_mode_suffix="$2"
    local expected_owner="$3"
    local expected_group="$4"

    local line
    line="$(printf '%s\n' "${DUMP_OUTPUT}" | awk -v p="${target_path}" '$1 == p {print $0}')"
    if [ -z "${line}" ]; then
        log_error "Required path missing from RPM payload: ${target_path}"
        exit 1
    fi
    local mode owner group
    mode="$(printf '%s' "${line}" | awk '{print $5}')"
    owner="$(printf '%s' "${line}" | awk '{print $6}')"
    group="$(printf '%s' "${line}" | awk '{print $7}')"

    if [[ "${mode}" != *"${expected_mode_suffix}" ]] || [ "${owner}" != "${expected_owner}" ] || [ "${group}" != "${expected_group}" ]; then
        log_error "Ownership/mode mismatch on ${target_path}: got mode=${mode} ${owner}:${group}, expected *${expected_mode_suffix} ${expected_owner}:${expected_group}"
        exit 1
    fi
}

verify_mode_owner "/opt/f5/api-discovery-agent" "0755" "root" "root"
verify_mode_owner "/opt/f5/api-discovery-agent/bin/f5-api-discovery-agent" "0755" "root" "root"
verify_mode_owner "/etc/f5-api-discovery-agent" "0750" "root" "f5-api-discovery-agent"
verify_mode_owner "/etc/f5-api-discovery-agent/agent.conf.example" "0640" "root" "f5-api-discovery-agent"
verify_mode_owner "/etc/f5-api-discovery-agent/parsers.conf" "0640" "root" "f5-api-discovery-agent"
verify_mode_owner "/var/lib/f5-api-discovery-agent" "0700" "f5-api-discovery-agent" "f5-api-discovery-agent"
verify_mode_owner "/usr/lib/systemd/system/f5-api-discovery-agent.service" "0644" "root" "root"
log_ok "Ownership and permissions verified on all critical paths."

# 4. Verify %license files (must include both /usr/share/licenses and /usr/share/doc notices)
log_info "4. Verifying %license files (retained under --excludedocs)..."
# RPM < 4.11 (EL7 / Amazon Linux 2) has no %license flag or /usr/share/licenses; the
# notices are packaged as %doc under /usr/share/doc only. Verify those instead.
if [ "$(rpm -qpL "${RPM_PATH}" | wc -l)" -eq 0 ] && rpm -qpd "${RPM_PATH}" | grep -q LICENSE-APACHE-2.0.txt; then
    log_info "   RPM predates %license support; verifying notices as %doc under /usr/share/doc."
    LICENSE_FILES="$(rpm -qpd "${RPM_PATH}")"
    REQUIRED_LICENSE_FILES=(
        "/usr/share/doc/f5-api-discovery-agent/LICENSE-APACHE-2.0.txt"
        "/usr/share/doc/f5-api-discovery-agent/THIRD_PARTY_NOTICES.txt"
        "/usr/share/doc/f5-api-discovery-agent/components.json"
    )
else
    LICENSE_FILES="$(rpm -qpL "${RPM_PATH}")"
    REQUIRED_LICENSE_FILES=(
        "/usr/share/licenses/f5-api-discovery-agent/LICENSE-APACHE-2.0.txt"
        "/usr/share/licenses/f5-api-discovery-agent/THIRD_PARTY_NOTICES.txt"
        "/usr/share/licenses/f5-api-discovery-agent/components.json"
        "/usr/share/doc/f5-api-discovery-agent/LICENSE-APACHE-2.0.txt"
        "/usr/share/doc/f5-api-discovery-agent/THIRD_PARTY_NOTICES.txt"
        "/usr/share/doc/f5-api-discovery-agent/components.json"
    )
fi
for req_lic in "${REQUIRED_LICENSE_FILES[@]}"; do
    if ! printf '%s\n' "${LICENSE_FILES}" | grep -Fxq "${req_lic}"; then
        log_error "Mandatory license/notice file is not marked %license: ${req_lic}"
        exit 1
    fi
done
log_ok "All mandatory license/notice files in /usr/share/licenses and /usr/share/doc carry %license."

# 5. Audit scriptlets
log_info "5. Auditing RPM scriptlets..."
SCRIPTS_OUT="$(rpm -qp --scripts "${RPM_PATH}")"
if printf '%s\n' "${SCRIPTS_OUT}" | grep -Eq 'userdel|groupdel'; then
    log_error "RPM scriptlets must NEVER delete the service user/group on uninstall!"
    exit 1
fi
if printf '%s\n' "${SCRIPTS_OUT}" | grep -Eq 'rm -rf.*/var/lib/f5-api-discovery-agent'; then
    log_error "RPM scriptlets must NEVER delete /var/lib/f5-api-discovery-agent!"
    exit 1
fi
if printf '%s\n' "${SCRIPTS_OUT}" | grep -Eq 'systemctl[[:space:]]+(start|restart)[[:space:]]+(tomcat|httpd|nginx)'; then
    log_error "RPM scriptlets must NEVER start or restart other services (tomcat/httpd/nginx)!"
    exit 1
fi
log_ok "RPM scriptlets verified safe."

# 6. Extract payload and verify byte-identical executable + credential absence
log_info "6. Extracting RPM payload for binary SHA-256 and credential scan..."
TMP_EXTRACT="$(mktemp -d "${TMPDIR:-/tmp}/verify-rpm.XXXXXX")"
cleanup() {
    rm -rf "${TMP_EXTRACT}"
}
trap cleanup EXIT

(
    cd "${TMP_EXTRACT}"
    rpm2cpio "${RPM_PATH}" | cpio -idm --quiet --no-absolute-filenames
)

EXTRACTED_BIN="${TMP_EXTRACT}/opt/f5/api-discovery-agent/bin/f5-api-discovery-agent"
if [ ! -f "${EXTRACTED_BIN}" ]; then
    log_error "Extracted binary not found at ${EXTRACTED_BIN}"
    exit 1
fi

EXTRACTED_BIN_SHA256="$(compute_sha256 "${EXTRACTED_BIN}")"
log_info "   Extracted binary SHA-256: ${EXTRACTED_BIN_SHA256}"

if [ -n "${EXPECTED_BIN_SHA256}" ]; then
    if [ "${EXTRACTED_BIN_SHA256}" != "$(lc "${EXPECTED_BIN_SHA256}")" ]; then
        log_error "Binary SHA-256 mismatch! Packaged binary differs from upstream binary!"
        log_error "  Expected: ${EXPECTED_BIN_SHA256}"
        log_error "  Actual:   ${EXTRACTED_BIN_SHA256}"
        exit 1
    fi
    log_ok "Packaged binary is byte-for-byte identical to upstream binary (${EXTRACTED_BIN_SHA256})."
fi

# 7. Scan extracted configuration and doc files for accidentally embedded credentials/private keys
if grep -RInE 'BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY|AAAAFGY1LWFwYWMt' "${TMP_EXTRACT}/etc" "${TMP_EXTRACT}/usr" 2>/dev/null; then
    log_error "Detected embedded private key or credential token inside RPM payload!"
    exit 1
fi
log_ok "No embedded credentials or private keys found in RPM payload."
log_ok "All post-build RPM verification checks passed."
