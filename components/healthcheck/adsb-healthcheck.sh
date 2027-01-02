#!/usr/bin/env bash
# Health check for the ADS-B stack. Exits non-zero when a check keeps failing.
#
# A chain is one receiver: an ultrafeeder, the piaware that feeds from it
# and, for a receiver readsb cannot read itself, the decoder it reads.
# ADSB_CHAINS lists them as "<ultrafeeder>:<piaware>[:<decoder>]", separated
# by spaces; the piaware part may be empty. Each chain is checked and reported on its
# own, so an alert names the receiver that has the problem. The chains are
# checked side by side: a receiver that is down does not delay the alert for
# the other one.
#
# Checks per chain: the services are active, ultrafeeder is healthy, the
# readsb message counter increases, and piaware is connected to FlightAware
# and sending.
# Each check is retried for a while, because the check also runs right after
# a rollout while containers are still starting. Every command has its own
# timeout, so a stuck podman or systemctl fails the check instead of hanging
# the service.
set -uo pipefail

retry_seconds="${RETRY_SECONDS:-600}"
message_wait_seconds="${MESSAGE_WAIT_SECONDS:-30}"
chains="${ADSB_CHAINS:-ultrafeeder:piaware}"
notify="${ADSB_NOTIFY:-/usr/local/bin/adsb-notify.sh}"
failures=()

# Ends a command that does not stop by itself ten seconds after its timeout.
limited() {
    local seconds="$1"
    shift
    timeout --kill-after=10 "$seconds" "$@"
}

retry() {
    local deadline=$((SECONDS + retry_seconds))
    until "$@" >/dev/null 2>&1; do
        ((SECONDS >= deadline)) && return 1
        sleep 15
    done
}

service_active() { limited 30 systemctl is-active "$1"; }

ultrafeeder_healthy() {
    [[ "$(limited 60 podman inspect --format '{{.State.Health.Status}}' "$1")" == healthy ]]
}

# Prints the message counter of readsb; fails when it is not a whole number
# (no file yet, no counter in it, or something else than a number).
messages() {
    local count
    count="$(limited 60 podman exec "$1" jq -r .messages /run/readsb/aircraft.json)" || return 1
    [[ "$count" =~ ^[0-9]+$ ]] || return 1
    echo "$count"
}

# A counter that went down means readsb restarted; the next try sees it rise.
messages_increase() {
    local before after
    before="$(messages "$1")" || return 1
    sleep "$message_wait_seconds"
    after="$(messages "$1")" || return 1
    ((10#$after > 10#$before))
}

# The upstream piaware check: connected to FlightAware, messages sent
# recently, web interface listening.
piaware_feeding() { limited 120 podman exec "$1" /scripts/healthcheck.sh; }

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

# Checks one chain and reports its state; returns 1 when a check failed.
check_chain() {
    local ultrafeeder piaware decoder key summary
    IFS=: read -r ultrafeeder piaware decoder <<<"$1"
    # The first receiver keeps the state of the time before there were two.
    key="health-$ultrafeeder"
    [[ "$ultrafeeder" == ultrafeeder ]] && key=health
    failures=()
    [[ -z "$decoder" ]] || check "$decoder.service is active" service_active "$decoder.service"
    check "$ultrafeeder.service is active" service_active "$ultrafeeder.service"
    [[ -z "$piaware" ]] || check "$piaware.service is active" service_active "$piaware.service"
    check "$ultrafeeder is healthy" ultrafeeder_healthy "$ultrafeeder"
    check "readsb message counter of $ultrafeeder increases" messages_increase "$ultrafeeder"
    [[ -z "$piaware" ]] || check "$piaware is connected to FlightAware and feeding" piaware_feeding "$piaware"
    if ((${#failures[@]} > 0)); then
        summary="$(printf '%s; ' "${failures[@]}")"
        echo "ADS-B health check failed: $summary"
        "$notify" "$key" fail "ADS-B health check failed: ${summary%; }"
        return 1
    fi
    "$notify" "$key" ok "ADS-B receiver $ultrafeeder is healthy again."
}

# One background job per chain. Its output is kept and printed in the order
# of ADSB_CHAINS, so the log reads the same as when they ran one by one.
output_dir="$(mktemp -d)"
trap 'rm -rf "$output_dir"' EXIT
jobs=()
number=0
for chain in $chains; do
    check_chain "$chain" >"$output_dir/$number" 2>&1 &
    jobs+=("$!")
    number=$((number + 1))
done
status=0
for number in "${!jobs[@]}"; do
    # Anything but 0 counts, also a job that ended in an unexpected way.
    wait "${jobs[$number]}" || status=1
    cat "$output_dir/$number"
done
((status == 0)) || exit 1
echo "ADS-B stack is healthy."
