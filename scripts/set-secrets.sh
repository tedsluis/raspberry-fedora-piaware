#!/usr/bin/env bash
# Enter the station secrets and store them encrypted for Materia.
#
# Run this yourself in a terminal. Nothing secret is written to disk in clear
# text; the values only pass through memory and the encrypted vault.
#
# Usage: PI_HOST=<address> scripts/set-secrets.sh
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
vault="$repo/attributes/raspberry-fedora-piaware.enc.yml"
sops="${SOPS:-$repo/.tools/sops}"
piaware_unit="$repo/components/piaware/piaware.container.gotmpl"
pi_host="${PI_HOST:-raspberry-fedora-piaware}"
pi_user="${PI_USER:-tedsluis}"

command -v "$sops" >/dev/null || { echo "sops not found at $sops" >&2; exit 1; }

read -r -p "Latitude  (decimal degrees, e.g. 52.12345): " latitude
read -r -p "Longitude (decimal degrees, e.g. 5.12345):  " longitude
number='^-?[0-9]{1,3}\.[0-9]+$'
if ! [[ "$latitude" =~ $number && "$longitude" =~ $number ]]; then
    echo "Latitude and longitude must be decimal numbers." >&2
    exit 1
fi

read -r -p "Existing FlightAware feeder id (leave empty to request a new one): " feeder_id
if [[ -z "$feeder_id" ]]; then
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
fi
uuid='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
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
