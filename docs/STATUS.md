# Status

Last updated: 2026-12-25

## Current phase

Phase 2 (Fedora 45 on the SSD). Waiting for the owner to connect the SSD to
the workstation (STOP, physical).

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

## Waiting for the owner

- Connect the SSD to the workstation.
- `gh auth status` fails with an invalid Authorization header; log in again
  with `gh auth login` (needed from phase 5).
- Create the ntfy topic (needed in phase 7).

## Not started

- Phase 3 to 7.

## Notes for the next session

- The SSD is not connected to the workstation yet.
- Host facts such as the MAC and IP address are in `local/host-facts.md`
  (gitignored).
