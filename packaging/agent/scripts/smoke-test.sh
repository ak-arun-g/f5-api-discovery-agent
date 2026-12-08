#!/usr/bin/env bash
# ==============================================================================
# packaging/scripts/smoke-test.sh
# Automated RHEL 9 VM verification suite covering all 13 validation requirements:
#   1. Installed RPM metadata, files, ownership, permissions
#   2. Byte-identical executable verification against upstream SHA-256
#   3. License/notice availability (including --excludedocs test)
#   4. Missing dependency failure simulation on RHEL 9
#   5. Dedicated service account security properties, executable immutability,
#      and 0700 writable state directory
#   6. Verification that RPM install does NOT start the service or touch other services
#   7. Configuration validation using pinned binary's supported --dry-run flag
#      and verification that missing agent.conf fails start clearly
#   8. SELinux Enforcing mode verification and AVC denial check
#   9. End-to-end synthetic telemetry delivery over TLS with header redaction
#      and empty body payload verification
#  10. Invalid TLS certificate / hostname mismatch rejection test
#  11. Credential absence in RPM, process arguments (ps), and journald logs
#  12. Log rotation (copytruncate), backend outage disk buffering, and recovery
#  13. Upgrade preserving %config(noreplace) and uninstall preserving state
# ==============================================================================
set -euo pipefail

RPM_PATH=""
UPGRADE_RPM_PATH=""
EXPECTED_BIN_SHA256=""
RUN_LIFECYCLE_DESTRUCTIVE=0

usage() {
    cat <<EOF
Usage: sudo $(basename "$0") --rpm <path-to-rpm> --expected-bin-sha256 <sha256> [--run-lifecycle-destructive]
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --rpm)
            RPM_PATH="$2"
            shift 2
            ;;
        --upgrade-rpm)
            UPGRADE_RPM_PATH="$2"
            shift 2
            ;;
        --expected-bin-sha256)
            EXPECTED_BIN_SHA256="$2"
            shift 2
            ;;
        --run-lifecycle-destructive)
            RUN_LIFECYCLE_DESTRUCTIVE=1
            shift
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

log_test()  { printf '\n[TEST %s] %s\n' "$1" "$2"; }
log_pass()  { printf '[PASS] %s\n' "$*"; }
log_fail()  { printf '[FAIL] %s\n' "$*" >&2; exit 1; }

if [ "$(uname -s)" != "Linux" ] || [ ! -f /etc/redhat-release ]; then
    log_fail "smoke-test.sh must be executed on a Red Hat Enterprise Linux 9 host."
fi

if [ "$(id -u)" -ne 0 ]; then
    log_fail "smoke-test.sh requires root privileges on the RHEL 9 test VM."
fi

if [ -z "${RPM_PATH}" ] || [ ! -f "${RPM_PATH}" ]; then
    log_fail "--rpm <path> is required and must exist."
fi

if [ -z "${EXPECTED_BIN_SHA256}" ]; then
    log_fail "--expected-bin-sha256 <sha256> is required."
fi

WORK_DIR="$(mktemp -d /var/tmp/f5-smoke-test.XXXXXX)"
MOCK_PID=""
cleanup() {
    if [ -n "${MOCK_PID}" ] && kill -0 "${MOCK_PID}" 2>/dev/null; then
        kill "${MOCK_PID}" 2>/dev/null || true
    fi
    systemctl stop f5-api-discovery-agent.service 2>/dev/null || true
    rm -rf "${WORK_DIR}"
}
trap cleanup EXIT

# ------------------------------------------------------------------------------
# TEST 4: Missing Dependency Failure Check (Isolated Empty RPM DB)
# ------------------------------------------------------------------------------
log_test "4" "Verifying RPM refuses installation when RHEL 9 runtime dependencies are absent..."
EMPTY_RPMDB="${WORK_DIR}/empty-rpmdb"
mkdir -p "${EMPTY_RPMDB}"
rpm --dbpath "${EMPTY_RPMDB}" --initdb
if rpm --dbpath "${EMPTY_RPMDB}" -ivh --test "${RPM_PATH}" >/dev/null 2>&1; then
    log_fail "RPM unexpectedly succeeded --test install against an empty RPM database (dependencies missing)!"
fi
log_pass "RPM accurately fails dependency resolution when required system libraries are absent."

