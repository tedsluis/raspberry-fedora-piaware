# Status

Last updated: 2026-12-25 (evening)

## Current phase

All phases are complete and every acceptance check has passed. The system
runs unattended.

## Acceptance checklist

- [x] The Pi boots from the SSD without an SD card, with a current
      bootloader (2026-11-17).
- [x] Fedora 45 runs, is reachable over ssh with the owner's key only, and
      the host configuration can be reapplied from the repo
      (`ansible/host.yml`, repeat run `changed=0`).
- [x] ultrafeeder and piaware run as quadlets deployed by Materia;
      FlightAware shows the feeder as active, MLAT client
      running.
- [x] No secrets readable in git or CI logs (coordinates, feeder id and
      ntfy topic are sops-encrypted; CI uses fake values).
- [x] A Renovate test PR runs the whole chain without manual work (PR #7,
      2026-12-25: opened by Renovate with auto-merge, CI green, merged,
      rolled out by Materia and health check green, 7 minutes in total).
- [x] A deliberately broken change is stopped by CI (PR #2: invalid quadlet
      key, integration job failed, merge blocked).
- [x] `README.md` describes setup, rebuild from scratch and rollback; the
      rollback was tested on purpose (PR #8 reverted #7, the Pi returned to
      the previous piaware image, health check green).

## Done

- Phase 0: repository, conventions, plan.
- Phase 1: bootloader updated with the "SD Card Boot" recovery image
  (`scripts/make-eeprom-recovery-card.sh`); `BOOT_ORDER=0xf41` kept.
- Phase 2: Fedora Server 45 aarch64 on a 128 GB NVMe SSD in an RTL9210 USB
  enclosure (`uas`, no I/O errors), root filesystem on the whole disk.
- Phase 3: `ansible/host.yml`: hostname, timezone, admin user, key-only ssh,
  upgrade and reboot, Podman socket, DVB blacklist, SELinux boolean,
  firewalld, `dnf5-automatic` at 04:00, clock epoch saver, Materia
  bootstrap.
- Phase 4: Materia v0.8.3 deploys the components `materia`, `ultrafeeder`,
  `piaware` and `healthcheck` from `main` every 15 minutes. Materia manages
  its own quadlet and timer.
- Phase 5: CI with a lint job and an arm64 integration job; both are
  required checks on `main` (classic branch protection, set by the owner).
  Auto-merge and automatic branch deletion are enabled.
- Phase 6: `renovate.json`; the Renovate app has access and created the
  Dependency Dashboard (issue #1). It detects all seven dependencies,
  including the quadlet images in `.gotmpl` files.
- Phase 7: `adsb-healthcheck` runs after every Materia run and every 15
  minutes; ntfy alerts on state changes for the health check and for failed
  Materia runs (test alert delivered on 2026-12-25).

## Next steps

1. Check after the night of 2026-12-26 that Renovate re-proposed the piaware
   digest update (reverted by the rollback test), and that it merged and
   rolled out on its own. Until then piaware runs one build behind.
2. Optional hardening, to be decided by the owner: disable root ssh login,
   add a Renovate waiting period (`minimumReleaseAge`) or exclude Materia
   updates from automerge, require approval for CI runs on fork pull
   requests.

## Waiting for the owner

- Back up `~/.config/sops/age/keys.txt` (the only copy besides the Pi).

## Decisions by the owner

- Firewall: accepted that Podman publishes ports 8080 and 8081 outside the
  firewalld zone, so they are reachable from any source that can route to
  the Pi, not only the LAN subnet.
- Journal: accepted that readsb prints the coordinates at start-up into the
  journal on the Pi (readable by root and wheel). They are not in git or CI.

## Open technical points

- Updates from Renovate are merged without review once CI is green; a bad
  upstream image that passes the tests reaches the Pi automatically.
- Pull requests from forks are never merged automatically, but CI runs on
  them (no secrets, read-only token).
- Root can still log in over ssh with the key (`prohibit-password`).
- The feeder id and the ntfy topic URL were pasted into the assistant
  session by the owner; they are in that local transcript, not in git.
- The ntfy topic is unauthenticated: anyone who knows its name can read and
  post. Messages contain only the hostname and the failing check.
- The Ansible run prints harmless "junk after the JSON data" warnings
  (terminal escape sequences from the Pi's shell integration).

## Notes for the next session

- Work through pull requests: `main` is protected. The `GITHUB_TOKEN` in the
  owner's environment can create and merge pull requests but cannot read or
  change repository settings.
- Push branches with
  `GIT_SSH_COMMAND="ssh -i ~/.ssh/id_rsa -o IdentitiesOnly=yes"`.
- Host facts such as the MAC, IP address and disk serial are in
  `local/host-facts.md` (gitignored).
- Repo-local tools: `.venv` (ansible-core 2.22+, collections) and
  `.tools/sops`; see the README for how to recreate them.
- Run the integration test locally with `ci/run-integration.sh`.
