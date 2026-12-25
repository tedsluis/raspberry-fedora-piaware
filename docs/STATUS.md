# Status

Last updated: 2026-12-25

## Current phase

Phase 5 (CI in GitHub Actions). Phase 4 is running on the Pi; two of its
checks still depend on the owner (see below).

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

- Phase 1 closed: bootloader date read under Fedora is 2026-11-17.
- Phase 2 closed: Fedora Server 45 boots from the SSD (`uas`, no I/O
  errors), root filesystem uses the whole disk, ssh with key works.
- Phase 3 closed: `ansible/host.yml` applied; a repeat run reports
  `changed=0`. Run it with the repo-local Ansible:
  `PI_HOST=<address> .venv/bin/ansible-playbook ansible/host.yml`
  (create `.venv` with `/usr/bin/python3 -m venv .venv`, then
  `pip install 'ansible-core>=2.22'` and
  `ansible-galaxy collection install -p .venv/collections -r ansible/requirements.yml`;
  the pyenv Python 3.11 and Ansible 2.19 on the workstation are too old for
  Python 3.15 on the Pi).
- The Pi has no hardware clock; `clock-epoch-save` units keep the boot clock
  sane so `dnf needs-restarting` and `dnf5-automatic` do not reboot needlessly.

- Phase 4: `materia plan` reviewed, `materia update` applied. Both services
  run as quadlets; ultrafeeder is healthy and decodes aircraft from the
  RTL2832U stick; piaware is logged in to FlightAware and sends messages. A
  repeat run of `materia-update.service` reports "Nothing to do". The timer
  runs every 15 minutes. Secrets are Podman secrets (masked in
  `podman inspect`, absent from the quadlet files). No SELinux denials.
  Map: port 8080. SkyAware: port 8081.

## Waiting for the owner

- Set the station location and height on the FlightAware "My ADS-B" page;
  MLAT stays off until then. Phase 4 closes when MLAT is active.
- Decide on the two open points below (firewall, coordinates in the journal).
- `gh` uses an invalid `GITHUB_TOKEN` environment variable (needed for
  branch protection in phase 5).
- Create the ntfy topic (needed in phase 7).
- Back up `~/.config/sops/age/keys.txt` (the only copy besides the Pi).

## Open technical points

- Podman's port publishing bypasses the firewalld zone: ports 8080 and 8081
  are reachable from any source that can route to the Pi, not only the LAN
  subnet. Fixing it needs firewalld `StrictForwardPorts=yes` plus static
  container addresses.
- readsb prints the coordinates at start-up, so they are in the journal on
  the Pi (readable by root and wheel). They are not in git or CI.
- Root can still log in over ssh with the key (`prohibit-password`).
- piaware's health state needs up to 2 hours (upstream start period).
- `adsb-healthcheck.service` is referenced by the Materia unit but only
  arrives in phase 7 (the failure is ignored).

## Not started

- Phase 6 and 7.

## Notes for the next session

- Host facts such as the MAC, IP address and disk serial are in
  `local/host-facts.md` (gitignored).
