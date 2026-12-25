#!/usr/bin/env bash
# Health check for the ADS-B stack. Exits non-zero when a check keeps failing.
#
# Checks: both services are active, ultrafeeder is healthy, the readsb message
# counter increases, and piaware is connected to FlightAware and sending.
# Each check is retried for a while, because the check also runs right after
# a rollout while containers are still starting.
set -uo pipefail

retry_seconds="${RETRY_SECONDS:-600}"
state_dir=/var/lib/adsb-healthcheck
failures=()

retry() {
    local deadline=$((SECONDS + retry_seconds))
    until "$@" >/dev/null 2>&1; do
        ((SECONDS >= deadline)) && return 1
        sleep 15
    done
}

ultrafeeder_healthy() {
    [[ "$(podman inspect --format '{{.State.Health.Status}}' ultrafeeder)" == healthy ]]
}

messages() { podman exec ultrafeeder jq -r .messages /run/readsb/aircraft.json; }

messages_increase() {
    local before after
    before="$(messages)" || return 1
    sleep 30
    after="$(messages)" || return 1
    ((after > before))
}

# The upstream piaware check: connected to FlightAware, messages sent
# recently, web interface listening.
piaware_feeding() { podman exec piaware /scripts/healthcheck.sh; }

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

mkdir -p "$state_dir"
if ((${#failures[@]} > 0)); then
    printf '%s\n' "${failures[@]}" >"$state_dir/failed"
    echo "ADS-B health check failed: ${failures[*]}"
    exit 1
fi
rm -f "$state_dir/failed"
echo "ADS-B stack is healthy."
