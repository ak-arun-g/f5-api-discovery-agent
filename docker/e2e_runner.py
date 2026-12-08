#!/usr/bin/env python3
"""
docker/e2e_runner.py
E2E test runner that runs inside the f5-e2e-runner container.

Steps:
  1. Wait for Mock CE to be ready.
  2. Write 3 sample CE-format telemetry segments (*.seg.json) to the shared
     volume that the agent tails (stand-in for any upstream producer).
  3. Wait up to 30 s for the agent to ship all 3 records to mock-ce.
  4. Assert the 13-field CE schema, redaction, body base64 encoding, and
     no schema errors.
"""

import base64
import json
import os
import sys
import time
import urllib.error
import urllib.request

TELEMETRY_DIR = os.environ.get("TELEMETRY_DIR", "/mnt/telemetry")
MOCK_CE_HOST  = os.environ.get("MOCK_CE_HOST", "mock-ce")
MOCK_CE_PORT  = os.environ.get("MOCK_CE_PORT", "8080")
F5_TOKEN      = os.environ.get("F5_TOKEN", "F5-XC-E2E-SYNTHETIC-APISEC-TOKEN-2026")

CE_BASE       = f"http://{MOCK_CE_HOST}:{MOCK_CE_PORT}"

ACME_HOST   = "acme.bank.internal:8443"


def log(msg: str):
    print(msg, flush=True)


def http_request(url: str, method: str = "GET", data: bytes | None = None,
                 headers: dict | None = None) -> tuple[int, bytes]:
    req = urllib.request.Request(url, data=data, method=method, headers=headers or {})
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            return resp.status, resp.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()


def wait_for(url: str, label: str, timeout: int = 60):
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            code, _ = http_request(url)
            if code < 500:
                log(f"  [READY] {label} ({url})")
                return
        except Exception:
            pass
        time.sleep(1)
    raise RuntimeError(f"Timeout waiting for {label} at {url}")


def reset_mock_ce():
    code, _ = http_request(f"{CE_BASE}/reset", method="POST", data=b"")
    assert code == 200, f"Reset failed: {code}"
    log("  [OK] mock-ce state reset")


def _record(method, path, req_body, rsp_body, status, req_id, req_hdrs, rsp_hdrs=None):
    """Build one 13-field CE-format record (as an upstream producer would emit)."""
    now = int(time.time())
    b64 = lambda b: base64.b64encode(b).decode() if b else ""
    return {
        "method": method,
        "url": f"https://{ACME_HOST}{path}",
        "client_ip": "203.0.113.42",
        "request_timestamp": now,
        "response_timestamp": now,
        "rsp_status": status,
        "req_id": req_id,
        "dst": ACME_HOST,
        "rsp_code_details": "via_upstream",
        "req_headers": req_hdrs,
        "rsp_headers": rsp_hdrs or {"content-type": "application/json"},
        "req_payload": b64(req_body),
        "rsp_payload": b64(rsp_body),
    }


def send_traffic():
    """Drop 3 sample telemetry segments into the shared volume the agent tails."""
    log("\n=== Writing sample telemetry segments to the shared volume ===")
    out_dir = os.path.join(TELEMETRY_DIR, "e2e-host")
    os.makedirs(out_dir, exist_ok=True)

    records = [
        _record("POST", "/v1/acme/transfer",
                b'{"from_acc":"100200300","to_acc":"400500600","amount":12500.50}',
                b'{"status":"ok"}', 200, "e2e-req-001",
                {"content-type": "application/json", "authorization": "[REDACTED]",
                 "cookie": "[REDACTED]"}),
        _record("POST", "/v1/acme/beneficiary",
                b"ben_name=Jane+Doe&ifsc=HDFC0001234&account=9988776655",
                b'{"status":"created"}', 201, "e2e-req-002",
                {"content-type": "application/x-www-form-urlencoded", "x-api-key": "[REDACTED]"}),
        _record("GET", "/v1/acme/accounts?customer_id=8844", b"",
                b'{"accounts":[]}', 200, "e2e-req-003",
                {"accept": "application/json", "authorization": "[REDACTED]"}),
    ]
    for i, rec in enumerate(records, 1):
        tmp = os.path.join(out_dir, f"seg-{i}.tmp")
        final = os.path.join(out_dir, f"seg-{i}.seg.json")
        with open(tmp, "w") as fh:
            fh.write(json.dumps(rec) + "\n")
        os.rename(tmp, final)  # atomic publish, matches the *.seg.json tail glob
        log(f"  wrote {final}")
    log("  [OK] 3 records published")


