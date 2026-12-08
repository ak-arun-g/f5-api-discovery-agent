#!/usr/bin/env bash
# ==============================================================================
# packaging/scripts/verify-inputs.sh
# Validates packaging sources, security invariants, pinned upstream artifacts,
# SHA-256 checksums, GPG signatures, safe extraction, and ELF binary metadata.
#
# Never uses `ldd` on untrusted binaries. Never installs upstream RPMs or
# executes upstream RPM scriptlets.
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PACKAGING_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
INPUTS_DIR="${PACKAGING_DIR}/inputs"
SOURCES_DIR="${PACKAGING_DIR}/SOURCES"
SPECS_DIR="${PACKAGING_DIR}/SPECS"
MANIFEST_FILE="${INPUTS_DIR}/inputs.manifest.env"

STATIC_ONLY=0
EXTRACT_OUT_DIR=""

usage() {
    cat <<EOF
Usage: $(basename "$0") [--static-only] [--extract-to <dir>]

Options:
  --static-only       Validate only repository SOURCES, SPECS, and manifest
                      structure (still reports missing binary inputs).
  --extract-to <dir>  Keep safely extracted and verified upstream payload in
                      <dir> (used by build-rpm.sh).
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --static-only)
            STATIC_ONLY=1
            shift
            ;;
        --extract-to)
            if [ $# -lt 2 ]; then
                echo "ERROR: --extract-to requires a directory path argument." >&2
                exit 1
            fi
            EXTRACT_OUT_DIR="$2"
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

log_info()  { printf '[INFO]  %s\n' "$*"; }
log_ok()    { printf '[PASS]  %s\n' "$*"; }
log_warn()  { printf '[WARN]  %s\n' "$*" >&2; }
log_error() { printf '[FAIL]  %s\n' "$*" >&2; }

lc() {
    printf '%s' "$1" | tr '[:upper:]' '[:lower:]'
}

compute_sha256() {
    local target_file="$1"
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "${target_file}" | awk '{print tolower($1)}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "${target_file}" | awk '{print tolower($1)}'
    else
        log_error "Neither sha256sum nor shasum is installed on this host."
        exit 1
    fi
}

# ------------------------------------------------------------------------------
# PHASE 1: Static Verification of Packaging Sources, Spec, and Hardening Rules
# ------------------------------------------------------------------------------
log_info "Phase 1: Verifying static packaging files and security invariants..."

REQUIRED_STATIC_FILES=(
    "${SPECS_DIR}/f5-api-discovery-agent.spec"
    "${SOURCES_DIR}/f5-api-discovery-agent.service"
    "${SOURCES_DIR}/agent.conf.example"
    "${SOURCES_DIR}/agent.env.example"
    "${SOURCES_DIR}/parsers.conf"
    "${SOURCES_DIR}/logrotate-f5-api-discovery-agent.conf.example"
    "${SOURCES_DIR}/LICENSE-APACHE-2.0.txt"
    "${SOURCES_DIR}/README.md"
    "${SOURCES_DIR}/THIRD_PARTY_NOTICES.txt"
    "${SOURCES_DIR}/components.json"
    "${MANIFEST_FILE}"
)

for f in "${REQUIRED_STATIC_FILES[@]}"; do
    if [ ! -s "${f}" ]; then
        log_error "Missing or empty required packaging file: ${f}"
        exit 1
    fi
done
log_ok "All required static files in packaging/ exist and are non-empty."

# Validate JSON syntax of components.json
if command -v python3 >/dev/null 2>&1; then
    python3 -m json.tool "${SOURCES_DIR}/components.json" >/dev/null
    log_ok "SOURCES/components.json is valid JSON."
fi

# Validate mandatory Beta release-status notice in README.md
EXPECTED_BETA_NOTICE="Beta evaluation package for a limited, authorized proof of concept."
if ! grep -Fq "${EXPECTED_BETA_NOTICE}" "${SOURCES_DIR}/README.md"; then
    log_error "SOURCES/README.md is missing the mandatory beta release-status notice."
    exit 1
fi
log_ok "SOURCES/README.md contains the required beta POC release-status notice."

# Validate systemd service hardening directives
SERVICE_FILE="${SOURCES_DIR}/f5-api-discovery-agent.service"
REQUIRED_UNIT_DIRECTIVES=(
    "^Type=simple$"
    "^User=f5-api-discovery-agent$"
    "^Group=f5-api-discovery-agent$"
    "^Restart=on-failure$"
    "^NoNewPrivileges=true$"
    "^CapabilityBoundingSet=$"
    "^AmbientCapabilities=$"
    "^ProtectSystem=strict$"
    "^ProtectHome=true$"
    "^PrivateTmp=true$"
    "^UMask=0077$"
    "^StateDirectory=f5-api-discovery-agent$"
    "^StateDirectoryMode=0700$"
    "^LimitNOFILE=65536$"
    "^StandardOutput=journal$"
    "^StandardError=journal$"
)

for pattern in "${REQUIRED_UNIT_DIRECTIVES[@]}"; do
    if ! grep -Eq "${pattern}" "${SERVICE_FILE}"; then
        log_error "Systemd unit ${SERVICE_FILE} is missing required directive matching: ${pattern}"
        exit 1
    fi
done

if grep -Eq "^ExecReload=" "${SERVICE_FILE}"; then
    log_error "Systemd unit ${SERVICE_FILE} must not define ExecReload unless verified against pinned build."
    exit 1
fi
log_ok "SOURCES/f5-api-discovery-agent.service satisfies all RHEL 9 systemd hardening checks."

# Validate agent.conf.example security and banking POC controls
CONF_EXAMPLE="${SOURCES_DIR}/agent.conf.example"
if ! grep -Eq "^[[:space:]]*HTTP_Server[[:space:]]+Off" "${CONF_EXAMPLE}"; then
    log_error "agent.conf.example must set 'HTTP_Server Off' (no inbound listener)."
    exit 1
fi
if grep -Eq "^[[:space:]]*tls\.verify[[:space:]]+Off" "${CONF_EXAMPLE}"; then
    log_error "agent.conf.example must NEVER set 'tls.verify Off'."
    exit 1
fi
if ! grep -Eq "^[[:space:]]*tls[[:space:]]+On" "${CONF_EXAMPLE}" || \
   ! grep -Eq "^[[:space:]]*tls\.verify[[:space:]]+On" "${CONF_EXAMPLE}"; then
    log_error "agent.conf.example must enforce 'tls On' and 'tls.verify On'."
    exit 1
fi
if ! grep -Eq "^[[:space:]]*DB[[:space:]]+/var/lib/f5-api-discovery-agent/flb-tail\.db" "${CONF_EXAMPLE}"; then
    log_error "agent.conf.example must store the tail DB under /var/lib/f5-api-discovery-agent/flb-tail.db."
    exit 1
fi
if ! grep -Eq "^[[:space:]]*storage\.path[[:space:]]+/var/lib/f5-api-discovery-agent/storage" "${CONF_EXAMPLE}"; then
    log_error "agent.conf.example must set storage.path under /var/lib/f5-api-discovery-agent/storage."
    exit 1
fi
if grep -Fq "AAAAFGY1LWFwYWMt" "${SOURCES_DIR}"/* "${SPECS_DIR}"/* 2>/dev/null; then
    log_error "Detected sample token from docker-compose.yml inside packaging sources!"
    exit 1
fi
log_ok "SOURCES/agent.conf.example enforces TLS verification, no inbound HTTP server, and bounded state paths."

# ------------------------------------------------------------------------------
# PHASE 2: Load and Validate Pinned Input Manifest
# ------------------------------------------------------------------------------
log_info "Phase 2: Inspecting pinned input manifest (${MANIFEST_FILE})..."
# shellcheck disable=SC1090
source "${MANIFEST_FILE}"

MISSING_INPUTS=()
check_placeholder() {
    local var_name="$1"
    local var_val="${!var_name:-}"
    if [ -z "${var_val}" ] || [[ "${var_val}" == REQUIRED_INPUT_* ]]; then
        MISSING_INPUTS+=("${var_name} (currently: '${var_val:-<empty>}')")
    fi
}

check_placeholder "FLUENT_BIT_VERSION"
check_placeholder "FLUENT_BIT_SOURCE_URL"
check_placeholder "UPSTREAM_RPM_FILENAME"
check_placeholder "UPSTREAM_RPM_SHA256"
check_placeholder "UPSTREAM_GPG_KEY_FILENAME"
check_placeholder "UPSTREAM_GPG_KEY_FINGERPRINT"
check_placeholder "UPSTREAM_LICENSE_FILE"
check_placeholder "UPSTREAM_NOTICE_FILE"

if [ "${#MISSING_INPUTS[@]}" -gt 0 ]; then
    log_error "Cannot proceed to binary RPM build: required upstream inputs are not yet pinned in ${MANIFEST_FILE}:"
    for item in "${MISSING_INPUTS[@]}"; do
        printf '  - %s\n' "${item}" >&2
    done
    printf '\nAction required:\n' >&2
    printf '  1. Place the unmodified RHEL 9 Fluent Bit RPM and its independently verified GPG public key in:\n' >&2
    printf '       %s/\n' "${INPUTS_DIR}" >&2
    printf '  2. Place the upstream Fluent Bit LICENSE (and NOTICE if present in that release) in:\n' >&2
    printf '       %s/\n' "${INPUTS_DIR}" >&2
    printf '  3. Update %s with exact version, URL, SHA-256 checksum, and 40-hex GPG fingerprint.\n' "${MANIFEST_FILE}" >&2
    exit 2
fi

if [ "${STATIC_ONLY}" -eq 1 ]; then
    log_ok "Static-only verification complete."
    exit 0
fi

# ------------------------------------------------------------------------------
# PHASE 3: Verify Upstream RPM Checksum and Cryptographic Signature
# ------------------------------------------------------------------------------
log_info "Phase 3: Verifying upstream RPM checksum and GPG signature..."

for tool in rpm rpm2cpio cpio gpg file readelf realpath awk; do
    if ! command -v "${tool}" >/dev/null 2>&1; then
        log_error "Required verification tool '${tool}' is not installed on this host."
        exit 1
    fi
done

UPSTREAM_RPM_PATH="${INPUTS_DIR}/${UPSTREAM_RPM_FILENAME}"
UPSTREAM_GPG_PATH="${INPUTS_DIR}/${UPSTREAM_GPG_KEY_FILENAME}"
UPSTREAM_LICENSE_PATH="${INPUTS_DIR}/${UPSTREAM_LICENSE_FILE}"

if [ ! -f "${UPSTREAM_RPM_PATH}" ]; then
    log_error "Upstream Fluent Bit RPM not found at: ${UPSTREAM_RPM_PATH}"
    exit 1
fi
if [ ! -f "${UPSTREAM_GPG_PATH}" ]; then
    log_error "Upstream GPG public key not found at: ${UPSTREAM_GPG_PATH}"
    exit 1
fi
if [ ! -s "${UPSTREAM_LICENSE_PATH}" ]; then
    log_error "Upstream LICENSE file not found or empty at: ${UPSTREAM_LICENSE_PATH}"
    exit 1
fi

if ! [[ "${UPSTREAM_RPM_SHA256}" =~ ^[0-9a-fA-F]{64}$ ]]; then
    log_error "UPSTREAM_RPM_SHA256 in manifest is not a valid 64-character hex SHA-256 digest."
    exit 1
fi

ACTUAL_RPM_SHA256="$(compute_sha256 "${UPSTREAM_RPM_PATH}")"
if [ "${ACTUAL_RPM_SHA256}" != "$(lc "${UPSTREAM_RPM_SHA256}")" ]; then
    log_error "Upstream RPM SHA-256 mismatch for ${UPSTREAM_RPM_PATH}!"
    log_error "  Expected: ${UPSTREAM_RPM_SHA256}"
    log_error "  Actual:   ${ACTUAL_RPM_SHA256}"
    exit 1
fi
log_ok "Upstream RPM SHA-256 verified: ${ACTUAL_RPM_SHA256}"

# Verify GPG key fingerprint against independently pinned fingerprint
NormalizedExpectedFp="$(printf '%s' "${UPSTREAM_GPG_KEY_FINGERPRINT}" | tr -d '[:space:]' | tr '[:lower:]' '[:upper:]')"
# GnuPG >= 2.1 supports show-only; GnuPG 2.0 (Amazon Linux 2) needs --with-fingerprint.
ActualKeyFp="$( { gpg --batch --with-colons --import-options show-only --import "${UPSTREAM_GPG_PATH}" 2>/dev/null \
    || gpg --batch --with-colons --with-fingerprint "${UPSTREAM_GPG_PATH}" 2>/dev/null; } \
    | awk -F: '$1 == "fpr" {print toupper($10); exit}' || true)"

if [ -z "${ActualKeyFp}" ] || [ "${ActualKeyFp}" != "${NormalizedExpectedFp}" ]; then
    log_error "Upstream GPG key fingerprint mismatch!"
    log_error "  Expected: ${NormalizedExpectedFp}"
    log_error "  Actual:   ${ActualKeyFp:-<none>}"
    exit 1
fi
log_ok "Upstream GPG key fingerprint verified: ${ActualKeyFp}"

# Verify RPM signature using an isolated temporary rpmdb (never mutating host rpmdb)
TMP_VERIFY_DIR="$(mktemp -d "${TMPDIR:-/tmp}/flb-verify.XXXXXX")"
cleanup_tmp() {
    rm -rf "${TMP_VERIFY_DIR}"
}
trap cleanup_tmp EXIT

TMP_RPMDB="${TMP_VERIFY_DIR}/rpmdb"
mkdir -p "${TMP_RPMDB}"
rpm --dbpath "${TMP_RPMDB}" --import "${UPSTREAM_GPG_PATH}"
if ! rpm --dbpath "${TMP_RPMDB}" -K "${UPSTREAM_RPM_PATH}" >/dev/null 2>&1; then
    log_error "RPM cryptographic signature verification (rpm -K) failed for ${UPSTREAM_RPM_PATH}!"
    rpm --dbpath "${TMP_RPMDB}" -Kv "${UPSTREAM_RPM_PATH}" >&2 || true
    exit 1
fi
log_ok "Upstream RPM cryptographic signature verified against isolated RPM keyring."

# ------------------------------------------------------------------------------
# PHASE 4: Safe Payload Extraction (Path Traversal & Symlink Escape Protection)
# ------------------------------------------------------------------------------
log_info "Phase 4: Auditing archive paths and safely extracting payload without running scriptlets..."

# Inspect archive table of contents BEFORE extraction
CPIO_LIST="${TMP_VERIFY_DIR}/cpio.list"
rpm2cpio "${UPSTREAM_RPM_PATH}" | cpio -it --quiet > "${CPIO_LIST}"

if grep -Eq '(^|/)\.\.(/|$)' "${CPIO_LIST}"; then
    log_error "Path traversal ('..') entry detected in upstream RPM payload!"
    exit 1
fi
log_ok "No '..' path traversal entries found in upstream RPM cpio archive."

if [ -n "${EXTRACT_OUT_DIR}" ]; then
    mkdir -p "${EXTRACT_OUT_DIR}"
    STAGE_EXTRACT="${EXTRACT_OUT_DIR}"
else
    STAGE_EXTRACT="${TMP_VERIFY_DIR}/extracted"
    mkdir -p "${STAGE_EXTRACT}"
fi

(
    cd "${STAGE_EXTRACT}"
    rpm2cpio "${UPSTREAM_RPM_PATH}" | cpio -idm --quiet --no-absolute-filenames
)

EXTRACT_REAL="$(realpath "${STAGE_EXTRACT}")"

# Reject symlinks escaping the extraction root
while IFS= read -r -d '' symlink_path; do
    resolved_target="$(realpath -m "${symlink_path}")"
    case "${resolved_target}/" in
        "${EXTRACT_REAL}/"*) ;;
        *)
            log_error "Escaping symlink detected in extracted payload: ${symlink_path} -> ${resolved_target}"
            exit 1
            ;;
    esac
done < <(find "${STAGE_EXTRACT}" -type l -print0)
log_ok "All symlinks in extracted payload resolve strictly inside extraction root."

# Reject SUID/SGID files or device nodes
if [ -n "$(find "${STAGE_EXTRACT}" \( -perm -4000 -o -perm -2000 -o -type b -o -type c \) -print -quit)" ]; then
    log_error "Extracted payload contains forbidden SUID/SGID files or block/character device nodes!"
    exit 1
fi
log_ok "No SUID/SGID files or device nodes present in extracted payload."

# ------------------------------------------------------------------------------
# PHASE 5: ELF Binary Inspection (file & readelf ONLY — NEVER ldd)
# ------------------------------------------------------------------------------
log_info "Phase 5: Inspecting Fluent Bit ELF executable via 'file' and 'readelf'..."

FLB_BIN=""
for candidate in \
    "${STAGE_EXTRACT}/opt/fluent-bit/bin/fluent-bit" \
    "${STAGE_EXTRACT}/usr/bin/fluent-bit"; do
    if [ -f "${candidate}" ]; then
        FLB_BIN="${candidate}"
        break
    fi
done

if [ -z "${FLB_BIN}" ]; then
    log_error "Could not locate fluent-bit executable inside extracted upstream RPM."
    exit 1
fi

FLB_BIN_SHA256="$(compute_sha256 "${FLB_BIN}")"
FILE_DESC="$(file -b "${FLB_BIN}")"
log_info "Located upstream binary: ${FLB_BIN}"
log_info "Upstream binary SHA-256: ${FLB_BIN_SHA256}"
log_info "file(1) description:     ${FILE_DESC}"

ELF_HEADER="$(readelf -h "${FLB_BIN}")"
if ! printf '%s\n' "${ELF_HEADER}" | grep -Fq "ELF64"; then
    log_error "Binary is not a 64-bit ELF executable (ELF64)."
    exit 1
fi

case "${TARGET_ARCH}" in
    x86_64)
        EXPECTED_MACHINE="Advanced Micro Devices X86-64"
        ;;
    aarch64)
        EXPECTED_MACHINE="AArch64"
        ;;
    *)
        log_error "Unsupported TARGET_ARCH='${TARGET_ARCH}' (expected x86_64 or aarch64)."
        exit 1
        ;;
esac

if ! printf '%s\n' "${ELF_HEADER}" | grep -Fq "${EXPECTED_MACHINE}"; then
    log_error "ELF Machine header does not match TARGET_ARCH=${TARGET_ARCH} (expected '${EXPECTED_MACHINE}')."
    exit 1
fi
log_ok "ELF architecture verified for ${TARGET_ARCH} (${EXPECTED_MACHINE})."

ELF_DYNAMIC="$(readelf -d "${FLB_BIN}")"
ELF_INTERP="$(readelf -l "${FLB_BIN}" | awk -F': ' '/Requesting program interpreter/ {gsub(/\]/, "", $2); print $2}')"
log_info "ELF program interpreter: ${ELF_INTERP:-<statically-linked-none>}"

# Inspect RPATH / RUNPATH for unsafe build-host or world-writable directories
RPATH_ENTRIES="$(printf '%s\n' "${ELF_DYNAMIC}" | awk '/\(RPATH\)|\(RUNPATH\)/ {print $0}' || true)"
if [ -n "${RPATH_ENTRIES}" ]; then
    log_info "ELF RPATH/RUNPATH entries: ${RPATH_ENTRIES}"
    if printf '%s\n' "${RPATH_ENTRIES}" | grep -Eq '/tmp|/var/tmp|/home|/root|\.\.'; then
        log_error "Unsafe RPATH/RUNPATH detected in upstream binary: ${RPATH_ENTRIES}"
        exit 1
    fi
fi

NEEDED_LIBS="$(printf '%s\n' "${ELF_DYNAMIC}" | awk -F'[][]' '/\(NEEDED\)/ {print $2}')"
log_info "ELF DT_NEEDED shared libraries:"
if [ -n "${NEEDED_LIBS}" ]; then
    while IFS= read -r lib; do
        printf '  - %s\n' "${lib}"
    done <<< "${NEEDED_LIBS}"
else
    log_info "  (No DT_NEEDED entries found)"
fi

log_ok "All input verification checks passed."
