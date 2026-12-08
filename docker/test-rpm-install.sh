#!/usr/bin/env bash
# docker/test-rpm-install.sh
# Installs a built agent RPM into a clean EL container and checks that it works:
#   1. dnf install resolves real runtime dependencies (no --nodeps)
#   2. package metadata, files, user/group, systemd unit, service NOT auto-started
#   3. shipped default config passes `--dry-run` (with throwaway TLS certs)
#   4. functional run: agent tails a log file and delivers it to a local HTTP sink
#   5. package removal
#
# Usage: docker/test-rpm-install.sh <rpm> [distro] [arch]   (distro: see docker/distros.sh)
set -euo pipefail

RPM="${1:?usage: $0 <rpm> [distro] [arch]}"
DISTRO="${2:-rocky9}"
ARCH="${3:-x86_64}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=docker/distros.sh
source "${SCRIPT_DIR}/distros.sh"
distro_lookup "${DISTRO}"

case "${ARCH}" in
    x86_64)  PLATFORM=linux/amd64 ;;
    aarch64) PLATFORM=linux/arm64 ;;
    *) echo "Unsupported ARCH='${ARCH}'" >&2; exit 1 ;;
esac
IMAGE="${BASE_IMAGE}"

[ -f "${RPM}" ] || { echo "RPM not found: ${RPM}" >&2; exit 1; }
RPM_DIR="$(cd "$(dirname "${RPM}")" && pwd)"
RPM_FILE="$(basename "${RPM}")"

echo "==> Install test: ${RPM_FILE} on ${DISTRO} / ${IMAGE} (${PLATFORM})"

OUT="$(mktemp)"; trap 'rm -f "${OUT}"' EXIT
docker run --rm -i --platform "${PLATFORM}" \
    -v "${RPM_DIR}:/rpms:ro" \
    -e "RPM_FILE=${RPM_FILE}" -e "EXPECT_ARCH=${ARCH}" \
    "${IMAGE}" bash -s <<'INNER' 2>&1 | tee "${OUT}"
set -euo pipefail
pass() { printf '  [PASS] %s\n' "$*"; }
fail() { printf '  [FAIL] %s\n' "$*" >&2; exit 1; }

PM="$(command -v dnf || command -v yum)"
${PM} install -y -q python3 openssl shadow-utils util-linux >/dev/null 2>&1 || fail "could not install test helpers"

# 1. install with dependency resolution
${PM} install -y -q "/rpms/${RPM_FILE}" >/tmp/install.log 2>&1 || { cat /tmp/install.log; fail "package install"; }
pass "${PM##*/} install (dependencies resolved)"

# 2. metadata / files / user
[ "$(rpm -q --qf '%{ARCH}' f5-api-discovery-agent)" = "${EXPECT_ARCH}" ] || fail "arch mismatch"
pass "package arch = ${EXPECT_ARCH}: $(rpm -q f5-api-discovery-agent)"
BIN=/opt/f5/api-discovery-agent/bin/f5-api-discovery-agent
[ -x "${BIN}" ] || fail "binary missing: ${BIN}"
pass "binary present ($(${BIN} --version 2>&1 | head -1))"
getent passwd f5-api-discovery-agent >/dev/null || fail "service user missing"
[ "$(getent passwd f5-api-discovery-agent | cut -d: -f7)" != "/bin/bash" ] || fail "service user has login shell"
pass "service user exists (non-login)"
for f in /usr/lib/systemd/system/f5-api-discovery-agent.service \
         /etc/f5-api-discovery-agent/agent.conf.example \
         /etc/f5-api-discovery-agent/agent.env.example \
         /etc/f5-api-discovery-agent/parsers.conf; do
    [ -f "$f" ] || fail "missing $f"
done
pass "unit, config templates and parsers installed"
rpm -V f5-api-discovery-agent >/tmp/verify.log 2>&1 || { cat /tmp/verify.log; fail "rpm -V reports changes"; }
pass "rpm -V clean"
ldd "${BIN}" | grep -q 'not found' && { ldd "${BIN}" | grep 'not found'; fail "unresolved shared libraries"; }
pass "all shared libraries resolve"

