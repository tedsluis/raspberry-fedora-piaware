# Status

Last updated: 2026-12-25

## Current phase

Phase 0 (repository and plan), waiting for the owner's answers to the open
questions in `docs/PLAN.md`.

## Done

- Inventory of the workstation (Fedora 45, Podman 6.2.0, passwordless sudo).
- Installed on the workstation: `gh`, `arm-image-installer`, `nmap`,
  `rpi-imager`, `age`, `ShellCheck`, `yamllint`. `actionlint` is not in the
  Fedora repos.
- Upstream documentation checked for Materia, Fedora 45 image, Raspberry Pi
  EEPROM, sdr-enthusiasts images, Renovate and GitHub Actions; deviations are
  recorded in `docs/PLAN.md`.
- Local git repository initialised with the base documents.

## Waiting for the owner

- Answers to open questions 1 to 8 in `docs/PLAN.md`.
- `gh auth login` on the workstation.

## Not started

- Phase 1 to 7. Nothing has been written to any disk; the Pi has not been
  touched; nothing has been pushed and no GitHub repository was created.

## Notes for the next session

- The SSD is not connected to the workstation yet.
- Host facts such as the MAC address are in `local/host-facts.md`
  (gitignored).