def wait_for_records(expected: int = 3, timeout: int = 30) -> dict:
    log(f"\n=== Waiting up to {timeout}s for {expected} records to arrive at mock-ce ===")
    deadline = time.time() + timeout
    stats = {}
    while time.time() < deadline:
        try:
            _, body = http_request(f"{CE_BASE}/stats")
            stats = json.loads(body)
            if stats.get("records_ok", 0) >= expected:
                log(f"  [OK] mock-ce /stats: {stats}")
                return stats
        except Exception as exc:
            log(f"  [WAIT] /stats poll failed: {exc}")
        time.sleep(1)
    log(f"  [TIMEOUT] Last stats: {stats}")
    return stats


def assert_records():
    log("\n=== Asserting 13-field CE format of received records ===")
    _, body = http_request(f"{CE_BASE}/records?n=50")
    records = json.loads(body)
    log(f"  Received {len(records)} total records")

    # Build index by req_id where available; fall back to URL path
    by_id = {}
    for r in records:
        rid = r.get("req_id", "")
        if rid:
            by_id[rid] = r

    errors = []

    def check(cond: bool, msg: str):
        if not cond:
            errors.append(msg)

    REQUIRED_FIELDS = [
        "method", "url", "client_ip", "request_timestamp", "response_timestamp",
        "rsp_status", "req_id", "dst", "rsp_code_details",
        "req_headers", "rsp_headers", "req_payload", "rsp_payload",
    ]

    for r in records:
        rid = r.get("req_id", "<unknown>")
        for f in REQUIRED_FIELDS:
            check(f in r, f"Record {rid} missing field '{f}'")

        # Payloads must be empty string or valid base64
        for pfield in ("req_payload", "rsp_payload"):
            val = r.get(pfield, "")
            if val:
                try:
                    base64.b64decode(val, validate=True)
                except Exception:
                    errors.append(f"Record {rid} field '{pfield}' is not valid base64: {val!r}")

        # Sensitive headers must be redacted
        for hdr in ("authorization", "cookie", "x-api-key"):
            req_hdrs = {k.lower(): v for k, v in (r.get("req_headers") or {}).items()}
            if hdr in req_hdrs:
                check(req_hdrs[hdr] == "[REDACTED]",
                      f"Record {rid}: req_headers[{hdr!r}] not redacted: {req_hdrs[hdr]!r}")

        rsp_hdrs = {k.lower(): v for k, v in (r.get("rsp_headers") or {}).items()}
        if "set-cookie" in rsp_hdrs:
            check(rsp_hdrs["set-cookie"] == "[REDACTED]",
                  f"Record {rid}: rsp_headers[set-cookie] not redacted")

    if errors:
        log("\n  [FAIL] Assertion errors:")
        for e in errors:
            log(f"    - {e}")
        return False

    log("  [PASS] All 13 required fields present in every record")
    log("  [PASS] All base64 payload fields are valid")
    log("  [PASS] All sensitive headers are redacted")
    return True


def main() -> int:
    log("=== F5 API Discovery Agent — Docker E2E Validation ===")
    log(f"  Telemetry dir: {TELEMETRY_DIR}")
    log(f"  Mock CE: {CE_BASE}")

    # Wait for services
    wait_for(f"{CE_BASE}/health", "Mock CE", timeout=30)

    reset_mock_ce()
    send_traffic()

    stats = wait_for_records(expected=3, timeout=30)

    # Core assertions
    ok = True

    if stats.get("records_ok", 0) < 3:
        log(f"\n  [FAIL] Expected >= 3 records_ok, got: {stats}")
        ok = False

    if stats.get("records_bad", 0) != 0:
        log(f"\n  [FAIL] Expected 0 records_bad, got: {stats}")
        ok = False

    if stats.get("auth_failed", 0) != 0:
        log(f"\n  [FAIL] Expected 0 auth_failed, got: {stats}")
        ok = False

    if stats.get("wrong_path", 0) != 0:
        log(f"\n  [FAIL] Expected 0 wrong_path, got: {stats}")
        ok = False

    schema_ok = assert_records()

    if ok and schema_ok:
        log("\n=== [PASS] All E2E validations passed — logs shipped in CE accepted format ===")
        return 0
    else:
        log("\n=== [FAIL] E2E validation FAILED — see errors above ===")
        return 1


if __name__ == "__main__":
    sys.exit(main())
