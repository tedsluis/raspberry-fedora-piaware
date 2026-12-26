#!/usr/bin/env bash
# Send an ntfy notification when the state of a check changes.
#
# Usage: adsb-notify.sh <key> ok|fail <message>
#
# A message is sent when <key> goes from ok to fail, and once more when it
# recovers. While it keeps failing, a reminder is sent once a day; other
# repeated failures stay silent. Without NTFY_URL nothing is sent.
set -uo pipefail

key="$1" state="$2" message="$3"
state_dir=/var/lib/adsb-healthcheck
state_file="$state_dir/$key.state"
sent_file="$state_dir/$key.sent"
remind_seconds="${REMIND_SECONDS:-86400}"
mkdir -p "$state_dir"

previous=ok
[[ -r "$state_file" ]] && previous="$(<"$state_file")"
echo "$state" >"$state_file"

reminder=false
if [[ "$state" == "$previous" ]]; then
    [[ "$state" == fail ]] || exit 0
    last_sent=0
    [[ -e "$sent_file" ]] && last_sent="$(stat -c %Y "$sent_file")"
    (($(date +%s) - last_sent >= remind_seconds)) || exit 0
    reminder=true
fi

if [[ -z "${NTFY_URL:-}" ]]; then
    echo "notify: NTFY_URL is not set, not sending: $message"
    exit 0
fi

if [[ "$reminder" == true ]]; then
    title="$(hostname): still a problem" priority=default tags=warning
elif [[ "$state" == fail ]]; then
    title="$(hostname): problem" priority=high tags=warning
else
    title="$(hostname): recovered" priority=default tags=white_check_mark
fi

if curl -fsS --max-time 20 --retry 3 -o /dev/null \
    -H "Title: $title" -H "Priority: $priority" -H "Tags: $tags" \
    -d "$message" "$NTFY_URL"; then
    echo "notify: sent ($state): $message"
    touch "$sent_file"
else
    echo "notify: sending failed; will retry on the next run"
    echo "$previous" >"$state_file"
fi
