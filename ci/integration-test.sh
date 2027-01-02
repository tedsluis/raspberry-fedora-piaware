#!/usr/bin/env bash
# Runs inside the Fedora 45 test host. Deploys the repository with Materia
# using the CI attributes (no SDR, isolated network, dummy feeder id) and
# checks that the stack works.
#
# CI_HOST selects the Materia host: "ci" has one receiver, "ci-dual" has two.
# The second receiver is tested after the first, by the same script, so that
# the first is proven to work unchanged next to it.
set -euo pipefail

src=/src
ci_host="${CI_HOST:-ci}"
case "$ci_host" in
    ci) attributes=ci/attributes ;;
    ci-dual) attributes=ci/attributes-dual ;;
    *) echo "unknown CI_HOST $ci_host" >&2; exit 1 ;;
esac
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
    podman run --rm --network host --security-opt label=disable --hostname "$ci_host" \
        --env MATERIA_HOSTNAME="$ci_host" \
        --env MATERIA_SOURCE__KIND=local \
        --env MATERIA_SOURCE__URL=file:///src \
        --env MATERIA_ATTRIBUTES=file \
        --env MATERIA_FILE__BASE_DIR="$attributes" \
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
# On EXIT, not ERR: an ERR trap does not fire inside functions or on the
# explicit exit 1 paths.
trap 'status=$?; ((status == 0)) || dump_state' EXIT

step "test host"
mkdir -p /etc/materia /var/lib/materia /etc/containers/systemd
systemctl enable --now podman.socket
podman --version
systemctl --version | head -n 1
uname -mr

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

# The materia component is not deployed on the ci host, because it would
# start rolling out the real repository. Its quadlet is checked on its own.
step "materia quadlet"
mkdir -p /tmp/materia-quadlet
cp "$src/components/materia/materia-update.container" /tmp/materia-quadlet/
QUADLET_UNIT_DIRS=/tmp/materia-quadlet \
    /usr/lib/systemd/system-generators/podman-system-generator --dryrun >/tmp/materia-dryrun.txt 2>&1 || {
    cat /tmp/materia-dryrun.txt
    exit 1
}
grep -q -- '---materia-update.service---' /tmp/materia-dryrun.txt
grep -q '^TimeoutStartSec=' /tmp/materia-dryrun.txt
echo "ok: generator accepts the materia quadlet"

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
# Positive control first: the same probe must work towards ultrafeeder,
# otherwise a broken probe would pass as "isolated".
podman exec piaware timeout 10 bash -c 'exec 3<>/dev/tcp/ultrafeeder/30005'
echo "ok: the probe reaches ultrafeeder from the piaware container"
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

# The Beast outputs are published on the host for a map on another machine.
# The test network is internal, and Podman publishes nothing on an internal
# network, so the outputs are read on the container address and the publishing
# itself is checked in the unit that the generator wrote.
step "Beast outputs for another machine"
reader_out="$(mktemp)"
python3 "$src/ci/beast-read.py" "$ultrafeeder_ip" 30005 15 >"$reader_out" &
reader=$!
sleep 2
python3 "$src/ci/beast-inject.py" "$ultrafeeder_ip" 30004 8
wait "$reader"
read -r frames mlat_frames <"$reader_out"
echo "port 30005: $frames frames, $mlat_frames with the MLAT timestamp"
((frames > 0)) || { echo "FAILED: no Beast data on port 30005" >&2; exit 1; }
((mlat_frames == 0)) || { echo "FAILED: MLAT results are forwarded on port 30005" >&2; exit 1; }

python3 "$src/ci/beast-read.py" "$ultrafeeder_ip" 31005 15 >"$reader_out" &
reader=$!
sleep 2
python3 "$src/ci/beast-inject.py" "$ultrafeeder_ip" 31004 8 mlat
wait "$reader"
read -r frames mlat_frames <"$reader_out"
echo "port 31005: $frames frames, $mlat_frames with the MLAT timestamp"
((mlat_frames > 0)) || { echo "FAILED: no MLAT results on port 31005" >&2; exit 1; }

