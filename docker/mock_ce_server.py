#!/usr/bin/env python3
"""
mock_ce_server.py — Mock F5 Distributed Cloud Customer Edge (CE) & Central Collector
receiver for live end-to-end and failure-injection qualification.

Supports:
  - Receiving JSON array batches ([{...}, ...]) or single JSON objects ({...})
    on POST /logs/third_party_application/access or POST /telemetry.
  - Strict validation of the 13-field F5 XC telemetry schema and RFC 4648 Base64
    payload decoding (MOCK_CE_VERIFY_SCHEMA=true).
  - Dynamic fault injection via POST /_admin/fault:
      {"status_code": 200, "delay_ms": 0}
      {"status_code": 503, "delay_ms": 500}
      {"status_code": 429, "delay_ms": 0}
  - Metrics summary via GET /_admin/stats.
"""

import argparse
import base64
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
import ssl
import threading
import time

REQUIRED_13_FIELDS = {
    "method": str,
    "url": str,
    "client_ip": str,
    "request_timestamp": int,
    "response_timestamp": int,
    "rsp_status": int,
    "req_id": str,
    "dst": str,
    "rsp_code_details": str,
    "req_headers": dict,
    "rsp_headers": dict,
    "req_payload": str,
    "rsp_payload": str,
}


class ReceiverState:
    def __init__(self, verify_schema: bool = True):
        self.lock = threading.Lock()
        self.verify_schema = verify_schema
        self.status_code = 200
        self.delay_ms = 0
        self.batches_received = 0
        self.records_received = 0
        self.schema_errors = 0
        self.last_records = []


STATE = ReceiverState(
    verify_schema=os.environ.get("MOCK_CE_VERIFY_SCHEMA", "true").lower() == "true"
)


def validate_record(rec: dict) -> bool:
    if not isinstance(rec, dict):
        return False
    for key, expected_type in REQUIRED_13_FIELDS.items():
        if key not in rec or not isinstance(rec[key], expected_type):
            return False
    try:
        if rec["req_payload"]:
            base64.b64decode(rec["req_payload"], validate=True)
        if rec["rsp_payload"]:
            base64.b64decode(rec["rsp_payload"], validate=True)
    except Exception:
        return False
    return True


class MockCEHandler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass

    def do_GET(self):
        if self.path == "/_admin/stats":
            with STATE.lock:
                body = json.dumps({
                    "batches_received": STATE.batches_received,
                    "records_received": STATE.records_received,
                    "schema_errors": STATE.schema_errors,
                    "status_code": STATE.status_code,
                    "delay_ms": STATE.delay_ms,
                    "last_records": STATE.last_records[-5:],
                }).encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        else:
            self.send_response(404)
            self.end_headers()

    def do_POST(self):
        content_len = int(self.headers.get("Content-Length", "0"))
        raw_body = self.rfile.read(content_len) if content_len > 0 else b""

        if self.path == "/_admin/fault":
            cfg = json.loads(raw_body.decode("utf-8"))
            with STATE.lock:
                STATE.status_code = int(cfg.get("status_code", 200))
                STATE.delay_ms = int(cfg.get("delay_ms", 0))
            self.send_response(200)
            self.end_headers()
            return

        if self.path in ("/logs/third_party_application/access", "/telemetry"):
            with STATE.lock:
                delay_ms = STATE.delay_ms
                sim_status = STATE.status_code

            if delay_ms > 0:
                time.sleep(delay_ms / 1000.0)

            try:
                parsed = json.loads(raw_body.decode("utf-8"))
                records = parsed if isinstance(parsed, list) else [parsed]
            except Exception:
                with STATE.lock:
                    STATE.schema_errors += 1
                self.send_response(400)
                self.end_headers()
                return

            bad = 0
            if STATE.verify_schema:
                for r in records:
                    if not validate_record(r):
                        bad += 1

            with STATE.lock:
                STATE.batches_received += 1
                if sim_status == 200 and bad == 0:
                    STATE.records_received += len(records)
                    STATE.last_records.extend(records[-2:])
                    STATE.last_records = STATE.last_records[-10:]
                STATE.schema_errors += bad

            resp = b'{"status":"ok"}'
            self.send_response(sim_status if bad == 0 else 422)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(resp)))
            self.end_headers()
            self.wfile.write(resp)
        else:
            self.send_response(404)
            self.end_headers()


def main():
    parser = argparse.ArgumentParser(description="Mock F5 CE / Central Collector Server")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=18093)
    parser.add_argument("--cert", default=None, help="Optional TLS server certificate PEM")
    parser.add_argument("--key", default=None, help="Optional TLS server private key PEM")
    args = parser.parse_args()

    srv = ThreadingHTTPServer((args.host, args.port), MockCEHandler)
    if args.cert and args.key:
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.load_cert_chain(certfile=args.cert, keyfile=args.key)
        srv.socket = ctx.wrap_socket(srv.socket, server_side=True)

    print(f"Mock CE listening on {args.host}:{args.port} (verify_schema={STATE.verify_schema})")
    srv.serve_forever()


if __name__ == "__main__":
    main()

