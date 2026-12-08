#!/usr/bin/env python3
"""
docker/mock_ce_entrypoint.py
Extended Mock CE server for the Docker E2E test.

Adds on top of mock_ce_server.py:
  GET /stats        — aggregated counters (records_ok, records_bad, auth_failed, wrong_path, client_cert_subjects)
  GET /records?n=N  — last N received records
  POST /reset       — clear all state between test modes

Auth: validates x-volterra-apisec-auth-token header against EXPECTED_TOKEN env var.

The 13-field F5 XC schema validation is re-used verbatim from mock_ce_server.py.
"""

import base64
import json
import os
import ssl
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

EXPECTED_TOKEN = os.environ.get("EXPECTED_TOKEN", "")
VERIFY_SCHEMA   = os.environ.get("MOCK_CE_VERIFY_SCHEMA", "true").lower() == "true"
LISTEN_PORT     = int(os.environ.get("MOCK_CE_PORT", "8080"))
TLS_CERT        = os.environ.get("MOCK_CE_TLS_CERT", "")
TLS_KEY         = os.environ.get("MOCK_CE_TLS_KEY", "")
TLS_CA          = os.environ.get("MOCK_CE_TLS_CA", "")   # for mTLS client verification

def _parse_json_body(text: str) -> list:
    """
    Parse a JSON body in any of:
      - JSON array:    [{...}, ...]
      - Single object: {...}
      - NDJSON lines:  {...}\\n{...}
      - json_stream:   {...}{...}   (Fluent Bit concatenated objects)
    Returns a list of parsed dicts.
    """
    text = text.strip()
    if text.startswith("["):
        parsed = json.loads(text)
        return parsed if isinstance(parsed, list) else [parsed]

    # Use json.JSONDecoder to consume concatenated objects or NDJSON
    decoder = json.JSONDecoder()
    records = []
    idx = 0
    while idx < len(text):
        # Skip whitespace and newlines between objects
        while idx < len(text) and text[idx] in " \t\r\n":
            idx += 1
        if idx >= len(text):
            break
        obj, end_idx = decoder.raw_decode(text, idx)
        records.append(obj)
        idx = end_idx
    return records


REQUIRED_FIELDS = {
    "method":              str,
    "url":                 str,
    "client_ip":           str,
    "request_timestamp":   int,
    "response_timestamp":  int,
    "rsp_status":          int,
    "req_id":              str,
    "dst":                 str,
    "rsp_code_details":    str,
    "req_headers":         dict,
    "rsp_headers":         dict,
    "req_payload":         str,
    "rsp_payload":         str,
}

_lock             = threading.Lock()
_records_ok       = 0
_records_bad      = 0
_auth_failed      = 0
_wrong_path       = 0
_all_records: list = []
_client_cert_subjects: list = []


def _reset_state():
    global _records_ok, _records_bad, _auth_failed, _wrong_path, _all_records, _client_cert_subjects
    _records_ok = 0
    _records_bad = 0
    _auth_failed = 0
    _wrong_path = 0
    _all_records = []
    _client_cert_subjects = []


def _validate(rec: dict) -> bool:
    if not isinstance(rec, dict):
        return False
    for key, typ in REQUIRED_FIELDS.items():
        if key not in rec or not isinstance(rec[key], typ):
            return False
    try:
        if rec["req_payload"]:
            base64.b64decode(rec["req_payload"], validate=True)
        if rec["rsp_payload"]:
            base64.b64decode(rec["rsp_payload"], validate=True)
    except Exception:
        return False
    return True


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass  # suppress default per-request logging

    def _send_json(self, code: int, obj):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _client_subject(self):
        """Extract peer cert CN when running under mTLS."""
        try:
            cert = self.connection.getpeercert()
            if cert:
                for field in cert.get("subject", []):
                    for k, v in field:
                        if k == "commonName":
                            return v
        except Exception:
            pass
        return None

    def do_GET(self):
        path = urlparse(self.path).path
        qs   = parse_qs(urlparse(self.path).query)

        if path == "/stats":
            with _lock:
                self._send_json(200, {
                    "records_ok":           _records_ok,
                    "records_bad":          _records_bad,
                    "auth_failed":          _auth_failed,
                    "wrong_path":           _wrong_path,
                    "client_cert_subjects": list(set(_client_cert_subjects)),
                })
        elif path == "/records":
            n = int(qs.get("n", ["50"])[0])
            with _lock:
                self._send_json(200, _all_records[-n:])
        elif path == "/health":
            self._send_json(200, {"status": "ok"})
        else:
            self.send_response(404)
            self.end_headers()

    def do_POST(self):
        global _records_ok, _records_bad, _auth_failed, _wrong_path

        path        = urlparse(self.path).path
        content_len = int(self.headers.get("Content-Length", "0"))
        raw         = self.rfile.read(content_len) if content_len > 0 else b""

        # Reset endpoint (no auth required — test harness internal)
        if path == "/reset":
            with _lock:
                _reset_state()
            self._send_json(200, {"status": "reset"})
            return

        # Token authentication
        if EXPECTED_TOKEN:
            token = self.headers.get("x-volterra-apisec-auth-token", "")
            if token != EXPECTED_TOKEN:
                with _lock:
                    _auth_failed += 1
                self.send_response(401)
                self.end_headers()
                return

        # Route guard
        if path != "/logs/third_party_application/access":
            with _lock:
                _wrong_path += 1
            self.send_response(404)
            self.end_headers()
            return

        # Parse body — accept:
        #   JSON array:    [{...}, {...}]
        #   Single object: {...}
        #   NDJSON:        {...}\n{...}          (one object per line)
        #   json_stream:   {...}{...}{...}        (Fluent Bit concatenated objects)
        try:
            records = _parse_json_body(raw.decode("utf-8"))
        except Exception as exc:
            print(f"[mock-ce] JSON parse error: {exc}", flush=True)
            with _lock:
                _records_bad += 1
            self.send_response(400)
            self.end_headers()
            return

        good = 0
        bad  = 0
        if VERIFY_SCHEMA:
            for r in records:
                if _validate(r):
                    good += 1
                else:
                    bad += 1
        else:
            good = len(records)

        subj = self._client_subject()

        with _lock:
            _records_ok  += good
            _records_bad += bad
            _all_records.extend(r for r in records if (not VERIFY_SCHEMA or _validate(r)))
            if subj:
                _client_cert_subjects.append(subj)

        status = 200 if bad == 0 else 422
        self._send_json(status, {"status": "ok" if bad == 0 else "schema_error"})


def main():
    srv = ThreadingHTTPServer(("0.0.0.0", LISTEN_PORT), Handler)

    if TLS_CERT and TLS_KEY:
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.load_cert_chain(certfile=TLS_CERT, keyfile=TLS_KEY)
        if TLS_CA:
            ctx.load_verify_locations(TLS_CA)
            ctx.verify_mode = ssl.CERT_REQUIRED
        srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
        print(f"Mock CE listening on 0.0.0.0:{LISTEN_PORT} (mTLS)", flush=True)
    else:
        print(f"Mock CE listening on 0.0.0.0:{LISTEN_PORT} (plain HTTP)", flush=True)

    srv.serve_forever()


if __name__ == "__main__":
    main()