# Exactly the web port and the two outputs are published, no Beast input.
published="$(sed -n '/^---ultrafeeder.service---$/,/^---.*\.service---$/p' /tmp/quadlet-dryrun.txt \
    | grep -o -- '--publish [0-9:]*' | sort | tr '\n' ' ')"
echo "ultrafeeder publishes: $published"
[[ "$published" == "--publish 30005:30005 --publish 31005:31005 --publish 8080:80 " ]] || {
    echo "FAILED: unexpected published ports" >&2
    exit 1
}
echo "ok: the Beast outputs work and are published, the inputs are not"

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
[[ "$(systemctl show -p TimeoutStartUSec --value adsb-healthcheck.service)" != infinity ]]
systemd-analyze verify adsb-hostcheck.service
[[ "$(systemctl is-enabled adsb-hostcheck.timer)" == enabled ]]
systemctl show -p Environment --value adsb-hostcheck.service | grep -q 'SDR_SERIALS='
NTFY_URL="" /usr/local/bin/adsb-notify.sh ci-test fail "not sent"
[[ "$(</var/lib/adsb-healthcheck/ci-test.state)" == fail ]]
echo "ok: health check units are installed and valid"

# The host check must run all seven checks. Its result depends on the test
# host, so only a disk limit of 0 is asserted to raise a problem.
step "host check script"
status=0
NTFY_URL="" /usr/local/bin/adsb-hostcheck.sh >/tmp/hostcheck.txt 2>&1 || status=$?
cat /tmp/hostcheck.txt
[[ "$status" -le 1 ]] || { echo "FAILED: unexpected exit status $status" >&2; exit 1; }
[[ "$(grep -c -E '^(ok|PROBLEM): ' /tmp/hostcheck.txt)" -eq 7 ]] || { echo "FAILED: expected seven checks" >&2; exit 1; }
if NTFY_URL="" DISK_LIMIT_PERCENT=0 /usr/local/bin/adsb-hostcheck.sh >/tmp/hostcheck.txt 2>&1; then
    echo "FAILED: a full disk was not reported" >&2
    exit 1
fi
grep -q '^PROBLEM: root filesystem has free space' /tmp/hostcheck.txt
[[ "$(</var/lib/adsb-healthcheck/host.state)" == fail ]]
echo "ok: the host check runs seven checks and reports a full disk"

# Under-voltage and USB trouble come from the kernel log, the sticks from
# sysfs. Both are replaced by fixtures: CI has no Pi and no SDR.
step "host check: power, USB and SDR sticks"
fixture="$(mktemp -d)"
mkdir -p "$fixture/usb/1-1.1" "$fixture/usb/1-1.2" "$fixture/usb/2-1"
usb_device() { # <directory> <vendor> <product> <serial>
    echo "$2" >"$fixture/usb/$1/idVendor"
    echo "$3" >"$fixture/usb/$1/idProduct"
    echo "$4" >"$fixture/usb/$1/serial"
}
usb_device 1-1.1 0bda 2838 00000001
usb_device 1-1.2 1d50 60a1 'AIRSPY SN:0123456789ABCDEF'
usb_device 2-1 0bda 9210 DISK
sticks='0bda:2838=00000001;1d50:60a1=AIRSPY SN:0123456789ABCDEF'
printf '%s\n' 'usb 1-1.1: new high-speed USB device number 3 using xhci_hcd' >"$fixture/quiet.log"
printf '%s\n' \
    'hwmon hwmon0: Undervoltage detected!' \
    'hwmon hwmon0: Voltage normalised' \
    'hwmon hwmon0: Undervoltage detected!' \
    'usb 1-1.3: USB disconnect, device number 3' \
    'usb 2-1: reset SuperSpeed USB device number 2 using xhci_hcd' >"$fixture/trouble.log"