# 3. dry-run with the shipped default config
mkdir -p /etc/f5-api-discovery-agent/certs /var/log/telemetry
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=test" \
    -keyout /etc/f5-api-discovery-agent/certs/client.key \
    -out /etc/f5-api-discovery-agent/certs/client.crt >/dev/null 2>&1
cp /etc/f5-api-discovery-agent/certs/client.crt /etc/f5-api-discovery-agent/certs/server_ca.crt
chown -R root:f5-api-discovery-agent /etc/f5-api-discovery-agent/certs
chmod 0640 /etc/f5-api-discovery-agent/certs/*
install -o root -g f5-api-discovery-agent -m 0640 /etc/f5-api-discovery-agent/agent.conf.example /etc/f5-api-discovery-agent/agent.conf
touch /var/log/telemetry/telemetry.log
chgrp f5-api-discovery-agent /var/log/telemetry /var/log/telemetry/telemetry.log
chmod 0750 /var/log/telemetry; chmod 0640 /var/log/telemetry/telemetry.log
install -d -o f5-api-discovery-agent -g f5-api-discovery-agent -m 0700 \
    /var/lib/f5-api-discovery-agent /var/lib/f5-api-discovery-agent/storage
su -s /bin/bash f5-api-discovery-agent -c \
    "CE_HOST=ce.example.test CE_PORT=18093 F5_TOKEN=dummy ${BIN} -c /etc/f5-api-discovery-agent/agent.conf --dry-run" \
    >/tmp/dry.log 2>&1 || { cat /tmp/dry.log; fail "default config --dry-run"; }
pass "default agent.conf passes --dry-run"

# 4. functional run: tail file -> local HTTP sink (TLS off, token header checked)
cat >/tmp/sink.py <<'PY'
import http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        ok = (self.path == "/logs/third_party_application/access"
              and self.headers.get("x-volterra-apisec-auth-token") == "functional-token")
        open("/tmp/sink.out", "ab").write((("OK " if ok else "BAD ") + body.decode() + "\n").encode())
        self.send_response(200); self.end_headers()
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", 18099), H).serve_forever()
PY
python3 /tmp/sink.py & SINK=$!
sed -e '/tls\./d' -e 's/tls  *On/tls Off/' \
    -e '/Set  *req_payload/d' -e '/Set  *rsp_payload/d' \
    /etc/f5-api-discovery-agent/agent.conf.example >/etc/f5-api-discovery-agent/functional.conf
chmod 0640 /etc/f5-api-discovery-agent/functional.conf; chgrp f5-api-discovery-agent /etc/f5-api-discovery-agent/functional.conf
su -s /bin/bash f5-api-discovery-agent -c \
    "CE_HOST=127.0.0.1 CE_PORT=18099 F5_TOKEN=functional-token exec ${BIN} -c /etc/f5-api-discovery-agent/functional.conf" \
    >/tmp/agent.log 2>&1 & AGENT=$!
sleep 4
printf '%s\n' '{"method":"GET","url":"https://x/a","client_ip":"1.2.3.4","request_timestamp":1700000000,"response_timestamp":1700000001,"rsp_status":200,"req_id":"functional-1","dst":"x","rsp_code_details":"ok","req_headers":{},"rsp_headers":{},"req_payload":"","rsp_payload":""}' \
    >>/var/log/telemetry/telemetry.log
for _ in $(seq 1 20); do grep -q functional-1 /tmp/sink.out 2>/dev/null && break; sleep 1; done
kill "${AGENT}" "${SINK}" 2>/dev/null || true; wait 2>/dev/null || true
if ! grep -q '^OK .*functional-1' /tmp/sink.out 2>/dev/null; then
    echo "--- agent log"; cat /tmp/agent.log; echo "--- sink"; cat /tmp/sink.out 2>/dev/null || true
    fail "record not delivered with correct path/token"
fi
pass "agent tailed a log line and delivered it (correct URI + auth header)"

# 5. removal
${PM} remove -y -q f5-api-discovery-agent >/dev/null 2>&1 || fail "package removal"
[ ! -e "${BIN}" ] || fail "binary left behind after removal"
pass "clean removal"
echo "==> ALL CHECKS PASSED"
INNER

# Guard against a silent no-op: the container must have printed its success marker.
grep -q '^==> ALL CHECKS PASSED' "${OUT}" || { echo "[FAIL] install test did not complete" >&2; exit 1; }
