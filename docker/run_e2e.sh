#!/usr/bin/env bash
# ==============================================================================
# docker/run_e2e.sh
# End-to-end Docker validation of the agent: sample segments -> agent -> mock CE.
#
# Architecture:
#   e2e-runner        (writes sample .seg.json files, later asserts)
#       └──[shared volume: telemetry-nfs]──▶
#   fluentbit-shipper (UBI9 + the RPM built from packaging/agent, tails .seg.json)
#       └──[HTTP]──▶
#   mock-ce           (Python, validates 13-field CE schema; /stats /records)
#
# Usage:
#   ./docker/run_e2e.sh              # full run
#   ./docker/run_e2e.sh --build-only # just build images
#   ./docker/run_e2e.sh --no-rebuild # skip image rebuild
# ==============================================================================
set -euo pipefail
IFS=$'\n\t'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMPOSE_FILE="${SCRIPT_DIR}/docker-compose.yml"

BUILD_ONLY=0
NO_REBUILD=0
for arg in "$@"; do
    case "${arg}" in
        --build-only) BUILD_ONLY=1 ;;
        --no-rebuild) NO_REBUILD=1 ;;
        -h|--help)
            echo "Usage: $0 [--build-only] [--no-rebuild]"
            exit 0
            ;;
    esac
done

log() { printf '\n\033[1;34m%s\033[0m\n' "$*"; }
pass() { printf '\033[1;32m[PASS] %s\033[0m\n' "$*"; }
fail() { printf '\033[1;31m[FAIL] %s\033[0m\n' "$*" >&2; }

# shellcheck disable=SC2329  # invoked via trap
cleanup() {
    log "=== Cleaning up Docker containers ==="
    docker compose -f "${COMPOSE_FILE}" down --remove-orphans --volumes 2>/dev/null || true
}
trap cleanup EXIT

# ── Step 1: Build Docker images ───────────────────────────────────────────────
if [ "${NO_REBUILD}" -eq 0 ]; then
    log "=== [STEP 1] Building Docker images ==="
    docker compose -f "${COMPOSE_FILE}" build \
        --build-arg BUILDKIT_INLINE_CACHE=1
    pass "All Docker images built successfully"
fi

if [ "${BUILD_ONLY}" -eq 1 ]; then
    pass "Build-only mode — exiting"
    exit 0
fi

# ── Step 2: Tear down any leftover state ─────────────────────────────────────
log "=== [STEP 2] Tearing down any previous E2E state ==="
docker compose -f "${COMPOSE_FILE}" down --remove-orphans --volumes 2>/dev/null || true

# ── Step 3: Start mock-ce and fluentbit-shipper (background) ─────────────────
log "=== [STEP 2] Starting mock-ce and fluentbit-shipper ==="
docker compose -f "${COMPOSE_FILE}" up -d mock-ce fluentbit-shipper

# ── Step 4: Run the E2E runner ────────────────────────────────────────────────
log "=== [STEP 3] Running E2E test runner ==="
docker compose -f "${COMPOSE_FILE}" run --rm e2e-runner
RUNNER_EXIT=$?

# ── Step 6: Collect logs on failure ───────────────────────────────────────────
if [ "${RUNNER_EXIT}" -ne 0 ]; then
    fail "E2E runner exited with code ${RUNNER_EXIT}"
    log "=== Diagnostic: fluentbit-shipper logs ==="
    docker compose -f "${COMPOSE_FILE}" logs fluentbit-shipper | tail -60
    log "=== Diagnostic: mock-ce logs ==="
    docker compose -f "${COMPOSE_FILE}" logs mock-ce | tail -30
    exit "${RUNNER_EXIT}"
fi

pass "=== All E2E Docker tests PASSED ==="
exit 0
