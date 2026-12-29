#!/usr/bin/env bash
# Enter the station secrets and store them encrypted for Materia.
#
# Run this yourself in a terminal. Nothing secret is written to disk in clear
# text; the values only pass through memory and the encrypted vault.
#
# Usage:
#   PI_HOST=<address> scripts/set-secrets.sh        all secrets of the first
#                                                   receiver; replaces the file
#   PI_HOST=<address> scripts/set-secrets.sh rx2    adds the secrets of the
#                                                   second receiver and leaves
#                                                   the others as they are
#   scripts/set-secrets.sh feeder-id                gives the first receiver
#                                                   another feeder id
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
vault="$repo/attributes/raspberry-fedora-piaware.enc.yml"
sops="${SOPS:-$repo/.tools/sops}"
piaware_unit="$repo/components/piaware/piaware.container.gotmpl"
pi_host="${PI_HOST:-raspberry-fedora-piaware}"
pi_user="${PI_USER:-tedsluis}"

command -v "$sops" >/dev/null || { echo "sops not found at $sops" >&2; exit 1; }

number='^-?[0-9]{1,3}\.[0-9]+$'
uuid='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'

# Sets $feeder_id: an id the owner enters, or a new one from FlightAware.
ask_feeder_id() {
    read -r -p "Existing FlightAware feeder id (leave empty to request a new one): " feeder_id
    [[ -z "$feeder_id" ]] || return 0
    image="$(sed -n 's/^Image=//p' "$piaware_unit")"
    echo "Requesting a new feeder id from FlightAware via the Pi (about 60 seconds)..."
    # shellcheck disable=SC2029  # the image reference is expanded locally on purpose
    feeder_id="$(ssh -i ~/.ssh/id_rsa -o IdentitiesOnly=yes "$pi_user@$pi_host" \
        "sudo timeout 90 podman run --rm '$image' 2>&1" |
        sed -n 's/.*my feeder ID is \([0-9a-f-]\{36\}\).*/\1/p' | head -n 1 || true)"
    if [[ -z "$feeder_id" ]]; then
        echo "Could not obtain a feeder id." >&2
        exit 1
    fi
    echo
    echo "New feeder id obtained. Claim it with your FlightAware account:"
    echo "  https://flightaware.com/adsb/piaware/claim/$feeder_id"
    echo
}

# Store one value in the encrypted file without touching the other values.
# The value goes through stdin, so it never shows up in a process list.
set_value() {
    local component="$1" name="$2" value="$3"
    printf '"%s"' "$value" |
        "$sops" set --value-stdin "$vault" "[\"components\"][\"$component\"][\"$name\"]"
}

# The second receiver: its own antenna position and its own feeder id.
if [[ "${1:-}" == rx2 ]]; then
    [[ -f "$vault" ]] || { echo "Run this script without arguments first." >&2; exit 1; }
    cd "$repo"
    echo "Position of the antenna of the second receiver."
    read -r -p "Latitude  (leave empty to copy the first receiver): " latitude
    read -r -p "Longitude (leave empty to copy the first receiver): " longitude
    [[ -n "$latitude" ]] || latitude="$("$sops" decrypt --extract '["components"]["ultrafeeder"]["latitude"]' "$vault")"
    [[ -n "$longitude" ]] || longitude="$("$sops" decrypt --extract '["components"]["ultrafeeder"]["longitude"]' "$vault")"
    if ! [[ "$latitude" =~ $number && "$longitude" =~ $number ]]; then
        echo "Latitude and longitude must be decimal numbers." >&2
        exit 1
    fi
    echo "The second receiver needs a feeder id of its own, never the id of the first."
    ask_feeder_id
    if ! [[ "$feeder_id" =~ $uuid ]]; then
        echo "The feeder id does not look like a UUID." >&2
        exit 1
    fi
    if [[ "$feeder_id" == "$("$sops" decrypt --extract '["components"]["piaware"]["feederId"]' "$vault")" ]]; then
        echo "That is the feeder id of the first receiver; each receiver needs its own." >&2
        exit 1
    fi
    set_value ultrafeeder-rx2 latitudeRx2 "$latitude"
    set_value ultrafeeder-rx2 longitudeRx2 "$longitude"
    set_value piaware-rx2 feederIdRx2 "$feeder_id"
    echo "Secrets of the second receiver added to ${vault#"$repo"/}. Commit and push that file."
    exit 0
fi
# Another feeder id for the first receiver, for example to continue an older
# site at FlightAware. The site of the present id stops receiving data.
if [[ "${1:-}" == feeder-id ]]; then
    [[ -f "$vault" ]] || { echo "Run this script without arguments first." >&2; exit 1; }
    cd "$repo"
    read -r -p "Feeder id for the first receiver: " feeder_id
    if ! [[ "$feeder_id" =~ $uuid ]]; then
        echo "The feeder id does not look like a UUID." >&2
        exit 1
    fi
    other="$("$sops" decrypt --extract '["components"]["piaware-rx2"]["feederIdRx2"]' "$vault" 2>/dev/null || true)"
    if [[ "$feeder_id" == "$other" ]]; then
        echo "That is the feeder id of the second receiver; each receiver needs its own." >&2
        exit 1
    fi
    set_value piaware feederId "$feeder_id"
    echo "Feeder id of the first receiver changed in ${vault#"$repo"/}. Commit and push that file,"
    echo "wait for the rollout, then run on the Pi: sudo systemctl restart piaware"
    exit 0
fi
[[ -z "${1:-}" ]] || { echo "Unknown argument $1; use no argument, rx2 or feeder-id." >&2; exit 1; }

read -r -p "Latitude  (decimal degrees, e.g. 52.12345): " latitude
read -r -p "Longitude (decimal degrees, e.g. 5.12345):  " longitude
if ! [[ "$latitude" =~ $number && "$longitude" =~ $number ]]; then
    echo "Latitude and longitude must be decimal numbers." >&2
    exit 1
fi

ask_feeder_id
if ! [[ "$feeder_id" =~ $uuid ]]; then
    echo "The feeder id does not look like a UUID." >&2
    exit 1
fi

mkdir -p "$(dirname "$vault")"
cd "$repo"
read -r -p "ntfy topic URL for alerts (e.g. https://ntfy.sh/<long-random-topic>): " ntfy_url
if ! [[ "$ntfy_url" =~ ^https://[^[:space:]]+$ ]]; then
    echo "The ntfy URL must start with https://" >&2
    exit 1
fi

printf 'components:\n  ultrafeeder:\n    latitude: "%s"\n    longitude: "%s"\n  piaware:\n    feederId: "%s"\n  healthcheck:\n    ntfyUrl: "%s"\n' \
    "$latitude" "$longitude" "$feeder_id" "$ntfy_url" |
    "$sops" encrypt --filename-override "$vault" --input-type yaml --output-type yaml /dev/stdin >"$vault.tmp"
mv "$vault.tmp" "$vault"
echo "Encrypted secrets written to ${vault#"$repo"/}. Commit and push that file."