hostcheck() {
    NTFY_URL="" USB_DEVICES_DIR="${USB_DEVICES_DIR:-$fixture/usb}" /usr/local/bin/adsb-hostcheck.sh >/tmp/hostcheck.txt 2>&1 || true
    cat /tmp/hostcheck.txt
}
KERNEL_LOG_FILE="$fixture/quiet.log" SDR_SERIALS="$sticks" hostcheck
grep -q '^ok: power supply voltage' /tmp/hostcheck.txt
grep -q '^ok: USB devices stay connected' /tmp/hostcheck.txt
grep -q '^ok: SDR sticks are present' /tmp/hostcheck.txt
KERNEL_LOG_FILE="$fixture/trouble.log" SDR_SERIALS="0bda:2838=00000001;0bda:2838=00000002" hostcheck
grep -q '^PROBLEM: power supply voltage: .*: 2 under-voltage events' /tmp/hostcheck.txt
grep -q '^PROBLEM: USB devices stay connected: 2 disconnects or resets' /tmp/hostcheck.txt
grep -q '^PROBLEM: SDR sticks are present: no stick with serial 00000002$' /tmp/hostcheck.txt
# The right serial on another kind of device is not the receiver.
KERNEL_LOG_FILE="$fixture/quiet.log" SDR_SERIALS="0bda:2838=DISK" hostcheck
grep -q '^PROBLEM: SDR sticks are present: serial DISK belongs to another kind of device, not 0bda:2838$' /tmp/hostcheck.txt
usb_device 1-1.2 0bda 2838 00000001
KERNEL_LOG_FILE="$fixture/quiet.log" SDR_SERIALS="0bda:2838=00000001" hostcheck
grep -q '^PROBLEM: SDR sticks are present: 2 sticks with serial 00000001$' /tmp/hostcheck.txt
echo "ok: the host check counts under-voltage and USB events and checks the SDR sticks"

# A reading that cannot be taken is a problem, never "ok".
step "host check: readings that cannot be taken"
echo 41234 >"$fixture/temp"
printf 'SUPPORT_END=2999-01-01\n' >"$fixture/os-release"
# Runs the host check with every source readable; arguments are
# VARIABLE=value pairs that replace one of them.
readable() {
    (
        export KERNEL_LOG_FILE="$fixture/quiet.log" THERMAL_ZONE_FILE="$fixture/temp"
        export OS_RELEASE_FILE="$fixture/os-release" SDR_SERIALS=""
        for setting in "$@"; do
            export "${setting?}"
        done
        hostcheck
    )
}
readable
grep -q '^ok: power supply voltage' /tmp/hostcheck.txt
grep -q '^ok: CPU temperature' /tmp/hostcheck.txt
grep -q '^ok: Fedora release is supported' /tmp/hostcheck.txt
readable KERNEL_LOG_FILE="$fixture/missing.log"
grep -q '^PROBLEM: power supply voltage: cannot read the kernel log$' /tmp/hostcheck.txt
grep -q '^PROBLEM: USB devices stay connected: cannot read the kernel log$' /tmp/hostcheck.txt
: >"$fixture/empty.log"
readable KERNEL_LOG_FILE="$fixture/empty.log"
grep -q '^ok: USB devices stay connected' /tmp/hostcheck.txt
readable THERMAL_ZONE_FILE="$fixture/missing"
grep -q '^PROBLEM: CPU temperature: cannot read the temperature$' /tmp/hostcheck.txt
echo warm >"$fixture/temp"
readable
grep -q '^PROBLEM: CPU temperature: cannot read the temperature$' /tmp/hostcheck.txt
echo 85000 >"$fixture/temp"
readable
grep -q '^PROBLEM: CPU temperature: 85 degrees$' /tmp/hostcheck.txt
readable OS_RELEASE_FILE="$fixture/missing"
grep -q '^PROBLEM: Fedora release is supported: cannot read the end of support from ' /tmp/hostcheck.txt
printf 'SUPPORT_END=soon\n' >"$fixture/os-release"
readable
grep -q '^PROBLEM: Fedora release is supported: cannot read the end of support: "soon" is not a date$' /tmp/hostcheck.txt
readable SDR_SERIALS="0bda:2838=00000001" USB_DEVICES_DIR="$fixture/missing"
grep -q '^PROBLEM: SDR sticks are present: cannot read the USB devices$' /tmp/hostcheck.txt
mkdir "$fixture/bin"
printf '#!/bin/sh\nexit 1\n' >"$fixture/bin/df"
cp "$fixture/bin/df" "$fixture/bin/systemctl"
chmod +x "$fixture/bin/df" "$fixture/bin/systemctl"
readable PATH="$fixture/bin:$PATH"
grep -q '^PROBLEM: root filesystem has free space: cannot read the disk usage$' /tmp/hostcheck.txt
grep -q '^PROBLEM: no failed systemd units: cannot list the systemd units$' /tmp/hostcheck.txt
rm -rf "$fixture"
echo "ok: the host check reports a reading it cannot take"