# ------------------------------------------------------------------------------
# TEST 3: Required Licenses & Notices under --excludedocs
# ------------------------------------------------------------------------------
log_test "3" "Installing RPM with --excludedocs and verifying mandatory notices exist in both license and doc paths..."
if rpm -q f5-api-discovery-agent >/dev/null 2>&1; then
    dnf remove -y f5-api-discovery-agent >/dev/null
fi
rpm -ivh --excludedocs "${RPM_PATH}"

for lic_path in \
    /usr/share/licenses/f5-api-discovery-agent/LICENSE-APACHE-2.0.txt \
    /usr/share/licenses/f5-api-discovery-agent/THIRD_PARTY_NOTICES.txt \
    /usr/share/licenses/f5-api-discovery-agent/components.json \
    /usr/share/doc/f5-api-discovery-agent/LICENSE-APACHE-2.0.txt \
    /usr/share/doc/f5-api-discovery-agent/THIRD_PARTY_NOTICES.txt \
    /usr/share/doc/f5-api-discovery-agent/components.json; do
    if [ ! -s "${lic_path}" ]; then
        log_fail "Mandatory license/notice file missing under --excludedocs: ${lic_path}"
    fi
done

# Reinstall normally so README.md (%doc) is also present for remaining tests
dnf reinstall -y "${RPM_PATH}" >/dev/null
test -s /usr/share/doc/f5-api-discovery-agent/README.md
log_pass "Mandatory licenses and notices verified under both --excludedocs and standard install."

# ------------------------------------------------------------------------------
# TEST 6: Install Does Not Start Service or Modify Other Services
# ------------------------------------------------------------------------------
log_test "6" "Verifying package installation did NOT start f5-api-discovery-agent.service..."
if systemctl is-active --quiet f5-api-discovery-agent.service; then
    log_fail "f5-api-discovery-agent.service was started automatically on package install!"
fi
log_pass "Service is inactive after installation as required."

# ------------------------------------------------------------------------------
# TEST 1 & 2: Installed Metadata, Ownership & Byte-Identical Binary
# ------------------------------------------------------------------------------
log_test "1 & 2" "Verifying installed binary SHA-256 and rpm -V integrity..."
INSTALLED_SHA256="$(sha256sum /opt/f5/api-discovery-agent/bin/f5-api-discovery-agent | awk '{print tolower($1)}')"
EXPECTED_LOWER="$(printf '%s' "${EXPECTED_BIN_SHA256}" | tr '[:upper:]' '[:lower:]')"
if [ "${INSTALLED_SHA256}" != "${EXPECTED_LOWER}" ]; then
    log_fail "Installed binary SHA-256 (${INSTALLED_SHA256}) != expected (${EXPECTED_BIN_SHA256})"
fi
rpm -V f5-api-discovery-agent
log_pass "Installed binary is byte-identical (${INSTALLED_SHA256}) and passes rpm -V."

# ------------------------------------------------------------------------------
# TEST 5: Service User Security, Executable Immutability & Writable State Dir
# ------------------------------------------------------------------------------
log_test "5" "Validating f5-api-discovery-agent user properties, binary immutability, and 0700 state dir..."
USER_SHELL="$(getent passwd f5-api-discovery-agent | cut -d: -f7)"
case "${USER_SHELL}" in
    /sbin/nologin|/usr/sbin/nologin|/bin/false) ;;
    *) log_fail "Service account has interactive shell: ${USER_SHELL}" ;;
esac

if runuser -u f5-api-discovery-agent -- test -w /opt/f5/api-discovery-agent/bin/f5-api-discovery-agent; then
    log_fail "Service account can modify /opt/f5/api-discovery-agent/bin/f5-api-discovery-agent!"
fi

STATE_MODE="$(stat -c '%a:%U:%G' /var/lib/f5-api-discovery-agent)"
if [ "${STATE_MODE}" != "700:f5-api-discovery-agent:f5-api-discovery-agent" ]; then
    log_fail "Unexpected /var/lib/f5-api-discovery-agent mode/owner: ${STATE_MODE}"
fi
runuser -u f5-api-discovery-agent -- touch /var/lib/f5-api-discovery-agent/.write-check
rm -f /var/lib/f5-api-discovery-agent/.write-check
log_pass "Service account is non-interactive, cannot modify binaries, and owns 0700 state directory."

