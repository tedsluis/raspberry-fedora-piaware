# Status

Last updated: 2026-12-29

## Current phase

Phases 0 to 7 are complete and every acceptance check has passed. The system
runs unattended. Phase 8, a second receiver, has started; see
`docs/PLAN.md`.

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
- 2026-12-26: independent audit; the report is kept outside git. Follow-up
  in PR #11: start timeouts on the Materia and health check services,
  Materia waits as long as systemd for a restart, an unhealthy ultrafeeder
  is restarted, one Renovate pull request per ADS-B image on two nights a
  week, rollback procedure with a digest block in the README, and a wider
  integration test.
- Second follow-up: hourly host check (disk space, failed units,
  under-voltage, temperature, Fedora end of life), a daily reminder while a
  check keeps failing, a limit on the flight history, pinned Ansible
  versions.
- 2026-12-29: architecture study for a second RTL-SDR stick on 1090 MHz
  (kept outside git) and the owner's decisions, recorded in `docs/PLAN.md`
  under phase 8. The read-only inspection for that study found 56
  under-voltage messages in the kernel log in three days while the host
  check reported `ok`: it sampled the flag once an hour.
- Phase 8, step 1: the host check counts under-voltage messages and USB
  disconnects and resets in the kernel log of the last 24 hours, and checks
  that every expected SDR serial belongs to exactly one USB device.
- 2026-12-29: the owner replaced the power supply with the official 3 A
  one. The first cold start with it did not boot (red LED on, green off);
  the second did. No under-voltage message since.
- The second stick is a generic RTL2838UHIDIR with an R820T tuner and had the
  same factory serial `00000001` as the first. The owner gave it serial
  `00001092` on the workstation with `scripts/set-sdr-serial.sh`. It must
  stay out of the Pi until the existing decoder is pinned to `00000001`.
- Phase 8, step 3: the existing decoder is pinned to serial `00000001`
  (`READSB_RTLSDR_DEVICE`); container, network and secret names in the
  ultrafeeder and piaware templates are variables with the present values
  as defaults.
- Phase 8, step 4: `scripts/set-secrets.sh rx2` adds the secrets of the
  second receiver without replacing the existing ones.
- Phase 8, step 5: the health check runs per receiver (`chains`) and
  reports each receiver under its own key.
- 2026-12-29: the second stick is plugged in (serial `00001092`), next to
  the first, directly in the Pi; the powered hub is not in use yet.
- Phase 8, step 6: components `ultrafeeder-rx2` and `piaware-rx2`, CI host
  `ci-dual`, and `ci/check-receivers.py`.
- Phase 8, step 7: the owner entered the secrets of the second receiver;
  `ultrafeeder-rx2` and `piaware-rx2` are enabled on the Pi and watched by
  the health check and the host check. Both chains feed FlightAware. MLAT
  of the second site starts once its location is set at FlightAware (owner).
- The first receiver continues an older FlightAware site: the owner gave it
  another feeder id.
- Phase 8, step 8: `scripts/coverage-compare.py` records and reports what
  each receiver adds to the other.
- 2026-12-29, confirmed by the owner: MLAT works on both sites, and the
  PiAware app on Home Assistant shows both receivers of the Pi next to its
  own. Stick `00000001` has the passive antenna, stick `00001092` the active
  one with the external bias tee. Both sticks are plugged straight into the
  Pi, without the powered hub; no under-voltage message since the new power
  supply.

## Next steps

1. Upgrade to the next Fedora release before Fedora 45 reaches end of life
   on 2027-12-08: `dnf system-upgrade` on the Pi, then raise the Fedora
   version in `ci/Containerfile`. The host check warns 60 days ahead.
2. Watch MLAT for a week. On 2026-12-26 the MLAT client reported "not
   synchronized" or "clock unstable" in most status lines of the first
   night; the health check does not look at MLAT.
3. Optional hardening, to be decided by the owner: disable root ssh login.
4. Phase 8: watch both receivers for two weeks (no under-voltage or USB
   alerts, no dropped samples, MLAT synchronized on both), and record the
   coverage with `scripts/coverage-compare.py`. A powered USB hub for the
   sticks stays the advice if under-voltage returns.

## Waiting for the owner

- Back up `~/.config/sops/age/keys.txt` (the only copy besides the Pi).

## Decisions by the owner

- Firewall: accepted that Podman publishes ports 8080 and 8081 outside the
  firewalld zone, so they are reachable from any source that can route to
  the Pi, not only the LAN subnet.
- Beast outputs (decided 2026-12-26): ports 30005 and 31005 are published
  for the map of the Home Assistant PiAware app, which shows this receiver
  next to its own. Like 8080 and 8081 they are reachable from any source
  that can route to the Pi; they carry the same data as the map on 8080.
- Journal: accepted that readsb prints the coordinates at start-up into the
  journal on the Pi (readable by root and wheel). They are not in git or CI.
- Monitoring from outside (audit finding MON-001, decided 2026-12-26):
  accepted that every ntfy alert comes from the Pi itself, so a Pi that is
  down or offline sends nothing. FlightAware notifies the owner when no data
  has arrived for 12 hours; that is the outside signal. No heartbeat to an
  external service is added.
- Materia updates (audit finding GITOPS-001, decided 2026-12-26): accepted
  that Renovate merges every Materia update automatically, although a broken
  Materia cannot apply a revert. The manual recovery is described under
  "Rolling back" in the README.

## Open technical points

- Updates from Renovate are merged without review once CI is green; a bad
  upstream image that passes the tests reaches the Pi automatically.
- Pull requests from forks are never merged automatically, and CI runs on
  them only after approval (setting: all external contributors).
- After a revert Renovate proposes the same update again, without automerge
  (seen with PR #10, which was merged by hand). See "Rolling back" in the
  README for how to block a digest.
- A plain `minimumReleaseAge` in Renovate is not an option: registries give
  no timestamp for digests, so such updates would be held back for ever.
- TRIM does not work through the USB enclosure (`discard_max_bytes` is 0),
  so the weekly `fstrim` does nothing. Left as it is: the SSD is 7 % full.
- Package updates of Podman and of the Pi firmware do not restart anything
  by themselves; they take effect at the next reboot.
- Root can still log in over ssh with the key (`prohibit-password`).
- The feeder id and the ntfy topic URL were pasted into the assistant
  session by the owner; they are in that local transcript, not in git.
- The ntfy topic is unauthenticated: anyone who knows its name can read and
  post. Messages contain only the hostname and the failing check.
- The Ansible run prints harmless "junk after the JSON data" warnings
  (terminal escape sequences from the Pi's shell integration).

## Notes for the next session

- Work through pull requests: `main` is protected. The `GITHUB_TOKEN` in the
  owner's environment can create and merge pull requests and can read
  repository settings such as branch protection.
- Push branches with
  `GIT_SSH_COMMAND="ssh -i ~/.ssh/id_rsa -o IdentitiesOnly=yes"`.
- Host facts such as the MAC, IP address and disk serial are in
  `local/host-facts.md` (gitignored).
- Repo-local tools: `.venv` (ansible-core and collections, versions pinned
  in `ansible/requirements.*`) and
  `.tools/sops`; see the README for how to recreate them.
- Run the integration test locally with `ci/run-integration.sh`.