step "upstream health scripts exist"
podman exec ultrafeeder test -x /healthcheck.sh
podman exec piaware test -x /scripts/healthcheck.sh
echo "ok: the scripts used by HealthCmd and the health check exist"

# Run the real health check once without retries. Beast frames keep the
# message counter moving. There is no FlightAware here, so exactly the piaware
# feed check must fail and the other four must pass.
step "health check script"
(for _ in $(seq 1 12); do
    python3 "$src/ci/beast-inject.py" "$ultrafeeder_ip" 30004 20 >/dev/null 2>&1 || true
    sleep 5
done) &
injector=$!
status=0
NTFY_URL="" RETRY_SECONDS=0 /usr/local/bin/adsb-healthcheck.sh >/tmp/healthcheck.txt 2>&1 || status=$?
kill "$injector" 2>/dev/null || true
cat /tmp/healthcheck.txt
[[ "$status" -eq 1 ]] || { echo "FAILED: expected exit status 1, got $status" >&2; exit 1; }
[[ "$(grep -c '^ok: ' /tmp/healthcheck.txt)" -eq 4 ]] || { echo "FAILED: expected four passing checks" >&2; exit 1; }
grep -q '^FAILED: piaware is connected to FlightAware and feeding$' /tmp/healthcheck.txt
grep -q '^ok: readsb message counter of ultrafeeder increases$' /tmp/healthcheck.txt
[[ "$(</var/lib/adsb-healthcheck/health.state)" == fail ]]
echo "ok: the health check passes four checks and reports the missing feed"

# A receiver without a piaware, and a receiver that does not exist: each
# chain is reported under its own key and a missing one is a failure.
step "health check per receiver"
systemctl show -p Environment --value adsb-healthcheck.service | grep -q 'ADSB_CHAINS=ultrafeeder:piaware'
(for _ in $(seq 1 12); do
    python3 "$src/ci/beast-inject.py" "$ultrafeeder_ip" 30004 20 >/dev/null 2>&1 || true
    sleep 5
done) &
injector=$!
status=0
NTFY_URL="" RETRY_SECONDS=0 ADSB_CHAINS="ultrafeeder: ultrafeeder-none:piaware-none" \
    /usr/local/bin/adsb-healthcheck.sh >/tmp/healthcheck.txt 2>&1 || status=$?
kill "$injector" 2>/dev/null || true
cat /tmp/healthcheck.txt
[[ "$status" -eq 1 ]] || { echo "FAILED: expected exit status 1, got $status" >&2; exit 1; }
[[ "$(grep -c '^ok: ' /tmp/healthcheck.txt)" -eq 3 ]] || { echo "FAILED: expected three passing checks" >&2; exit 1; }
[[ "$(grep -c '^FAILED: .*-none' /tmp/healthcheck.txt)" -eq 5 ]] || { echo "FAILED: expected five failures for the missing receiver" >&2; exit 1; }
[[ "$(</var/lib/adsb-healthcheck/health.state)" == ok ]]
[[ "$(</var/lib/adsb-healthcheck/health-ultrafeeder-none.state)" == fail ]]
echo "ok: each receiver is checked and reported on its own"