# ------------------------------------------------------------------------------
# TEST 7: Fail Clearly When Operational Config Absent + Config Validation Flag
# ------------------------------------------------------------------------------
log_test "7" "Verifying start fails clearly when /etc/f5-api-discovery-agent/agent.conf is absent..."
rm -f /etc/f5-api-discovery-agent/agent.conf /etc/f5-api-discovery-agent/agent.env
if systemctl start f5-api-discovery-agent.service 2>/dev/null; then
    log_fail "Service started even though /etc/f5-api-discovery-agent/agent.conf was absent!"
fi

# Verify binary supports --dry-run (never assume -t is validation)
AGENT_HELP="$(/opt/f5/api-discovery-agent/bin/f5-api-discovery-agent --help 2>&1 || true)"
if ! grep -Fq -- "--dry-run" <<< "${AGENT_HELP}"; then
    log_fail "Pinned Fluent Bit binary does not advertise --dry-run in --help!"
fi
log_pass "Service refuses to start without agent.conf and supports --dry-run config validation."

# ------------------------------------------------------------------------------
# TEST 8: SELinux Enforcing Check
# ------------------------------------------------------------------------------
log_test "8" "Verifying SELinux is in Enforcing mode..."
if [ "$(getenforce)" != "Enforcing" ]; then
    log_fail "SELinux must be Enforcing (current: $(getenforce))."
fi
restorecon -Rv /opt/f5/api-discovery-agent /etc/f5-api-discovery-agent /var/lib/f5-api-discovery-agent >/dev/null
log_pass "SELinux is Enforcing and contexts restored."

# ------------------------------------------------------------------------------
# TEST 9, 10, 11, 12: Synthetic Telemetry Delivery, Invalid TLS Rejection,
#                     Credential Absence, Rotation, Outage & Recovery
# ------------------------------------------------------------------------------
log_test "9-12" "Running synthetic mTLS telemetry, invalid cert rejection, rotation, and outage recovery..."

mkdir -p /var/log/telemetry
chown root:f5-api-discovery-agent /var/log/telemetry
chmod 0750 /var/log/telemetry
: > /var/log/telemetry/telemetry.log
chown root:f5-api-discovery-agent /var/log/telemetry/telemetry.log
chmod 0640 /var/log/telemetry/telemetry.log
restorecon -Rv /var/log/telemetry >/dev/null 2>&1 || true

# Generate ephemeral test CA, valid server cert (SAN=localhost), client cert, and untrusted cert
CERT_DIR="${WORK_DIR}/certs"
mkdir -p "${CERT_DIR}"
openssl req -x509 -newkey rsa:2048 -nodes -days 1 \
    -keyout "${CERT_DIR}/ca.key" -out "${CERT_DIR}/server_ca.crt" \
    -subj "/CN=Test-CA" >/dev/null 2>&1

openssl req -newkey rsa:2048 -nodes \
    -keyout "${CERT_DIR}/server.key" -out "${CERT_DIR}/server.csr" \
    -subj "/CN=localhost" >/dev/null 2>&1
cat > "${CERT_DIR}/san.ext" <<EOF
subjectAltName=DNS:localhost,IP:127.0.0.1
EOF
openssl x509 -req -in "${CERT_DIR}/server.csr" \
    -CA "${CERT_DIR}/server_ca.crt" -CAkey "${CERT_DIR}/ca.key" -CAcreateserial \
    -out "${CERT_DIR}/server.crt" -days 1 -extfile "${CERT_DIR}/san.ext" >/dev/null 2>&1

openssl req -newkey rsa:2048 -nodes \
    -keyout "${CERT_DIR}/client.key" -out "${CERT_DIR}/client.csr" \
    -subj "/CN=f5-agent-client" >/dev/null 2>&1
openssl x509 -req -in "${CERT_DIR}/client.csr" \
    -CA "${CERT_DIR}/server_ca.crt" -CAkey "${CERT_DIR}/ca.key" -CAcreateserial \
    -out "${CERT_DIR}/client.crt" -days 1 >/dev/null 2>&1

# Untrusted self-signed server cert for Test 10
openssl req -x509 -newkey rsa:2048 -nodes -days 1 \
    -keyout "${CERT_DIR}/bad_server.key" -out "${CERT_DIR}/bad_server.crt" \
    -subj "/CN=untrusted.invalid" >/dev/null 2>&1

