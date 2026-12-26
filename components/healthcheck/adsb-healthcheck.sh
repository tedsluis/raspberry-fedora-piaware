#!/usr/bin/env bash
# Health check for the ADS-B stack. Exits non-zero when a check keeps failing.
#
# Checks: both services are active, ultrafeeder is healthy, the readsb message
# counter increases, and piaware is connected to FlightAware and sending.
# Each check is retried for a while, because the check also runs right after
# a rollout while containers are still starting. Every podman call has its own
# timeout, so a stuck podman fails the check instead of hanging the service.
set -uo pipefail

retry_seconds="${RETRY_SECONDS:-600}"
failures=()

retry() {
    local deadline=$((SECONDS + retry_seconds))
    until "$@" >/dev/null 2>&1; do
        ((SECONDS >= deadline)) && return 1
        sleep 15
    done
}

ultrafeeder_healthy() {
    [[ "$(timeout 60 podman inspect --format '{{.State.Health.Status}}' ultrafeeder)" == healthy ]]
}

messages() { timeout 60 podman exec ultrafeeder jq -r .messages /run/readsb/aircraft.json; }

messages_increase() {
    local before after
    before="$(messages)" || return 1
    sleep 30
    after="$(messages)" || return 1
    ((after > before))
}

# The upstream piaware check: connected to FlightAware, messages sent
# recently, web interface listening.
piaware_feeding() { timeout 120 podman exec piaware /scripts/healthcheck.sh; }

check() {
    local description="$1"
    shift
    if retry "$@"; then
        echo "ok: $description"
    else
        echo "FAILED: $description"
        failures+=("$description")
    fi
}

check "ultrafeeder.service is active" systemctl is-active ultrafeeder.service
check "piaware.service is active" systemctl is-active piaware.service
check "ultrafeeder is healthy" ultrafeeder_healthy
check "readsb message counter increases" messages_increase
check "piaware is connected to FlightAware and feeding" piaware_feeding

notify=/usr/local/bin/adsb-notify.sh
if ((${#failures[@]} > 0)); then
    summary="$(printf '%s; ' "${failures[@]}")"
    echo "ADS-B health check failed: $summary"
    "$notify" health fail "ADS-B health check failed: ${summary%; }"
    exit 1
fi
"$notify" health ok "ADS-B stack is healthy again."
echo "ADS-B stack is healthy."
