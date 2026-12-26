#!/usr/bin/env bash
# Health check for the host itself. Exits non-zero when something needs
# attention, and reports state changes to ntfy.
#
# Checks: free space on the root filesystem, failed systemd units (this also
# catches a failed unattended OS update), the under-voltage flag of the Pi,
# the CPU temperature, and the end of life of the Fedora release.
set -uo pipefail

disk_limit="${DISK_LIMIT_PERCENT:-85}"
temperature_limit="${TEMPERATURE_LIMIT_C:-80}"
eol_warning_days="${EOL_WARNING_DAYS:-60}"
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

under_voltage() {
    local alarm
    for alarm in /sys/class/hwmon/hwmon*/in0_lcrit_alarm; do
        [[ -r "$alarm" && "$(<"$alarm")" == 1 ]] && echo "the power supply is too weak"
    done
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
report "power supply voltage" "$(under_voltage)"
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