# The counter must be a whole number twice; anything else fails the check
# and is reported, instead of ending the script or counting as growth.
# podman, systemctl and the notifier are stand-ins: "podman exec <name> jq"
# prints the next line of <name>.counter.
step "health check: unusable message counters"
fixture="$(mktemp -d)"
mkdir "$fixture/bin"
cat >"$fixture/bin/podman" <<'STUB'
#!/usr/bin/env bash
case "$1" in
    inspect) echo healthy ;;
    exec)
        [[ "$3" == jq ]] || exit 0
        file="$FIXTURE/$2.counter"
        sed -n 1p "$file"
        [[ "$(wc -l <"$file")" -le 1 ]] || sed -i 1d "$file"
        ;;
esac
STUB
# systemctl is-active <unit>: every unit is active, except DOWN_UNIT.
cat >"$fixture/bin/systemctl" <<'STUB'
#!/bin/sh
[ "$2" = "${DOWN_UNIT:-}" ] && exit 3
exit 0
STUB
cat >"$fixture/bin/notify" <<'STUB'
#!/bin/sh
echo "$1 $2" >>"$FIXTURE/notified"
STUB
chmod +x "$fixture/bin/podman" "$fixture/bin/systemctl" "$fixture/bin/notify"
counter_check() { # <expected exit status> <chains>
    local status=0
    : >"$fixture/notified"
    FIXTURE="$fixture" PATH="$fixture/bin:$PATH" ADSB_NOTIFY="$fixture/bin/notify" RETRY_SECONDS=0 \
        MESSAGE_WAIT_SECONDS="${MESSAGE_WAIT_SECONDS:-0}" ADSB_CHAINS="$2" \
        /usr/local/bin/adsb-healthcheck.sh >/tmp/healthcheck.txt 2>&1 || status=$?
    cat /tmp/healthcheck.txt
    [[ "$status" -eq "$1" ]] || { echo "FAILED: expected exit status $1, got $status" >&2; exit 1; }
}
printf '%s\n' 10 20 >"$fixture/rxa.counter"
counter_check 0 "rxa:"
grep -q -x 'health-rxa ok' "$fixture/notified"
printf '%s\n' 08 09 >"$fixture/rxa.counter"
counter_check 0 "rxa:"
for counters in ' 5' 'null null' 'abc 7' '1.5 2' '20 10' '7 7' '-1 5'; do
    printf '%s\n' "${counters% *}" "${counters#* }" >"$fixture/rxa.counter"
    echo "counter goes from \"${counters% *}\" to \"${counters#* }\""
    counter_check 1 "rxa:"
    grep -q '^FAILED: readsb message counter of rxa increases$' /tmp/healthcheck.txt
    grep -q -x 'health-rxa fail' "$fixture/notified"
done
# A receiver with a decoder of its own: the decoder is the third member of
# the chain and its service is checked and named.
printf '%s\n' 10 20 >"$fixture/rxa.counter"
counter_check 0 "rxa:pa:decoder"
grep -q '^ok: decoder.service is active$' /tmp/healthcheck.txt
printf '%s\n' 10 20 >"$fixture/rxa.counter"
DOWN_UNIT=decoder.service counter_check 1 "rxa:pa:decoder"
grep -q '^FAILED: decoder.service is active$' /tmp/healthcheck.txt
grep -q -x 'health-rxa fail' "$fixture/notified"
# A bad counter of one receiver leaves the report of the other intact.
printf '%s\n' null null >"$fixture/rxa.counter"
printf '%s\n' 10 20 >"$fixture/rxb.counter"
counter_check 1 "rxa:pa rxb:pb"
grep -q -x 'health-rxa fail' "$fixture/notified"
grep -q -x 'health-rxb ok' "$fixture/notified"
[[ "$(grep -c '^ok: ' /tmp/healthcheck.txt)" -eq 9 ]] || { echo "FAILED: expected nine passing checks" >&2; exit 1; }
# The receivers are checked side by side: two waits of ten seconds take
# about ten seconds, not twenty.
printf '%s\n' 10 20 >"$fixture/rxa.counter"
printf '%s\n' 10 20 >"$fixture/rxb.counter"
started=$SECONDS
MESSAGE_WAIT_SECONDS=10 counter_check 0 "rxa:pa rxb:pb"
elapsed=$((SECONDS - started))
((elapsed < 18)) || { echo "FAILED: the receivers were checked one after the other ($elapsed seconds)" >&2; exit 1; }
if sed -n '1,5p' /tmp/healthcheck.txt | grep -q -E 'rxb|pb'; then echo "FAILED: the output is not in the order of the chains" >&2; exit 1; fi
rm -rf "$fixture"
echo "ok: the health check rejects unusable counters and checks the receivers side by side"

