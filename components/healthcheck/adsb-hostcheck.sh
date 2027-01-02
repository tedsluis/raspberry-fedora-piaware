#!/usr/bin/env bash
# Health check for the host itself. Exits non-zero when something needs
# attention, and reports state changes to ntfy.
#
# Checks: free space on the root filesystem, failed systemd units (this also
# catches a failed unattended OS update), under-voltage, USB disconnects and
# resets, the presence of every SDR stick, the CPU temperature, and the end of
# life of the Fedora release. A reading that cannot be taken is reported as a
# problem, not as "ok".
#
# Under-voltage and USB trouble last for a moment, so they are counted in the
# kernel log of the last day instead of sampled once an hour. A problem
# therefore stays reported until a full day has passed without it.
set -uo pipefail

disk_limit="${DISK_LIMIT_PERCENT:-85}"
temperature_limit="${TEMPERATURE_LIMIT_C:-80}"
eol_warning_days="${EOL_WARNING_DAYS:-60}"
kernel_log_hours="${KERNEL_LOG_HOURS:-24}"
usb_devices="${USB_DEVICES_DIR:-/sys/bus/usb/devices}"
thermal_zone="${THERMAL_ZONE_FILE:-/sys/class/thermal/thermal_zone0/temp}"
os_release="${OS_RELEASE_FILE:-/etc/os-release}"
problems=()

report() {
    local description="$1" problem="$2"
    if [[ -z "$problem" ]]; then
        echo "ok: $description"
    else
        echo "PROBLEM: $description: $problem"
        problems+=("$description: $problem")
    fi
}

# A reading that cannot be taken is a problem of its own: every function
# below prints what is wrong, or nothing when the reading is there and fine.

whole_number() { [[ "$1" =~ ^[0-9]+$ ]]; }

disk() {
    local used
    used="$(df --output=pcent / 2>/dev/null | tail -n 1 | tr -dc 0-9)"
    if ! whole_number "$used"; then
        echo "cannot read the disk usage"
        return
    fi
    ((10#$used >= disk_limit)) && echo "${used}% used"
}

# The ADS-B and Materia checks report their own failures.
failed_units() {
    local units
    if ! units="$(systemctl list-units --failed --no-legend --plain 2>/dev/null)"; then
        echo "cannot list the systemd units"
        return
    fi
    awk '{print $1}' <<<"$units" |
        grep -v -x -E '(adsb-healthcheck|adsb-hostcheck|materia-update)\.service' |
        paste -s -d ' '
}

# Kernel messages of the last hours. Not "journalctl -k": that shows only the
# current boot and would forget everything at the nightly reboot. No messages
# at all is fine; a journal that cannot be read is not.
# KERNEL_LOG_FILE replaces the journal in the CI test.
kernel_log() {
    if [[ -n "${KERNEL_LOG_FILE:-}" ]]; then
        cat "$KERNEL_LOG_FILE"
    else
        journalctl _TRANSPORT=kernel --since "-${kernel_log_hours}h" -o cat --no-pager -q
    fi
}

under_voltage() {
    local alarm events
    if [[ "$kernel_log_read" != true ]]; then
        echo "cannot read the kernel log"
        return
    fi
    events="$(grep -c 'Undervoltage detected' <<<"$kernel_messages")"
    if ((events > 0)); then
        echo "the power supply is too weak: $events under-voltage events in the last $kernel_log_hours hours"
        return
    fi
    for alarm in /sys/class/hwmon/hwmon*/in0_lcrit_alarm; do
        if [[ -r "$alarm" && "$(<"$alarm")" == 1 ]]; then
            echo "the power supply is too weak"
            return
        fi
    done
}

usb_events() {
    local events
    if [[ "$kernel_log_read" != true ]]; then
        echo "cannot read the kernel log"
        return
    fi
    events="$(grep -c -E 'usb [0-9.-]+: (USB disconnect|reset .*USB device)' <<<"$kernel_messages")"
    ((events > 0)) && echo "$events disconnects or resets in the last $kernel_log_hours hours"
}

# SDR_SERIALS lists the receivers as "<vendor>:<product>=<serial>", separated
# by semicolons; a serial may contain spaces. Every entry must belong to
# exactly one USB device: none means the receiver is gone, two means the
# decoder cannot tell them apart. A device with the right serial but another
# vendor or product is not the receiver.
sdr_sticks() {
    local entry id serial device count other entries found=()
    [[ -n "${SDR_SERIALS:-}" ]] || return 0
    if [[ ! -d "$usb_devices" ]]; then
        echo "cannot read the USB devices"
        return
    fi
    IFS=';' read -r -a entries <<<"$SDR_SERIALS"
    for entry in "${entries[@]}"; do
        id="${entry%%=*}" serial="${entry#*=}"
        if [[ "$entry" != *=* || -z "$id" || -z "$serial" ]]; then
            found+=("\"$entry\" is not <vendor>:<product>=<serial>")
            continue
        fi
        count=0 other=""
        for device in "$usb_devices"/*; do
            [[ -r "$device/serial" && "$(<"$device/serial")" == "$serial" ]] || continue
            if [[ -r "$device/idVendor" && -r "$device/idProduct" &&
                "$(<"$device/idVendor"):$(<"$device/idProduct")" == "$id" ]]; then
                count=$((count + 1))
            else
                other="serial $serial belongs to another kind of device, not $id"
            fi
        done
        if ((count == 0)); then
            found+=("${other:-no stick with serial $serial}")
        elif ((count > 1)); then
            found+=("$count sticks with serial $serial")
        fi
    done
    ((${#found[@]} > 0)) && printf '%s\n' "${found[@]}" | paste -s -d ';' | sed 's/;/, /g'
}

temperature() {
    local millidegrees celsius
    if ! millidegrees="$(cat "$thermal_zone" 2>/dev/null)" || ! whole_number "$millidegrees"; then
        echo "cannot read the temperature"
        return
    fi
    celsius=$((10#$millidegrees / 1000))
    ((celsius >= temperature_limit)) && echo "${celsius} degrees"
}

end_of_life() {
    local support_end end days
    support_end="$(sed -n 's/^SUPPORT_END=//p' "$os_release" 2>/dev/null | tr -d '"')"
    if [[ -z "$support_end" ]]; then
        echo "cannot read the end of support from $os_release"
        return
    fi
    if ! end="$(date -d "$support_end" +%s 2>/dev/null)"; then
        echo "cannot read the end of support: \"$support_end\" is not a date"
        return
    fi
    days=$(((end - $(date +%s)) / 86400))
    ((days < eol_warning_days)) && echo "ends on $support_end, upgrade to the next release"
}

report "root filesystem has free space" "$(disk)"
report "no failed systemd units" "$(failed_units)"
kernel_log_read=false
kernel_messages="$(kernel_log 2>/dev/null)" && kernel_log_read=true
report "power supply voltage" "$(under_voltage)"
report "USB devices stay connected" "$(usb_events)"
report "SDR sticks are present" "$(sdr_sticks)"
report "CPU temperature" "$(temperature)"
report "Fedora release is supported" "$(end_of_life)"

notify="${ADSB_NOTIFY:-/usr/local/bin/adsb-notify.sh}"
if ((${#problems[@]} > 0)); then
    summary="$(printf '%s; ' "${problems[@]}")"
    "$notify" host fail "Host check failed: ${summary%; }"
    exit 1
fi
"$notify" host ok "The host is healthy again."
echo "The host is healthy."
