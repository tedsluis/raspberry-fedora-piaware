#!/usr/bin/env bash
# Health check for the host itself. Exits non-zero when something needs
# attention, and reports state changes to ntfy.
#
# Checks: free space on the root filesystem, failed systemd units (this also
# catches a failed unattended OS update), under-voltage, USB disconnects and
# resets, the presence of every SDR stick, the CPU temperature, and the end of
# life of the Fedora release.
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

disk() {
    local used
    used="$(df --output=pcent / | tail -n 1 | tr -dc 0-9)"
    ((used >= disk_limit)) && echo "${used}% used"
}

# The ADS-B and Materia checks report their own failures.
failed_units() {
    systemctl list-units --failed --no-legend --plain |
        awk '{print $1}' |
        grep -v -x -E '(adsb-healthcheck|adsb-hostcheck|materia-update)\.service' |
        paste -s -d ' '
}

# Kernel messages of the last hours. Not "journalctl -k": that shows only the
# current boot and would forget everything at the nightly reboot.
# KERNEL_LOG_FILE replaces the journal in the CI test.
kernel_log() {
    if [[ -n "${KERNEL_LOG_FILE:-}" ]]; then
        cat "$KERNEL_LOG_FILE"
    else
        journalctl _TRANSPORT=kernel --since "-${kernel_log_hours}h" -o cat --no-pager -q 2>/dev/null
    fi
}

under_voltage() {
    local alarm events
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
    events="$(grep -c -E 'usb [0-9.-]+: (USB disconnect|reset .*USB device)' <<<"$kernel_messages")"
    ((events > 0)) && echo "$events disconnects or resets in the last $kernel_log_hours hours"
}

# Every serial in SDR_SERIALS must belong to exactly one USB device: none
# means the stick is gone, two means readsb cannot tell the sticks apart.
sdr_sticks() {
    local serial file count found=()
    for serial in ${SDR_SERIALS:-}; do
        count=0
        for file in "$usb_devices"/*/serial; do
            [[ -r "$file" && "$(<"$file")" == "$serial" ]] && count=$((count + 1))
        done
        ((count == 0)) && found+=("no stick with serial $serial")
        ((count > 1)) && found+=("$count sticks with serial $serial")
    done
    ((${#found[@]} > 0)) && printf '%s\n' "${found[@]}" | paste -s -d ';' | sed 's/;/, /g'
}

temperature() {
    local zone=/sys/class/thermal/thermal_zone0/temp celsius
    [[ -r "$zone" ]] || return 0
    celsius=$(($(<"$zone") / 1000))
    ((celsius >= temperature_limit)) && echo "${celsius} degrees"
}

end_of_life() {
    local support_end days
    support_end="$(sed -n 's/^SUPPORT_END=//p' /etc/os-release | tr -d '"')"
    [[ -n "$support_end" ]] || return 0
    days=$((($(date -d "$support_end" +%s) - $(date +%s)) / 86400))
    ((days < eol_warning_days)) && echo "ends on $support_end, upgrade to the next release"
}

report "root filesystem has free space" "$(disk)"
report "no failed systemd units" "$(failed_units)"
kernel_messages="$(kernel_log)"
report "power supply voltage" "$(under_voltage)"
report "USB devices stay connected" "$(usb_events)"
report "SDR sticks are present" "$(sdr_sticks)"
report "CPU temperature" "$(temperature)"
report "Fedora release is supported" "$(end_of_life)"

notify=/usr/local/bin/adsb-notify.sh
if ((${#problems[@]} > 0)); then
    summary="$(printf '%s; ' "${problems[@]}")"
    "$notify" host fail "Host check failed: ${summary%; }"
    exit 1
fi
"$notify" host ok "The host is healthy again."
echo "The host is healthy."
