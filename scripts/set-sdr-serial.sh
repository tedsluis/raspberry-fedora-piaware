#!/usr/bin/env bash
# Show the RTL-SDR stick plugged into this workstation, save its EEPROM, and
# optionally give it a new serial number.
#
# readsb picks a stick by its serial. Generic sticks all leave the factory as
# 00000001, so a second stick needs its own serial before it goes into the Pi.
#
# Run on the workstation, never on the Pi, with exactly one stick plugged in:
#
#   sudo scripts/set-sdr-serial.sh             # show the stick, save its EEPROM
#   sudo scripts/set-sdr-serial.sh 00001092    # the same, then write the serial
#   sudo scripts/set-sdr-serial.sh --restore local/sdr-eeprom/<file>.bin
#
# The tools come from the ultrafeeder image pinned in this repository. The
# EEPROM is saved under local/sdr-eeprom/ (not in git) before anything is
# written. Root is needed for the USB device and to take the stick away from
# the DVB-T driver of the workstation.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
quadlet="$repo/components/ultrafeeder/ultrafeeder.container.gotmpl"
dumps="$repo/local/sdr-eeprom"
usb=/sys/bus/usb/devices

die() {
    echo "ERROR: $*" >&2
    exit 1
}

mode="show"
new_serial=""
restore_file=""
case "${1:-}" in
"") ;;
--restore)
    mode="restore"
    restore_file="${2:-}"
    [[ -r "$restore_file" ]] || die "give a readable EEPROM file after --restore"
    ;;
-*) die "unknown option $1" ;;
*)
    mode="write"
    new_serial="$1"
    # Eight digits with a leading zero: readsb reads a short number that does
    # not start with 0 as a device index instead of a serial.
    [[ "$new_serial" =~ ^0[0-9]{7}$ ]] || die "the serial must be eight digits and start with 0, for example 00001092"
    [[ "$new_serial" != 00000001 ]] || die "00000001 is the factory serial; choose another one"
    ;;
esac

[[ "$EUID" -eq 0 ]] || die "run this with sudo"
! podman container exists ultrafeeder 2>/dev/null || die "ultrafeeder runs here: this is the Pi; run this on the workstation"

image="$(sed -n 's/^Image=//p' "$quadlet")"
[[ "$image" == *@sha256:* ]] || die "no pinned image found in $quadlet"

# RTL2832U sticks: Realtek 0bda with product 2832 or 2838.
find_sticks() {
    local device
    for device in "$usb"/*; do
        [[ -r "$device/idVendor" && "$(<"$device/idVendor")" == 0bda ]] || continue
        [[ "$(<"$device/idProduct")" =~ ^(2832|2838)$ ]] || continue
        echo "$device"
    done
}

mapfile -t sticks < <(find_sticks)
((${#sticks[@]} > 0)) || die "no RTL-SDR stick found; plug one in"
((${#sticks[@]} == 1)) || die "${#sticks[@]} RTL-SDR sticks found; leave only the one to change plugged in"

stick="${sticks[0]}"
port="$(basename "$stick")"
old_serial="$(cat "$stick/serial" 2>/dev/null || echo none)"
node="$(printf '/dev/bus/usb/%03d/%03d' "$(<"$stick/busnum")" "$(<"$stick/devnum")")"
echo "Stick on USB port $port:"
echo "  product: $(cat "$stick/manufacturer" 2>/dev/null) $(cat "$stick/product" 2>/dev/null)"
echo "  serial:  $old_serial"
echo "  device:  $node"

# The DVB-T driver of the workstation claims the stick; rtl_eeprom needs it.
for interface in "$stick/$port":*; do
    [[ -e "$interface/driver" ]] || continue
    driver="$(basename "$(readlink "$interface/driver")")"
    echo "Releasing $(basename "$interface") from the $driver driver (until the stick is replugged)."
    basename "$interface" >"$interface/driver/unbind"
done

# The exit status of rtl_eeprom says little, so its results are checked
# afterwards: the size of the saved file, its message, the serial after a replug.
rtl_eeprom() {
    podman run --rm -i --network none --device "$node" -v "$dumps":/dump:Z \
        --entrypoint rtl_eeprom "$image" "$@" 2>&1 | tee "$dumps/last-run.log" || true
}

written() {
    grep -q 'Configuration successfully written' "$dumps/last-run.log" ||
        die "rtl_eeprom did not confirm the write; the old EEPROM is in local/sdr-eeprom/$dump"
}

mkdir -p "$dumps"
dump="sdr-eeprom-$old_serial-$(date +%Y%m%d-%H%M%S).bin"
echo
echo "Saving the EEPROM to local/sdr-eeprom/$dump"
rtl_eeprom -d 0 -r "/dump/$dump"
[[ -f "$dumps/$dump" && "$(stat -c %s "$dumps/$dump")" -eq 256 ]] || die "the saved EEPROM is not 256 bytes; nothing was written"
if [[ -n "${SUDO_UID:-}" ]]; then
    chown -R "$SUDO_UID:${SUDO_GID:-$SUDO_UID}" "$dumps"
fi

case "$mode" in
show)
    echo
    echo "Nothing was changed. Replug the stick to give it back to the DVB-T driver."
    exit 0
    ;;
restore)
    cp "$restore_file" "$dumps/restore.bin"
    echo
    read -r -p "Write $(basename "$restore_file") back to this stick? Type yes: " answer
    [[ "$answer" == yes ]] || die "stopped; nothing was written"
    echo y | rtl_eeprom -d 0 -w /dump/restore.bin
    rm -f "$dumps/restore.bin"
    written
    expected=""
    ;;
write)
    [[ "$new_serial" != "$old_serial" ]] || die "the stick already has serial $new_serial"
    echo
    read -r -p "Change the serial of this stick from $old_serial to $new_serial? Type yes: " answer
    [[ "$answer" == yes ]] || die "stopped; nothing was written"
    echo y | rtl_eeprom -d 0 -s "$new_serial"
    written
    expected="$new_serial"
    ;;
esac

# The stick reads its EEPROM only when it is plugged in. A replug gives it a
# new device number, also when it comes back on the same port.
old_device="$(<"$stick/busnum")-$(<"$stick/devnum")"
echo
echo "Unplug the stick and plug it in again now (waiting up to five minutes)."
replugged=false
for _ in $(seq 1 300); do
    mapfile -t sticks < <(find_sticks)
    if ((${#sticks[@]} == 1)) && [[ -r "${sticks[0]}/devnum" ]] &&
        [[ "$(<"${sticks[0]}/busnum")-$(<"${sticks[0]}/devnum")" != "$old_device" ]]; then
        replugged=true
        break
    fi
    sleep 1
done
[[ "$replugged" == true ]] || die "no replug seen; replug the stick and check the serial with: grep . $usb/*/serial"
sleep 1
serial="$(cat "${sticks[0]}/serial" 2>/dev/null || echo none)"
echo "The stick now has serial $serial."
if [[ -n "$expected" && "$serial" != "$expected" ]]; then
    die "expected $expected. Restore the old EEPROM with: sudo scripts/set-sdr-serial.sh --restore local/sdr-eeprom/$dump"
fi
echo "Done. The old EEPROM is kept in local/sdr-eeprom/$dump"
