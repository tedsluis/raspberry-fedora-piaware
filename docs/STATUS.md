# Status

Last updated: 2026-12-25

## Current phase

Phase 2 (Fedora 45 on the SSD). The image is written; waiting for the owner
to move the SSD to the Pi and power it on (STOP, physical).

## Done

- Phase 0: repository, conventions, plan; pushed to GitHub by the owner.
- Workstation tools installed (`gh`, `arm-image-installer`, `nmap`,
  `rpi-imager`, `age`, `ShellCheck`, `yamllint`); `actionlint` is not in the
  Fedora repos.
- Upstream documentation checked; deviations are in `docs/PLAN.md`.
- Open questions answered (see `docs/PLAN.md`).
- Phase 1: recovery image `v2026.11.17-2711-0138c0` ("SD Card Boot",
  `BOOT_ORDER=0xf41`) written to the microSD card with
  `scripts/make-eeprom-recovery-card.sh` steps and verified by read-back.

- Phase 1: recovery reported "PASS" and "BOOT-EEPROM: UPDATED" on screen;
  the next boot without a card showed the new bootloader UI trying SD, then
  USB-MSD. The bootloader date itself was not visible on screen and is still
  to be read under Fedora from
  `/proc/device-tree/chosen/bootloader/build-timestamp` (expected 2026-11-17).
- Phase 2: Fedora Server 45 aarch64 image downloaded to
  `~/Downloads/fedora-pi-image/`; signature and sha256 verified.
- Pushing to `origin/main` is approved by the owner.

- Phase 2: the owner chose a different disk than the one first seen on the
  Pi: a 128 GB NVMe SSD in a Realtek RTL9210 USB enclosure (`0bda:9210`).
  Image written with `arm-image-installer --target=rpi4 --resizefs --addkey
  --norootpass`. Verified: partitions 500M FAT16 ESP, 2G ext4 boot, 116.8G
  LVM (`systemVG/LVRoot`, XFS grown to 116.78 GiB); the public key is in
  `/root/.ssh/authorized_keys`; the root password is locked (`!`), not empty;
  `initial-setup.service` is enabled on the image.

## Waiting for the owner

- Connect the SSD to a blue USB 3 port on the Pi, plug in the network cable
  and power on.
- `gh` uses a `GITHUB_TOKEN` environment variable that produced an invalid
  Authorization header earlier; to be re-checked before phase 5.
- Create the ntfy topic (needed in phase 7).

## Not started

- Phase 3 to 7.

## Notes for the next session

- Host facts such as the MAC, IP address and disk serial are in
  `local/host-facts.md` (gitignored).
- Phase 1 is not closed until the bootloader date is read under Fedora.
