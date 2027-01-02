# Status

Last updated: 2027-01-02 (Airspy Mini in place)

## Current phase

Phases 0 to 7 are complete and every acceptance check has passed. The system
runs unattended. Phase 8, a second receiver, is built and running since
2026-12-29: two receivers feed FlightAware, each with MLAT. What remains is
watching it for two weeks and comparing the coverage; see `docs/PLAN.md`.
Phase 9, replacing both receivers, is decided. The Airspy Mini arrived on
2027-01-02; the plan for it and for the follow-up of the review of
2027-01-02 is written in `docs/PLAN.md`, nothing of it is built yet. The Pro
Stick Plus has not been reported as arrived.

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
  `00001092` on the workstation with `scripts/set-sdr-serial.sh`. The
  original EEPROM is saved under `local/sdr-eeprom/`.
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
  the health check and the host check. Both chains feed FlightAware. The
  MLAT client of a site starts only after its location is set at
  FlightAware; the owner did that the same day.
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
- 2026-12-29: firewalld rules for ports 8082 and 8083 added by the
  playbook. Reboot test with two receivers: the Pi was back in 75 seconds
  with all four containers healthy, each decoder on its own stick, both
  feeders connected to FlightAware with a running MLAT client, no dropped
  samples and no under-voltage message.
- 2026-12-31: component `fan` added: PWM control of the case fan on GPIO 18
  with image `ghcr.io/tedsluis/raspberry-pi-pwm-fan-control:2.0.0` (2.0.1
  since the same day: a log line for the first reading). Tested
  beforehand on the Pi with temporary containers (clean stop, kill,
  unreadable temperature, hardened container); the measurements are in the
  fan repository under `docs/measurements.md`.
- 2026-12-31, fan control on the Pi after the rollout by Materia: a killed
  container was restarted by systemd within 14 seconds; `systemctl stop`
  took 0.7 seconds and left the fan at full speed. Reboot test: the service
  was active 20 seconds after the kernel started, all four ADS-B containers
  healthy. What the fan does in those first 20 seconds was not measured; it
  has no visible effect on the temperature. Load test, ten minutes with
  four busy cores: 65 to 66 degrees with the fan at full speed, peak 66.7,
  back at 40 degrees three minutes later. No SELinux denials, no failed
  units.
- 2027-01-01: 24-hour run of the fan control (image 2.0.1, from 2026-12-31
  08:17, 25.9 hours): no restart, no error, no SELinux denial, 0.63 % of
  one core, no temperature or under-voltage alert, all four ADS-B containers
  healthy. The fan switched on and off 674 times, about every 2.3 minutes,
  because the idle temperature sits around 40 degrees.
- 2027-01-01: the CI test host is built on a copy of the Fedora base image
  on GHCR (`ghcr.io/tedsluis/raspberry-fedora-piaware/fedora`), refreshed
  weekly by the workflow `Mirror Fedora`. Reason: quay.io removed the
  pinned digest of `quay.io/fedora/fedora:45` on 2026-12-31 and again on
  2027-01-01, a day after it was pinned, and the integration job then
  failed on every pull request, Renovate's included.
- 2027-01-01, decided by the owner: the fan keeps running and only its
  speed follows the temperature. `minTemp` 30 and `fanLow` 30 (were 40 and
  40), with two seconds at full speed when the fan starts from standstill.
- 2027-01-01: fan control image 2.1.0 (was 2.0.1) and `Restart=always`
  (was `on-failure`), after an independent review of the fan repository.
  The image fixes a stop that could hang and gives the two seconds at full
  speed also at the first reading after a start; it logs a status line
  every hour and refuses a GPIO chip with an unknown label. Failing safe is
  best effort (owner, 2027-01-01): the temperature alert of the host check
  is the net. Details in `CHANGELOG.md` of the fan repository.
- 2027-01-01: fan control image 2.1.1 (was 2.1.0). Only the message at a
  start without a usable GPIO chip changed: it now says whether the device
  is missing, cannot be opened or is another chip. The control of the fan
  is the same.

- 2027-01-02: second independent review of the repository and the running
  Pi (report kept outside git). Checked against the code; what is taken
  over, what is left to the owner and what is not, is in `docs/PLAN.md`
  under "Follow-up of the review of 2027-01-02". One claim was wrong (the
  integration test does read the counter again before it compares).

- 2027-01-02, phase 9 step 1: the Airspy Mini was read on the workstation
  (USB id, serial, firmware 1.0.0-rc10); nothing written to it. Values in
  `local/host-facts.md` and `docs/PLAN.md`.

