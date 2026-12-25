# Status

Last updated: 2026-12-25

## Current phase

Phase 1 (EEPROM update, route A). The recovery card is written and verified;
waiting for the owner to boot the Pi from it (STOP, physical).

## Done

- Phase 0: repository, conventions, plan; pushed to GitHub by the owner.
- Workstation tools installed (`gh`, `arm-image-installer`, `nmap`,
  `rpi-imager`, `age`, `ShellCheck`, `yamllint`); `actionlint` is not in the
  Fedora repos.
- Upstream documentation checked; deviations are in `docs/PLAN.md`.
- Open questions answered (see `docs/PLAN.md`), except the hostname spelling.
- Phase 1: recovery image `v2026.11.17-2711-0138c0` ("SD Card Boot",
  `BOOT_ORDER=0xf41`) written to the microSD card with
  `scripts/make-eeprom-recovery-card.sh` steps and verified by read-back.

## Waiting for the owner

- Boot the Pi once from the recovery card, then remove the card.
- Confirm the hostname spelling.
- `gh auth status` fails with an invalid Authorization header; log in again
  with `gh auth login`.
- Create the ntfy topic (needed in phase 7).

## Not started

- Phase 2 to 7. The Fedora image download and verification runs on the
  workstation in `~/Downloads/fedora-pi-image/`.

## Notes for the next session

- The SSD is not connected to the workstation yet.
- Host facts such as the MAC and IP address are in `local/host-facts.md`
  (gitignored).
