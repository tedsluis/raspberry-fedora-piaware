#!/usr/bin/env bash
# Runs inside the Fedora 45 test host. Deploys the repository with Materia
# using the CI attributes (no SDR, isolated network, dummy feeder id) and
# checks that the stack works.
set -euo pipefail

src=/src
materia_image="$(sed -n 's/^Image=//p' "$src/components/materia/materia-update.container")"

step() { printf '\n=== %s ===\n' "$*"; }

wait_for() {
    local description="$1" timeout="$2"
    shift 2
    local deadline=$((SECONDS + timeout))
    until "$@" >/dev/null 2>&1; do
        if ((SECONDS >= deadline)); then
            echo "FAILED: timed out waiting for: $description" >&2
            return 1
        fi
        sleep 5
    done
    echo "ok: $description"
}

materia() {
    podman run --rm --network host --security-opt label=disable --hostname ci \
        --env MATERIA_HOSTNAME=ci \
        --env MATERIA_SOURCE__KIND=local \
        --env MATERIA_SOURCE__URL=file:///src \
        --env MATERIA_LOCAL__SOURCE_PATH=/src \
        --env MATERIA_ATTRIBUTES=file \
        --env MATERIA_FILE__BASE_DIR=ci/attributes \
        --volume "$src":/src:ro \
        --volume /run/dbus/system_bus_socket:/run/dbus/system_bus_socket \
        --volume /run/podman/podman.sock:/run/podman/podman.sock \
        --volume /var/lib/materia:/var/lib/materia \
        --volume /etc/containers/systemd:/etc/containers/systemd \
        --volume /usr/local/bin:/usr/local/bin \
        --volume /etc/systemd/system:/etc/systemd/system \
        "$materia_image" "$@"
}

ultrafeeder_healthy() {
    [[ "$(podman inspect --format '{{.State.Health.Status}}' ultrafeeder)" == healthy ]]
}

messages() { podman exec ultrafeeder jq -r .messages /run/readsb/aircraft.json; }

dump_state() {
    step "state at failure"
    podman ps -a || true
    systemctl --no-pager status ultrafeeder.service piaware.service | tail -n 40 || true
    podman logs --tail 60 ultrafeeder 2>&1 || true
    podman logs --tail 60 piaware 2>&1 || true
}
trap dump_state ERR

step "test host"
mkdir -p /etc/materia /var/lib/materia /etc/containers/systemd
systemctl enable --now podman.socket
podman --version
uname -m

step "materia plan"
materia plan

step "materia update"
materia update

step "quadlet generator dry run"
/usr/lib/systemd/system-generators/podman-system-generator --dryrun >/tmp/quadlet-dryrun.txt 2>&1 || {
    cat /tmp/quadlet-dryrun.txt
    exit 1
}
grep -q -- '---ultrafeeder.service---' /tmp/quadlet-dryrun.txt
grep -q -- '---piaware.service---' /tmp/quadlet-dryrun.txt
echo "ok: generator accepts all quadlets"

step "images are for this architecture"
case "$(uname -m)" in
    aarch64) want=arm64 ;;
    x86_64) want=amd64 ;;
    *) want="$(uname -m)" ;;
esac
for container in ultrafeeder piaware; do
    wait_for "$container container exists" 600 podman container exists "$container"
    arch="$(podman image inspect --format '{{.Os}}/{{.Architecture}}' "$(podman inspect --format '{{.Image}}' "$container")")"
    [[ "$arch" == "linux/$want" ]] || { echo "FAILED: $container image is $arch" >&2; exit 1; }
    echo "ok: $container image is $arch"
done

step "services"
wait_for "ultrafeeder.service is active" 300 systemctl is-active ultrafeeder.service
wait_for "piaware.service is active" 300 systemctl is-active piaware.service
wait_for "readsb writes aircraft.json" 300 podman exec ultrafeeder test -s /run/readsb/aircraft.json

step "isolation from the internet"
if podman exec piaware timeout 10 bash -c 'exec 3<>/dev/tcp/1.1.1.1/443' 2>/dev/null; then
    echo "FAILED: the piaware container can reach the internet" >&2
    exit 1
fi
echo "ok: piaware cannot reach the internet"

step "beast data flows through ultrafeeder"
ultrafeeder_ip="$(podman inspect --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' ultrafeeder)"
before="$(messages)"
python3 "$src/ci/beast-inject.py" "$ultrafeeder_ip" 30004 20
sleep 3
after="$(messages)"
echo "readsb messages: $before -> $after"
((after > before)) || { echo "FAILED: the message counter did not increase" >&2; exit 1; }

step "web interfaces"
wait_for "tar1090 answers" 120 curl -fsS -o /dev/null "http://$ultrafeeder_ip:80/"
curl -fsS "http://$ultrafeeder_ip:80/data/aircraft.json" | jq -e '.aircraft | length > 0' >/dev/null
echo "ok: tar1090 serves aircraft data"
piaware_ip="$(podman inspect --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' piaware)"
wait_for "piaware web interface answers" 300 curl -fsS -o /dev/null "http://$piaware_ip:8080/"

step "piaware receives data from ultrafeeder"
wait_for "piaware is connected to the ultrafeeder Beast output" 300 \
    bash -c 'podman logs piaware 2>&1 | grep -q "connected to a Beast-style receiver"'

step "ultrafeeder health"
wait_for "ultrafeeder is healthy" 300 ultrafeeder_healthy

step "health check units"
systemctl cat adsb-healthcheck.service materia-failed.service materia-ok.service >/dev/null
systemd-analyze verify adsb-healthcheck.service materia-failed.service materia-ok.service
[[ "$(systemctl is-enabled adsb-healthcheck.timer)" == enabled ]]
NTFY_URL="" /usr/local/bin/adsb-notify.sh ci-test fail "not sent"
echo "ok: health check units are installed and valid"

step "result"
podman ps
echo "Integration test passed."
