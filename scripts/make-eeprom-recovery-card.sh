#!/usr/bin/env bash
# Write the official Raspberry Pi 4 bootloader recovery image ("SD Card Boot",
# BOOT_ORDER=0xf41) to a microSD card.
#
# Usage: make-eeprom-recovery-card.sh /dev/sdX
#
# DESTROYS all data on the given device. The device must be removable.
set -euo pipefail

RELEASE="v2026.11.17-2711-0138c0"
ZIP="rpi-boot-eeprom-recovery-2026-11-17-2711-vl805-000138c0-sd.zip"
SHA256="87231917587b98e79965d086b5eda8b04d66bd5336536011bee13fd7629456c8"
URL="https://github.com/raspberrypi/rpi-eeprom/releases/download/${RELEASE}/${ZIP}"

dev="${1:?usage: $0 /dev/sdX}"

if [[ "$(lsblk -dn -o RM "$dev" | tr -d ' ')" != "1" ]]; then
    echo "Refusing: $dev is not a removable device." >&2
    exit 1
fi

lsblk -o NAME,SIZE,MODEL,SERIAL,TRAN,MOUNTPOINTS "$dev"
read -r -p "Type the device name again to erase it: " answer
if [[ "$answer" != "$dev" ]]; then
    echo "Aborted." >&2
    exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

curl -fsSL -o "$work/$ZIP" "$URL"
echo "${SHA256}  $work/$ZIP" | sha256sum -c
unzip -q "$work/$ZIP" -d "$work"
img="$(find "$work" -name '*.img' -print -quit)"

while read -r part mountpoint; do
    if [[ -n "$mountpoint" ]]; then
        sudo umount "$part"
    fi
done < <(lsblk -ln -o PATH,MOUNTPOINT "$dev")

sudo dd if="$img" of="$dev" bs=4M conv=fsync status=progress
sync
sudo cmp -n "$(stat -c %s "$img")" "$img" "$dev"
echo "Recovery card written and verified."
