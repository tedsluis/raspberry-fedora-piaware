#!/usr/bin/env bash
# Health check for the ADS-B stack. Exits non-zero when a check keeps failing.
#
# A chain is one receiver: an ultrafeeder and the piaware that feeds from it.
# ADSB_CHAINS lists them as "<ultrafeeder>:<piaware>", separated by spaces;
# the piaware part may be empty. Each chain is checked and reported on its
# own, so an alert names the receiver that has the problem.
#
# Checks per chain: both services are active, ultrafeeder is healthy, the
# readsb message counter increases, and piaware is connected to FlightAware
# and sending.
# Each check is retried for a while, because the check also runs right after
# a rollout while containers are still starting. Every podman call has its own
# timeout, so a stuck podman fails the check instead of hanging the service.
set -uo pipefail

retry_seconds="${RETRY_SECONDS:-600}"
chains="${ADSB_CHAINS:-ultrafeeder:piaware}"
failures=()

retry() {
    local deadline=$((SECONDS + retry_seconds))
    until "$@" >/dev/null 2>&1; do
        ((SECONDS >= deadline)) && return 1
        sleep 15
    done
}

ultrafeeder_healthy() {
    [[ "$(timeout 60 podman inspect --format '{{.State.Health.Status}}' "$1")" == healthy ]]
}

messages() { timeout 60 podman exec "$1" jq -r .messages /run/readsb/aircraft.json; }

messages_increase() {
    local before after
    before="$(messages "$1")" || return 1
    sleep 30
    after="$(messages "$1")" || return 1
    ((after > before))
}

# The upstream piaware check: connected to FlightAware, messages sent
# recently, web interface listening.
piaware_feeding() { timeout 120 podman exec "$1" /scripts/healthcheck.sh; }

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

notify=/usr/local/bin/adsb-notify.sh
status=0
for chain in $chains; do
    ultrafeeder="${chain%%:*}"
    piaware="${chain#*:}"
    # The first receiver keeps the state of the time before there were two.
    key="health-$ultrafeeder"
    [[ "$ultrafeeder" == ultrafeeder ]] && key=health
    failures=()
    check "$ultrafeeder.service is active" systemctl is-active "$ultrafeeder.service"
    [[ -z "$piaware" ]] || check "$piaware.service is active" systemctl is-active "$piaware.service"
    check "$ultrafeeder is healthy" ultrafeeder_healthy "$ultrafeeder"
    check "readsb message counter of $ultrafeeder increases" messages_increase "$ultrafeeder"
    [[ -z "$piaware" ]] || check "$piaware is connected to FlightAware and feeding" piaware_feeding "$piaware"
    if ((${#failures[@]} > 0)); then
        summary="$(printf '%s; ' "${failures[@]}")"
        echo "ADS-B health check failed: $summary"
        "$notify" "$key" fail "ADS-B health check failed: ${summary%; }"
        status=1
    else
        "$notify" "$key" ok "ADS-B receiver $ultrafeeder is healthy again."
    fi
done
((status == 0)) || exit 1
echo "ADS-B stack is healthy."