- 2027-01-02, follow-up of the review, each its own pull request: the host
  check reports a reading it cannot take (#40); the health check validates
  the message counter and checks the receivers side by side (#41); the
  coverage recording counts only polls in which every receiver answered
  with new data (#42); the Beast reader of the tests reads frames by
  length (#43).
- 2027-01-02, phase 9 step 4: component `airspy-rx2`, the `beastSource`
  branch in the ultrafeeder templates, the decoder as third member of a
  chain in the health check, the checker and a stand-in Beast source in
  the integration test. No host runs `airspy-rx2` yet.

- Phase 9 step 6: the manifest switches chain 2 to the Airspy Mini:
  `airspy-rx2` on the Pi, `ultrafeeder-rx2` without a stick and reading
  `airspy-rx2`, and the health check and host check expect the decoder and
  the Airspy. Merged after the owner replaced the stick (step 5).

- 2027-01-02, phase 9 steps 5 to 7: the owner replaced stick `00001092` by
  the Airspy Mini at 11:05 (USB port 1-1.3, straight in the Pi, no hub);
  the switch was merged and rolled out by a Materia run started by hand at
  11:06. Chain 2 was down for about three minutes. First checks: the
  decoder opened the Airspy by its serial at 12 MSPS with bit packing, gain
  settled at 20 (auto), no lost buffers, the readsb counter of chain 2
  rises (about 1800 messages a second), 162 aircraft against 70 on chain 1
  at that moment, piaware-rx2 reconnected and feeds FlightAware, the MLAT
  results connection is back. `airspy_adsb` takes about 85 % of one core;
  CPU 44 degrees; no under-voltage, disconnect or reset in the kernel log.
  Chain 1 was not touched. `NoNewPrivileges` and the read-only USB bus
  work on the real device. Not yet seen: an MLAT "synchronized" status
  line of chain 2 with the Airspy, and a reboot.
- 2027-01-02, MLAT of chain 2 with the Airspy: "clock unstable" in the
  status lines of 11:19, 11:34 and, after a restart of `piaware-rx2` at
  11:35, of 11:50; it synchronizes for part of each quarter (0.1 to 13.7
  positions a minute, against 23 to 37 with the RTL stick). Chain 1
  reported "clock unstable" once (11:34) and was synchronized again at
  11:49. No lost buffers or samples reported, no core or thread saturated.
  Upstream reports name unreported sample loss on USB, a CPU that changes
  frequency and the 16 MB usbfs default as causes. First measure (owner
  agreed): governor `performance` and 256 MB usbfs memory through
  `ansible/host.yml`, tag `sdr-tuning`.
- 2027-01-02: the host check reports "1 disconnects or resets in the last
  24 hours" since 11:22. That is the old stick being pulled; it clears a
  day after the swap.
- 2027-01-02, cause of the MLAT trouble narrowed down. With chain 1
  stopped from 12:53 to 13:20 chain 2 stayed "clock unstable", so the RTL
  stick on the same hub is not the cause; the fixed CPU frequency and the
  usbfs memory did not help either. Pairing identical DF17 messages from
  the Beast outputs of both chains (13:25, 300 s, 13765 pairs) shows the
  two clocks 37.7 ppm apart and within 6 µs of each other, except for five
  steps in which chain 2 fell behind by 1, 3, 3, 5 and 1 times 4096
  samples. `lost_buffers` stayed 0. 4096 samples is the block the firmware
  (v1.0.0-rc10) hands to USB with bit packing on (0x1800 bytes,
  `airspy_m4.c`), through a queue of one block (`usb_endpoint.c`): the
  loss is in the stick, before the decoder. The gain stood at 19.0 all
  that time. First measure: bit packing off (`bitPacking` in the manifest
  of `airspy-rx2`); upstream airspy-conf runs without it.
- 2027-01-02, measurements after bit packing went off (14:50), with
  `scripts/beast-ts-compare.py`. The unit of loss moved from 4096 to 8192
  samples, as the firmware source predicts, and a loss is now mostly two
  blocks (1.4 ms). Lost time of the Airspy, from its rate against the
  system clock (a healthy stick sits near -5 ppm here): packing on, chain
  1 running: about 58 ppm (26 steps in 15 minutes, while a sampling loop
  of mine added disk writes); packing off, chain 1 running: about 15 ppm
  (8 steps in 10 minutes); packing off, chain 1 stopped and the Materia
  timer paused for 33 minutes: about 7 ppm. Chain 1 never stepped. The
  gain stood at 19.0 throughout and `lost_buffers` at 0, so gain changes
  are not the cause. Of the 26 steps 21 fell in or right after a second
  with disk writes (9 expected by chance); a load test (disk write, CPU,
  disk read, memory write) raised the number of steps without pointing at
  the disk alone. MLAT of chain 2 stayed "clock unstable" in every status
  line, with 9.5 and 18.5 positions a minute when chain 1 was stopped.
  Reading: the stick drops a block whenever the Pi fetches it late; the
  RTL stream on the shared hub and other activity on the host both make
  that happen more often, and it also happens with the Airspy alone. Bit
  packing stays off. Not yet tried: the stick on another computer or
  behind a powered hub.

## Next steps

1. Upgrade to the next Fedora release before Fedora 45 reaches end of life
   on 2027-12-08: `dnf system-upgrade` on the Pi, then raise the Fedora
   version in `ci/Containerfile`. The host check warns 60 days ahead.
2. Phase 8: watch both receivers for two weeks: no under-voltage or USB
   alerts, no dropped samples, MLAT synchronized on both. The health check
   does not look at MLAT; on 2026-12-26 the MLAT client of the first
   receiver reported "not synchronized" or "clock unstable" in most status
   lines of the night. A powered USB hub for the sticks stays the advice if
   under-voltage returns.
3. Phase 8: record the coverage for some weeks with
   `scripts/coverage-compare.py` on the workstation and decide what the
   passive antenna adds.
4. Phase 9: steps 1 to 4 of "Order for chain 2" in `docs/PLAN.md` are
   done and step 6 is rolled out with the Airspy in place. Still to do of
   step 7: MLAT synchronized on chain 2 (not yet, see above; next is the
   Airspy on the workstation or behind a powered hub, both need the
   owner), and a restart of `airspy-rx2`
   alone and a reboot. Then step 8: 24 to 48 hours for stability, about a
   week of coverage against chain 1, gain only after the first stable day.
   Chain 1 waits for the Pro Stick Plus.
5. (Dropped on 2027-01-02: root ssh login stays.)
6. Optional, from the architecture study: a script that removes a receiver
   with its volumes, a page title per receiver, memory limits on the
   containers.
7. Fan control: check after a day that the fan kept running (no `fan off`
   line in the journal of `raspberryfan.service`) and where the idle
   temperature settles.

## Waiting for the owner

- Start the coverage recording on the workstation (next step 3).
- The FlightAware site that the first receiver fed until 2026-12-29 gets no
  data any more. It stays in the account as an inactive site; whether
  FlightAware removes it by itself is not verified. Expect its "no data"
  e-mail, and remove the site at FlightAware if it should go.
- Check on 2026-12-30 after noon that the host check is `ok` again (the
  under-voltage messages of the old power supply are then older than 24
  hours). If it still fails, there is new under-voltage: place the powered
  hub.
- Restart the coverage recording on the workstation, so that it uses the
  rules of #42 (`scripts/coverage-compare.py record ...`).
- Tell when the Pro Stick Plus has arrived, and have the SMA connections
  and the powered hub at hand.
- Decide on the optional items under next steps 5 and 6.

## Decisions by the owner

- Review of 2027-01-02 (decided 2027-01-02): the follow-up and its order in
  `docs/PLAN.md` are approved. Not done: changing the firewalld zone,
  rotating the ntfy topic, a further copy of the age key, disabling root
  login over ssh. The bypass of the required checks by the owner stays
  accepted.

- Receivers (decided 2026-12-30): both generic sticks are replaced, chain 1
  (passive antenna) by a FlightAware Pro Stick Plus and chain 2 (active
  antenna) by an Airspy Mini. The antennas stay. The reasons, the baseline
  and the consequences for the code are in `docs/PLAN.md`, phase 9.
  Preparing and building start only when the receivers have arrived.

- Firewall: accepted that Podman publishes ports 8080 and 8081 outside the
  firewalld zone, so they are reachable from any source that can route to
  the Pi, not only the LAN subnet. The same holds for 8082 and 8083 of the
  second receiver (ports accepted 2026-12-29).
- Beast outputs (decided 2026-12-26): ports 30005 and 31005 are published
  for the map of the Home Assistant PiAware app, which shows this receiver
  next to its own. Like 8080 and 8081 they are reachable from any source
  that can route to the Pi; they carry the same data as the map on 8080.
  The second receiver publishes 30015 and 31015 for the same purpose.
- Second receiver (decided 2026-12-29): two independent chains, combined
  only in the Home Assistant app; see phase 8 in `docs/PLAN.md`. The second
  stick went in on the day the power supply was replaced, without the
  planned week of waiting and without the powered hub; the host check
  watches for under-voltage and USB trouble.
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
  On 2026-12-29 a log search by the assistant also printed the readsb
  command line with the coordinates into that transcript.
- The first cold start on the new power supply did not boot; seen once.
- With two receivers the Pi writes about twice as much to the SSD (around
  100 kB/s on the first afternoon).
- The host check counts kernel messages of the last 24 hours, so it kept
  failing for a day after the power supply was replaced, and
  `systemctl is-system-running` said `degraded` during that time.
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
- Run the integration test locally with `ci/run-integration.sh` and
  `ci/run-integration.sh ci-dual`.