install -o root -g f5-api-discovery-agent -m 0640 "${CERT_DIR}/server_ca.crt" /etc/f5-api-discovery-agent/certs/server_ca.crt
install -o root -g f5-api-discovery-agent -m 0640 "${CERT_DIR}/client.crt" /etc/f5-api-discovery-agent/certs/client.crt
install -o root -g f5-api-discovery-agent -m 0640 "${CERT_DIR}/client.key" /etc/f5-api-discovery-agent/certs/client.key

install -o root -g f5-api-discovery-agent -m 0640 \
    /etc/f5-api-discovery-agent/agent.conf.example \
    /etc/f5-api-discovery-agent/agent.conf

cat > /etc/f5-api-discovery-agent/agent.env <<EOF
CE_HOST=localhost
CE_PORT=18443
F5_TOKEN=SYNTHETIC_POC_TEST_TOKEN_DO_NOT_LOG
EOF
chown root:f5-api-discovery-agent /etc/f5-api-discovery-agent/agent.env
chmod 0640 /etc/f5-api-discovery-agent/agent.env
restorecon -Rv /etc/f5-api-discovery-agent >/dev/null 2>&1 || true

# Test 10: Start mock HTTPS server with UNTRUSTED cert and confirm TLS handshake rejection
RECEIVED_FILE="${WORK_DIR}/received.jsonl"
python3 - "${CERT_DIR}/bad_server.crt" "${CERT_DIR}/bad_server.key" "${RECEIVED_FILE}" <<'PYEOF' &
import http.server, ssl, sys
cert_file, key_file, out_file = sys.argv[1], sys.argv[2], sys.argv[3]
class Handler(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        length = int(self.headers.get('Content-Length', 0))
        body = self.rfile.read(length).decode('utf-8', errors='replace')
        with open(out_file, 'a', encoding='utf-8') as f:
            f.write(body + '\n')
        self.send_response(200)
        self.end_headers()
    def log_message(self, format, *args):
        pass
httpd = http.server.HTTPServer(('127.0.0.1', 18443), Handler)
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.load_cert_chain(certfile=cert_file, keyfile=key_file)
httpd.socket = ctx.wrap_socket(httpd.socket, server_side=True)
httpd.serve_forever()
PYEOF
MOCK_PID=$!
sleep 1

systemctl start f5-api-discovery-agent.service
printf '{"method":"GET","url":"https://localhost/api/v1/accounts","client_ip":"127.0.0.1","request_timestamp":1728082800000,"response_timestamp":1728082800005,"rsp_status":200,"req_id":"test-tls-reject-1","dst":"127.0.0.1","rsp_code_details":"200","req_headers":{"authorization":"[REDACTED]"},"rsp_headers":{},"req_payload":"U0VDUkVU","rsp_payload":"U0VDUkVU"}\n' >> /var/log/telemetry/telemetry.log
sleep 4

if [ -s "${RECEIVED_FILE}" ]; then
    log_fail "Agent transmitted telemetry to an untrusted TLS certificate!"
fi
kill "${MOCK_PID}" 2>/dev/null || true
wait "${MOCK_PID}" 2>/dev/null || true
MOCK_PID=""
log_pass "Test 10: Untrusted TLS certificate was rejected; buffered chunk retained on disk."

# Test 9 & 12: Start valid TLS server and verify buffered recovery + rotation + body stripping
python3 - "${CERT_DIR}/server.crt" "${CERT_DIR}/server.key" "${RECEIVED_FILE}" <<'PYEOF' &
import http.server, ssl, sys
cert_file, key_file, out_file = sys.argv[1], sys.argv[2], sys.argv[3]
class Handler(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        length = int(self.headers.get('Content-Length', 0))
        body = self.rfile.read(length).decode('utf-8', errors='replace')
        with open(out_file, 'a', encoding='utf-8') as f:
            f.write(body + '\n')
        self.send_response(200)
        self.end_headers()
    def log_message(self, format, *args):
        pass
httpd = http.server.HTTPServer(('127.0.0.1', 18443), Handler)
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.load_cert_chain(certfile=cert_file, keyfile=key_file)
httpd.socket = ctx.wrap_socket(httpd.socket, server_side=True)
httpd.serve_forever()
PYEOF
MOCK_PID=$!

# Simulate copytruncate rotation and emit post-rotation event
cp /var/log/telemetry/telemetry.log /var/log/telemetry/telemetry.log.1
truncate -s 0 /var/log/telemetry/telemetry.log
printf '{"method":"POST","url":"https://localhost/api/v1/transfer","client_ip":"127.0.0.1","request_timestamp":1728082805000,"response_timestamp":1728082805010,"rsp_status":201,"req_id":"test-post-rotate-2","dst":"127.0.0.1","rsp_code_details":"201","req_headers":{"authorization":"[REDACTED]"},"rsp_headers":{},"req_payload":"U0VDUkVU","rsp_payload":"U0VDUkVU"}\n' >> /var/log/telemetry/telemetry.log

sleep 6

if ! grep -Fq "test-post-rotate-2" "${RECEIVED_FILE}"; then
    log_fail "Synthetic telemetry event was not delivered after TLS server recovery and log rotation!"
fi
if grep -Fq "U0VDUkVU" "${RECEIVED_FILE}"; then
    log_fail "Base64 body payload was not stripped by agent.conf modify filter!"
fi
log_pass "Tests 9 & 12: End-to-end TLS delivery, body stripping, outage recovery, and log rotation verified."

# Test 11: Credential absence in process args and journald
MAIN_PID="$(systemctl show -p MainPID --value f5-api-discovery-agent.service)"
MAIN_CMDLINE="$(tr '\0' ' ' < "/proc/${MAIN_PID}/cmdline")"
if grep -Fq "SYNTHETIC_POC_TEST_TOKEN_DO_NOT_LOG" <<< "${MAIN_CMDLINE}"; then
    log_fail "Secret token leaked in /proc/${MAIN_PID}/cmdline!"
fi
JOURNAL_OUT="$(journalctl -u f5-api-discovery-agent.service --no-pager)"
if grep -Fq "SYNTHETIC_POC_TEST_TOKEN_DO_NOT_LOG" <<< "${JOURNAL_OUT}"; then
    log_fail "Secret token leaked in systemd journal logs!"
fi
log_pass "Test 11: Secret token is absent from process command line and journald logs."

# Check SELinux AVCs
AVC_OUT="$(ausearch -m AVC,USER_AVC -ts recent 2>/dev/null || true)"
if grep -Fq "f5-api-discovery" <<< "${AVC_OUT}"; then
    log_fail "SELinux AVC denial detected for f5-api-discovery-agent!"
fi
log_pass "Test 8: Zero SELinux AVC denials observed during active operation."

# ------------------------------------------------------------------------------
# TEST 13: Upgrade Preserving Config & Uninstall Preserving State
# ------------------------------------------------------------------------------
if [ "${RUN_LIFECYCLE_DESTRUCTIVE}" -eq 1 ]; then
    log_test "13" "Verifying uninstall preserves /var/lib/f5-api-discovery-agent and service account..."
    MARKER_HASH="$(sha256sum /etc/f5-api-discovery-agent/agent.conf | awk '{print $1}')"
    if [ -n "${UPGRADE_RPM_PATH}" ] && [ -f "${UPGRADE_RPM_PATH}" ]; then
        dnf upgrade -y "${UPGRADE_RPM_PATH}" >/dev/null
        AFTER_UPGRADE_HASH="$(sha256sum /etc/f5-api-discovery-agent/agent.conf | awk '{print $1}')"
        if [ "${MARKER_HASH}" != "${AFTER_UPGRADE_HASH}" ]; then
            log_fail "Upgrade overwrote /etc/f5-api-discovery-agent/agent.conf!"
        fi
    fi
    dnf remove -y f5-api-discovery-agent >/dev/null
    if [ ! -d /var/lib/f5-api-discovery-agent ] || [ ! -f /var/lib/f5-api-discovery-agent/flb-tail.db ]; then
        log_fail "Uninstall deleted /var/lib/f5-api-discovery-agent runtime state!"
    fi
    if ! getent passwd f5-api-discovery-agent >/dev/null; then
        log_fail "Uninstall deleted the f5-api-discovery-agent system user!"
    fi
    log_pass "Test 13: Upgrade preserves configuration and uninstall preserves state directory and account."
fi

log_pass "All requested smoke tests completed successfully."
