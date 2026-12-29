#!/usr/bin/env bash
# Start a Fedora 45 systemd container and run the integration test inside it.
# Works on a GitHub arm64 runner and on a workstation (needs rootful podman).
#
# Usage: ci/run-integration.sh [ci|ci-dual]    ci-dual runs both receivers
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
host="${1:-ci}"
name=piaware-ci
image=localhost/piaware-ci:latest

cleanup() {
    sudo podman rm -f -v "$name" >/dev/null 2>&1 || true
    sudo podman volume rm -f "$name-containers" >/dev/null 2>&1 || true
}
trap cleanup EXIT
cleanup

sudo podman build -q --pull=newer -t "$image" -f "$repo/ci/Containerfile" "$repo/ci"
sudo podman run -d --name "$name" --privileged --systemd=always \
    --security-opt label=disable \
    -v "$repo":/src:ro \
    -v "$name-containers":/var/lib/containers \
    "$image" >/dev/null

# Wait for systemd, then run the test as a transient unit so that nested
# containers get a proper cgroup.
for _ in $(seq 1 60); do
    state="$(sudo podman exec "$name" systemctl is-system-running 2>/dev/null || true)"
    [[ "$state" == running || "$state" == degraded ]] && break
    sleep 2
done
[[ "$state" == running || "$state" == degraded ]] || {
    echo "FAILED: systemd in the test host did not come up (state: ${state:-none})" >&2
    exit 1
}
sudo podman exec "$name" systemd-run --wait --pipe --collect --quiet \
    --setenv "CI_HOST=$host" \
    --unit integration-test /src/ci/integration-test.sh