if [[ "$ci_host" == ci-dual ]]; then
    step "second receiver: services"
    grep -q -- '---ultrafeeder-rx2.service---' /tmp/quadlet-dryrun.txt
    grep -q -- '---piaware-rx2.service---' /tmp/quadlet-dryrun.txt
    wait_for "ultrafeeder-rx2.service is active" 600 systemctl is-active ultrafeeder-rx2.service
    wait_for "piaware-rx2.service is active" 600 systemctl is-active piaware-rx2.service
    wait_for "readsb of the second receiver writes aircraft.json" 300 \
        podman exec ultrafeeder-rx2 test -s /run/readsb/aircraft.json
    wait_for "piaware-rx2 is connected to the ultrafeeder-rx2 Beast output" 300 \
        bash -c 'podman logs piaware-rx2 2>&1 | grep -q "connected to a Beast-style receiver"'

    # Every receiver has its own network, volumes, ports and feeder id.
    step "second receiver: own identity"
    [[ "$(podman inspect --format '{{range $name, $_ := .NetworkSettings.Networks}}{{$name}}{{end}}' ultrafeeder-rx2)" == adsb-rx2 ]]
    [[ "$(podman inspect --format '{{range $name, $_ := .NetworkSettings.Networks}}{{$name}}{{end}}' piaware-rx2)" == adsb-rx2 ]]
    [[ "$(podman inspect --format '{{range $name, $_ := .NetworkSettings.Networks}}{{$name}}{{end}}' ultrafeeder)" == adsb ]]
    podman volume exists ultrafeeder-rx2-globe-history
    podman volume exists ultrafeeder-rx2-graphs1090
    for unit in ultrafeeder-rx2 piaware-rx2; do
        published="$(sed -n "/^---$unit.service---\$/,/^---.*\\.service---\$/p" /tmp/quadlet-dryrun.txt \
            | grep -o -- '--publish [0-9:]*' | sort | tr '\n' ' ')"
        echo "$unit publishes: $published"
        case "$unit" in
            ultrafeeder-rx2) want="--publish 30015:30005 --publish 31015:31005 --publish 8082:80 " ;;
            piaware-rx2) want="--publish 8083:8080 " ;;
        esac
        [[ "$published" == "$want" ]] || { echo "FAILED: unexpected published ports" >&2; exit 1; }
    done
    podman exec piaware-rx2 printenv BEASTHOST MLAT_RESULTS_BEASTHOST | sort -u | grep -q -x ultrafeeder-rx2
    podman exec piaware printenv BEASTHOST MLAT_RESULTS_BEASTHOST | sort -u | grep -q -x ultrafeeder
    # The values are dummies; they are compared, never printed.
    [[ -n "$(podman exec piaware-rx2 printenv FEEDER_ID)" ]]
    [[ "$(podman exec piaware printenv FEEDER_ID)" != "$(podman exec piaware-rx2 printenv FEEDER_ID)" ]]
    [[ "$(podman exec ultrafeeder printenv READSB_LAT)" != "$(podman exec ultrafeeder-rx2 printenv READSB_LAT)" ]]
    echo "ok: the second receiver has its own network, volumes, ports, position and feeder id"

    # A feeder must never see the other receiver: its MLAT client would get
    # two unrelated sample clocks. The name of the other decoder does not
    # resolve, and data given to one decoder does not show up in the other.
    step "second receiver: the chains are separate"
    podman exec piaware-rx2 timeout 10 bash -c 'exec 3<>/dev/tcp/ultrafeeder-rx2/30005'
    if podman exec piaware-rx2 timeout 10 bash -c 'exec 3<>/dev/tcp/ultrafeeder/30005' 2>/dev/null; then
        echo "FAILED: piaware-rx2 can reach the first ultrafeeder by name" >&2
        exit 1
    fi
    if podman exec piaware timeout 10 bash -c 'exec 3<>/dev/tcp/ultrafeeder-rx2/30005' 2>/dev/null; then
        echo "FAILED: piaware can reach the second ultrafeeder by name" >&2
        exit 1
    fi
    messages_of() { podman exec "$1" jq -r .messages /run/readsb/aircraft.json; }
    rx2_ip="$(podman inspect --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' ultrafeeder-rx2)"
    # An injector of an earlier step may still be sending: stop it and wait
    # until the counter of the first receiver stands still.
    pkill -f beast-inject.py || true
    quiet() {
        local first
        first="$(messages_of ultrafeeder)"
        sleep 5
        [[ "$(messages_of ultrafeeder)" == "$first" ]]
    }
    wait_for "the first receiver is quiet" 60 quiet
    rx1_before="$(messages_of ultrafeeder)" rx2_before="$(messages_of ultrafeeder-rx2)"
    python3 "$src/ci/beast-inject.py" "$rx2_ip" 30004 20
    sleep 3
    rx1_after="$(messages_of ultrafeeder)" rx2_after="$(messages_of ultrafeeder-rx2)"
    echo "messages after feeding the second receiver: first $rx1_before -> $rx1_after, second $rx2_before -> $rx2_after"
    ((rx2_after > rx2_before)) || { echo "FAILED: the second receiver did not count the frames" >&2; exit 1; }
    ((rx1_after == rx1_before)) || { echo "FAILED: the first receiver counted frames of the second" >&2; exit 1; }
    rx2_before="$rx2_after"
    python3 "$src/ci/beast-inject.py" "$ultrafeeder_ip" 30004 20
    sleep 3
    rx1_after2="$(messages_of ultrafeeder)" rx2_after="$(messages_of ultrafeeder-rx2)"
    ((rx1_after2 > rx1_after)) || { echo "FAILED: the first receiver did not count the frames" >&2; exit 1; }
    ((rx2_after == rx2_before)) || { echo "FAILED: the second receiver counted frames of the first" >&2; exit 1; }
    echo "ok: neither receiver sees the data of the other"

    step "second receiver: health check"
    rx2_healthy() {
        [[ "$(podman inspect --format '{{.State.Health.Status}}' ultrafeeder-rx2)" == healthy ]]
    }
    wait_for "ultrafeeder-rx2 is healthy" 300 rx2_healthy
    systemctl show -p Environment --value adsb-healthcheck.service |
        grep -q 'ADSB_CHAINS=ultrafeeder:piaware ultrafeeder-rx2:piaware-rx2'
    (for _ in $(seq 1 24); do
        python3 "$src/ci/beast-inject.py" "$ultrafeeder_ip" 30004 20 >/dev/null 2>&1 || true
        python3 "$src/ci/beast-inject.py" "$rx2_ip" 30004 20 >/dev/null 2>&1 || true
        sleep 5
    done) &
    injector=$!
    status=0
    NTFY_URL="" RETRY_SECONDS=0 ADSB_CHAINS="ultrafeeder:piaware ultrafeeder-rx2:piaware-rx2" \
        /usr/local/bin/adsb-healthcheck.sh >/tmp/healthcheck.txt 2>&1 || status=$?
    kill "$injector" 2>/dev/null || true
    cat /tmp/healthcheck.txt
    [[ "$status" -eq 1 ]] || { echo "FAILED: expected exit status 1, got $status" >&2; exit 1; }
    [[ "$(grep -c '^ok: ' /tmp/healthcheck.txt)" -eq 8 ]] || { echo "FAILED: expected eight passing checks" >&2; exit 1; }
    grep -q '^FAILED: piaware-rx2 is connected to FlightAware and feeding$' /tmp/healthcheck.txt
    [[ "$(</var/lib/adsb-healthcheck/health-ultrafeeder-rx2.state)" == fail ]]
    echo "ok: the health check covers both receivers"

    # Stopping the second receiver must leave the first alone.
    # A receiver that readsb cannot read itself (an Airspy) gets its data
    # from a decoder in another container on its network. There is no Airspy
    # here: a stand-in offers Beast frames the way airspy_adsb does. The
    # frames must arrive in the second receiver only, and leave it with the
    # timestamps of the source: the MLAT client of this receiver counts on
    # the clock of the decoder.
    step "second receiver: Beast source in another container"
    unit_of() { sed -n "/^---$1.service---\$/,/^---.*\\.service---\$/p" /tmp/quadlet-dryrun.txt; }
    unit_of ultrafeeder-rx2 | grep -q -- 'ULTRAFEEDER_CONFIG=adsb,beast-standin,30005,beast_in'
    unit_of ultrafeeder-rx2 | grep -q '^After=.*beast-standin\.service'
    if unit_of ultrafeeder | grep -q -E 'ULTRAFEEDER_CONFIG|ENABLE_AIRSPY|beast-standin'; then
        echo "FAILED: the first receiver has a Beast source" >&2
        exit 1
    fi
    pkill -f beast-inject.py || true
    quiet_rx2() {
        local first
        first="$(messages_of ultrafeeder-rx2)"
        sleep 5
        [[ "$(messages_of ultrafeeder-rx2)" == "$first" ]]
    }
    both_quiet() { quiet && quiet_rx2; }
    wait_for "both receivers are quiet" 90 both_quiet
    rx1_before="$(messages_of ultrafeeder)" rx2_before="$(messages_of ultrafeeder-rx2)"
    podman run -d --name beast-standin --network adsb-rx2 --security-opt label=disable \
        -v "$src/ci:/ci:ro" --entrypoint python3 \
        "$(podman inspect --format '{{.ImageName}}' ultrafeeder-rx2)" /ci/beast-serve.py 30005 >/dev/null
    source_counted() { (($(messages_of ultrafeeder-rx2) > rx2_before)); }
    wait_for "the second receiver counts the frames of its source" 300 source_counted
    read -r frames mlat_frames marked < <(python3 "$src/ci/beast-read.py" "$rx2_ip" 30005 10 5a17)
    echo "port 30005 of the second receiver: $frames frames, $marked with the timestamps of the source"
    ((frames > 0)) || { echo "FAILED: no Beast data leaves the second receiver" >&2; exit 1; }
    ((marked == frames)) || { echo "FAILED: the timestamps of the source were changed on the way" >&2; exit 1; }
    [[ "$(messages_of ultrafeeder)" == "$rx1_before" ]] || { echo "FAILED: the first receiver counted frames of the source" >&2; exit 1; }
    podman rm -f beast-standin >/dev/null
    wait_for "the second receiver is quiet again" 60 quiet_rx2
    echo "ok: the second receiver reads a Beast source and keeps its timestamps"

    step "second receiver: stopping it leaves the first running"
    started="$(systemctl show -p ActiveEnterTimestampMonotonic --value ultrafeeder.service)"
    feeder_started="$(systemctl show -p ActiveEnterTimestampMonotonic --value piaware.service)"
    systemctl stop piaware-rx2.service ultrafeeder-rx2.service
    sleep 5
    systemctl is-active ultrafeeder.service piaware.service >/dev/null
    [[ "$(systemctl show -p ActiveEnterTimestampMonotonic --value ultrafeeder.service)" == "$started" ]]
    [[ "$(systemctl show -p ActiveEnterTimestampMonotonic --value piaware.service)" == "$feeder_started" ]]
    before="$(messages)"
    python3 "$src/ci/beast-inject.py" "$ultrafeeder_ip" 30004 20
    sleep 3
    (($(messages) > before)) || { echo "FAILED: the first receiver stopped counting" >&2; exit 1; }
    systemctl start ultrafeeder-rx2.service piaware-rx2.service
    echo "ok: the first receiver keeps running without the second"
fi

step "result"
podman ps
echo "Integration test passed."
