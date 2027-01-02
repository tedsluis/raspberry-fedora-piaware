# Plan

Phases 0 to 8 are implemented; of phase 8 the comparison of the coverage
is still running. Phase 9 and the follow-up of the review of 2027-01-02 are
planned, not built. `docs/STATUS.md` tracks what is proven and what is still
open. This document records the design and the reasons.

Upstream facts below were checked on 2026-12-25, those of phase 9 on
2027-01-02. "Unverified" means the documentation did not settle it and it
must be tested.

## Open questions and decisions

| # | Question | Answer |
|---|----------|--------|
| 1 | microSD card available? | Yes, 59.5 GB card in the workstation reader; route A |
| 2 | SDR stick model | Generic RTL2832U; `READSB_GAIN=auto`, no bias tee. Since phase 8 two of them, serials `00000001` and `00001092` |
| 3 | Feeder id | New one, claimed by the owner in phase 4. Since phase 8 one per receiver; the first receiver continues an older site of the owner |
| 4 | Antenna height | 8 m above sea level; coordinates entered encrypted by the owner |
| 5 | Network | Wired, DHCP reservation on the MAC (address in `local/host-facts.md`); hostname `raspberry-fedora-piaware` |
| 6 | GitHub repo | `tedsluis/raspberry-fedora-piaware`, public, ssh remote; no deploy key needed |
| 7 | Alert channel | ntfy.sh topic; URL stored encrypted in the attributes |
| 8 | Secrets engine | SOPS with an age key; key only on the Pi and with the owner |

## Deviations from the original brief

- **EEPROM variant.** Use the "SD Card Boot" recovery image
  (`BOOT_ORDER=0xf41`, identical to the current value), not "USB Boot"
  (`0xf14`). Every update path resets the bootloader config to factory
  defaults; the only resulting change is `NET_INSTALL_AT_POWER_ON=1`.
- **Recovery media format.** The recovery release is now a disk image
  containing `recovery.bin` plus a mandatory `recovery.dat`. Success shows a
  PASS status screen and a rapidly blinking green LED.
- **`rpi-eeprom` is not packaged in Fedora.** Read the bootloader date from
  `/proc/device-tree/chosen/bootloader/build-timestamp` (unverified on
  Fedora 45); fallback is the boot screen.
- **Materia attributes directory.** Default is `secrets/`; `attributes/`
  needs `MATERIA_<ENGINE>__BASE_DIR=attributes`. Age vaults are whole-file
  encrypted `*.age` TOML; SOPS vaults are YAML with encrypted values.
- **Materia git branch.** Default branch is `master`; set
  `MATERIA_GIT__BRANCH=main`. Deploy key via `MATERIA_GIT__PRIVATE_KEY`
  (file path).
- **Materia run mode.** Upstream recommends the root containerized quadlet
  plus systemd timer (`install/root/`). Pin `ghcr.io/stryan/materia:v0.8.3`
  with digest instead of `stable`.
- **Manifest keys.** Upstream examples still use deprecated `Static=` and
  `Stopped=`; use `Type = "unit"` and `State`.
- **No template render command in Materia.** CI rendering must go through
  `materia validate` (experimental) or `materia update --resource-only` into
  redirected directories (unverified without a Podman socket).
- **piaware has no LAT/LONG variables.** Location for MLAT is set on the
  FlightAware site. Coordinates are only needed by ultrafeeder.
- **piaware healthcheck needs FlightAware.** In CI use `HealthCmd=none` (or
  the `latest_nohealthcheck` tag) and assert on our own signals.
- **No `DeviceCgroupRule=` quadlet key.** Use
  `PodmanArgs=--device-cgroup-rule=c 189:* rwm` with
  `Volume=/dev/bus/usb:/dev/bus/usb`, or `AddDevice=`.
- **arm-image-installer upstream moved** to
  `github.com/fedora-arm/arm-image-installer`; `--addkey` installs the key
  for root only.
- **Materia manages itself.** Its quadlet and timer are a Materia component
  (`components/materia`), not Ansible files, so a Renovate update of the
  Materia image reaches the Pi through git. Ansible only bootstraps the
  first run.
- **Images carry no healthcheck.** The sdr-enthusiasts images are published
  in OCI format, which drops `HEALTHCHECK`; the quadlets set `HealthCmd` to
  the upstream scripts explicitly.
- **Different SSD.** The owner used a 128 GB NVMe SSD in an RTL9210 USB
  enclosure instead of the ~954 GiB disk first seen on the Pi.
- **Ansible needs to be recent.** Python 3.15 on the Pi requires
  ansible-core 2.22+; it lives in a repo-local `.venv`.
- **CI runs the test as a systemd unit.** Nested Podman inside the test
  host needs a proper cgroup, so `ci/run-integration.sh` starts the test
  with `systemd-run`. The containers use an internal network instead of a
  separate one for piaware.
- **Alerts on state changes only.** The health check and Materia failures
  notify ntfy once on failure and once on recovery, not on every run.
- **`actionlint` is not packaged in Fedora**; it runs in CI and locally via
  a container.

## Phase 0: repository and plan

Base structure, `README.md`, `CLAUDE.md`, `docs/PLAN.md`, `docs/STATUS.md`.
Local commits only until the owner approves pushing.

Check: files exist and are committed locally.

## Phase 1: EEPROM update

Target: `pieeprom-2026-11-17` (stable channel for BCM2711), release
`v2026.11.17-2711-0138c0`.

- **Route A (preferred, needs microSD).** Download
  `rpi-boot-eeprom-recovery-2026-11-17-2711-vl805-000138c0-sd.zip`, verify
  sha256 `87231917587b98e79965d086b5eda8b04d66bd5336536011bee13fd7629456c8`,
  write the contained image to the card after device confirmation (hard
  rule 1). STOP (physical): insert card, power on, wait for PASS screen or
  rapid green blinking, power off, remove card.
- **Route B (no microSD).** After phase 2, copy `pieeprom.bin` as
  `pieeprom.upd` plus `pieeprom.sig` to the Fedora ESP and reboot. Supported
  by the 2021-04-29 bootloader, but a power loss during the write can only be
  repaired with an SD recovery card. Remove the files afterwards.

Check: bootloader date is 2026-11-17 and `BOOT_ORDER` still contains USB-MSD.

## Phase 2: Fedora 45 on the SSD

1. Download
   `https://dl.fedoraproject.org/pub/fedora/linux/releases/45/Server/aarch64/images/Fedora-Server-Host-Generic-45-1.4.aarch64.raw.xz`
   and `Fedora-Server-45-1.4-aarch64-CHECKSUM`; verify with `gpgv` against
   `https://fedoraproject.org/fedora.gpg` (Fedora 45 key fingerprint
   `4F50 A611 4CD5 C697 6A7F 1179 655A 4B02 F577 861E`) and `sha256sum -c`.
2. STOP (physical): owner connects the SSD to the workstation.
3. Confirm the device (hard rule 1).
4. `arm-image-installer --image=... --target=rpi4 --media=/dev/sdX --resizefs
   --addkey=~/.ssh/id_rsa.pub --norootpass`. Verify the partition table and
   the key in `/root/.ssh/authorized_keys` on the image.
5. Route B only: stage the EEPROM files.
6. STOP (physical): SSD into a blue USB 3 port, network cable, power on.
7. Find the Pi by MAC (see `local/host-facts.md`), log in over ssh as root.
   Handle `initial-setup` over ssh if it blocks. After 10 minutes without
   contact, ask for a photo of the screen.
8. Check `hostnamectl`, kernel, architecture, root filesystem size, and
   `uas` versus `usb-storage`. On I/O errors or resets propose
   `usb-storage.quirks=<vid>:<pid>:u`.

Boot chain for reference: EEPROM, `start4.elf`, U-Boot, GRUB (EFI).

## Phase 3: host baseline

One idempotent Ansible playbook in `ansible/` (Ansible is already on the
workstation), run over ssh:

- Hostname, timezone Europe/Amsterdam, chrony, full `dnf upgrade`, reboot.
- User `tedsluis` in `wheel` with the public key; sshd key-only.
- Podman (Fedora 45 ships 6.2.1) and `podman.socket`; assert Podman >= 5.4
  and systemd >= 254.
- SDR: blacklist the DVB modules in `/etc/modprobe.d/` (`dvb_usb_rtl28xxu`,
  `rtl2832`, `rtl2832_sdr`, `r820t`, `rtl2830`, `rtl2838`, `dvb_core`,
  `dvb_usb_v2`, `dvb_usb_rtl2832u`). SELinux-clean USB access for the
  container: to be determined on the host (candidates: the
  `container_use_devices` boolean, or a udev rule with `AddDevice=`).
- firewalld: rich rules for the web UI ports and the local subnet. They have
  no effect on ports published by Podman, which are reachable from every
  source that can route to the Pi (accepted by the owner, see STATUS).
- `dnf5-automatic` with a proposed reboot window.
- For the receivers (added 2027-01-02, tag `sdr-tuning`): CPU governor
  `performance` and 256 MB of usbfs memory, on the kernel command line and
  applied to the running system. Reason in phase 9.

Check: the playbook runs twice with no changes on the second run.

## Phase 4: stack as quadlets with Materia

- Components `ultrafeeder` and `piaware`, plus a shared `.network`.
- ultrafeeder: `READSB_DEVICE_TYPE=rtlsdr`, `READSB_GAIN=auto`, location from
  encrypted attributes, tmpfs `/run:exec,size=256M`, volumes for
  `globe_history` and `graphs1090`, USB passthrough as above.
- piaware: `BEASTHOST=ultrafeeder`, `RECEIVER_TYPE=relay`,
  `MLAT_RESULTS_BEASTHOST=ultrafeeder`, `MLAT_RESULTS_BEASTPORT=31004`,
  `FEEDER_ID` from encrypted attributes, tmpfs `/run:exec,size=64M` and
  `/var/log`. UAT stays off (USA only).
- ultrafeeder also publishes its Beast output (30005) and the Beast output
  of mlathub (31005) on the host, read-only, for a map on another machine
  (added 2026-12-26). The Beast inputs stay on the container network.
- Materia `v0.8.3` as root containerized quadlet plus timer against `main`;
  decryption key only under `/etc/materia/`.
- `materia plan` shown to the owner, then `materia update`.
- New feeder id if needed: run the piaware image briefly, read
  "my feeder ID", owner claims it at
  `https://flightaware.com/adsb/piaware/claim` and sets the location. STOP.

Check: both services active and healthy, aircraft on the map, piaware
connected to FlightAware, MLAT active.

## Phase 5: CI in GitHub Actions

1. Lint: `actionlint`, `shellcheck`, `yamllint`, TOML check,
   `renovate-config-validator --strict`.
2. Quadlet validation: render with test attributes, then
   `QUADLET_UNIT_DIRS=... podman-system-generator --dryrun` inside a
   Fedora 45 container.
3. Integration on `ubuntu-24.04-arm`: privileged systemd Fedora 45 container
   started with `podman run` (not `jobs.<id>.container`), `materia update`
   against the PR branch with test attributes, ultrafeeder in net-only mode
   fed with Beast frames on port 30004, assert the message counter rises,
   web UIs answer, and piaware logs its Beast connection to ultrafeeder.
4. piaware in CI runs on an internal network with a dummy feeder id so it
   cannot reach FlightAware.

Unverified: this exact nested setup on the arm runner, and arm runners for
private repositories.

## Phase 6: Renovate

- `quadlet` manager with `managerFilePatterns` extended for
  `*.container.gotmpl` (unverified that the INI parser accepts our templates;
  fallback is a regex custom manager).
- Images pinned as `latest@sha256:...` with digest updates, because upstream
  only recommends `latest` and its `latest-build-N` tags are not semver.
- Renovate also updates the Materia version, GitHub Actions (pinned by
  digest) and CI tools.
- Automerge after required checks, with a schedule and grouping.

## Phase 7: post-rollout verification on the Pi

- Health check script plus systemd timer, deployed as a Materia component:
  services healthy, `.messages` in `/run/readsb/aircraft.json` increasing,
  piaware connected to FlightAware.
- Alerting through the channel from question 7, built after approval.
- README: rollback by reverting the commit; test once on purpose.

## Phase 8: second receiver

A second RTL-SDR stick on 1090 MHz with its own antenna. The research behind
this phase (hardware limits, FlightAware and MLAT, alternatives, tests) is
an architecture study that is kept outside git.

Decisions of the owner (2026-12-29):

- Two independent chains on the Pi, one per stick: each its own ultrafeeder,
  piaware, feeder id, MLAT client, network and volumes. Nothing on the Pi
  combines the two.
- Both chains feed FlightAware and the PiAware app on Home Assistant; the
  app combines them with its own receiver. The goal is better coverage on
  the owner's own map.
- The Pi gets the official 3 A power supply; both sticks go on a powered
  USB hub. In practice (2026-12-29) both sticks are plugged straight into
  the Pi and the hub waits until under-voltage returns.
- Ports for the second chain: 8082 (map), 8083 (SkyAware), 30015 (Beast)
  and 31015 (MLAT results).
- Antennas: the passive Jetvision Diapason MCX on the first stick
  (`00000001`) and the active Jetvision Diapason with its external bias tee
  on the second (`00001092`), mounted one below the other. The bias tee of
  the stick stays off.

Why two chains and no combined feed: Beast timestamps count the sample
clock of one stick. An MLAT client that reads two sticks through one
decoder gets two unrelated clocks, so every MLAT client reads exactly one
decoder, and a decoder reads exactly one stick.

Steps, each its own pull request:

1. Host check: count under-voltage and USB events from the kernel log and
   check the SDR serials. The check takes the messages from the journal
   with `_TRANSPORT=kernel`, because `journalctl -k` shows only the current
   boot.
2. Power supply and powered hub (owner). Check: seven days without an
   under-voltage or USB alert. Done differently: the owner replaced the
   power supply and plugged in the second stick on the same day, without
   the hub; the host check of step 1 does the watching.
3. Pin the existing decoder to serial `00000001` and turn names, ports and
   secret names in the templates into variables, without changing the
   rendered units otherwise. This must be rolled out before the second
   stick is plugged in: readsb picks the first device when no serial is
   given.
4. Scripts: write a serial to a stick on the workstation; set a single
   secret without replacing the others.
5. Health check per chain.
6. Components `ultrafeeder-rx2` and `piaware-rx2`, a second CI host with
   both chains, and lint checks for unique serials, names, ports and
   volumes.
7. Plug in the second stick (owner), enable the second chain, add it to the
   Home Assistant app.
8. Compare the coverage of both receivers over several weeks
   (`scripts/coverage-compare.py`).

How it was built, where that differs from what one would expect:

- The second chain is a pair of components with copies of the templates,
  not one component used twice: a Materia host lists a component once.
  `ci/check-receivers.py` keeps the copies identical, so an image update
  from Renovate must change both files in one pull request.
- Podman secrets made by Materia are named after the attribute only, so the
  attributes of the second chain have their own names (`latitudeRx2`,
  `longitudeRx2`, `feederIdRx2`).
- The integration job runs the test twice in one job, with one and with two
  receivers, so that the required check keeps its name.
- readsb gets the full eight-digit serial; it reads a short number as a
  device index.

## Phase 9: replace both receivers

Decided by the owner on 2026-12-30. Nothing is prepared or built for a
receiver before it has arrived (owner, 2026-12-30). The Airspy Mini arrived
on 2027-01-02, so chain 2 goes first; the Pro Stick Plus follows when it is
there. The order was the other way round until then; the method is the
same: one chain changes, the other is the reference.

| Chain | Antenna | Stick until now | New receiver |
|---|---|---|---|
| 1 | passive Jetvision Diapason | generic RTL2832U/R820T2 | FlightAware Pro Stick Plus |
| 2 | active Jetvision Active Diapason, external 5 V bias tee | generic RTL2832U/R820T2 | Airspy Mini |

The antennas stay as they are. The goal is better reception per chain and a
better combined map, without losing the feeds, MLAT, monitoring or stability.
No improvement is promised: both choices are hypotheses that the coverage
measurement must confirm.

Why these receivers:

- Chain 1, Pro Stick Plus. The passive antenna has no amplifier and about
  3 m of cable. The stick adds an amplifier (19 dB, noise figure 0.4 dB), a
  1090 MHz filter and a 0.5 ppm oscillator, and stays an RTL-SDR, so readsb
  reads it as it is. Limits: the amplifier sits after the cable, so the
  cable loss still counts, and the filter sits after the amplifier, so a
  very strong out-of-band signal can still overload it.
- Chain 2, Airspy Mini. The antenna already has a 21 dB amplifier, so more
  gain at the receiver does not help; the Pro Stick Plus would be overloaded
  there. The Airspy offers what an RTL stick cannot: a 12 bit converter and
  12 MSPS, for weak signals next to strong ones and for overlapping
  messages in busy airspace, and a 0.5 ppm oscillator. The 12 MSPS is the
  rate of `airspy_adsb`, not of the product page, which lists 10, 6 and 3
  MSPS IQ. The RTL-SDR Blog V3
  was considered for this chain and rejected: it would only make the clock
  more stable.
- Oscillators. Both generic sticks are about 35 ppm off, and the MLAT
  clients report "clock unstable" a few times a day. NTP, the network and
  CPU load were ruled out on 2026-12-30; the night reports fit low traffic,
  two daytime reports are unexplained. Better oscillators may help; that is
  not proven.

Baseline of 2026-12-30, three hours of daytime with
`scripts/coverage-compare.py` (shares are of what both receivers heard
together, not of all traffic):

| | Chain 1 (passive) | Chain 2 (active) |
|---|---|---|
| Position slots received | 44.9 % | 99.8 % |
| Position slots only this chain | 0.2 % | 55.1 % |
| Furthest position | 262 km | 395 km |
| Share at 100 to 200 km | 46.6 % | 99.9 % |
| Share at 200 to 300 km | 3.2 % | 100 % |
| Share below 3000 ft | 23.8 % | 95.9 % |

Chain 2 decides the map today. A better chain 1 may therefore add mostly
overlap; low traffic is where both chains miss most, and that depends on
the antenna position more than on the receiver.

Upstream facts for the Airspy, read on 2027-01-02 (README of
`sdr-enthusiasts/airspy_adsb`, README of the ultrafeeder image,
`wiedehopf/airspy-conf`, airspy.com):

- `ghcr.io/sdr-enthusiasts/airspy_adsb` runs on arm64 and listens with
  Beast on port 30005; ultrafeeder connects to it. With
  `AIRSPY_ADSB_STATS=true` it serves `/stats.json` on port 80.
- Variables: `AIRSPY_ADSB_SERIAL` (prefix `0x` for a hexadecimal serial),
  `AIRSPY_ADSB_SAMPLE_RATE` (12 or 20), `AIRSPY_ADSB_BIT_PACKING`,
  `AIRSPY_ADSB_RF_GAIN` (0 to 21 or `auto`, default `auto`),
  `AIRSPY_ADSB_BIAS_TEE` (off unless set), `AIRSPY_ADSB_CPUTIME_TARGET`,
  `AIRSPY_ADSB_PREAMBLE_FILTER_MAX`, `AIRSPY_ADSB_PREAMBLE_FILTER_NONCRC`,
  `AIRSPY_ADSB_TIMEOUT`.
- The upstream example mounts `/dev/bus/usb` read-only, with the cgroup rule
  `c 189:* rwm` and tmpfs on `/run` (exec), `/tmp` and `/var/log`.
- ultrafeeder side: no `READSB_DEVICE_TYPE`, no `READSB_GAIN`,
  `ULTRAFEEDER_CONFIG=adsb,<host>,30005,beast_in`, and for the graphs
  `ENABLE_AIRSPY=true` with `URL_AIRSPY=http://<host>`. The statistics
  come over HTTP; no shared volume. The `airspy_adsb` example also sets
  `READSB_NET_ONLY=true`; the ultrafeeder README only says to leave the
  device type unset, which is what CI has always done, so it is not set.
- The image has no health check (read from its config). `/healthcheck.sh`
  of ultrafeeder (read on the Pi) looks at the age of `aircraft.json` and
  at its own services, not at incoming data: an Airspy that delivers
  nothing does not get the ultrafeeder killed. The readsb message counter
  of the health check is what notices it.
- 20 MSPS is not officially supported on the Mini, needs extra cooling and
  causes MLAT trouble sooner; 12 MSPS it is.
- The bias tee of the Airspy gives 4.5 V with a budget of 50 mA. It stays
  off: the external bias tee feeds the antenna. Maximum RF input +10 dBm.
- `airspy_adsb` needs firmware 1.0 rc7 or newer on the Airspy.
- Unverified, the documentation does not settle it: the current the Mini
  draws, and whether MLAT synchronizes through readsb on the real device.
  That readsb passes the timestamps of a Beast source on unchanged is
  tested in CI with a stand-in source.

Design for chain 2:

- A new component `airspy-rx2` with one container `airspy-rx2` on the
  network `adsb-rx2`: image pinned by digest, serial from the manifest,
  12 MSPS, bit packing, gain `auto` to start with, statistics on, bias tee
  not set, CPU target and preamble filter as in the upstream example. No
  published ports. Renovate does not automerge this image: CI cannot run
  it, like the fan image.
- The container starts narrower than the ultrafeeders (review finding
  R2-PODMAN-001): `/dev/bus/usb` read-only as upstream does, and
  `NoNewPrivileges=true`. Tried on the workstation without a device on
  2027-01-02: the image starts with it. Without any capabilities the web
  server for the statistics does not start, so the default capabilities
  stay. Whether it opens the Airspy this way shows in step 7.
- The ultrafeeder templates stay identical in both chains
  (`ci/check-receivers.py`). They get one new default, `beastSource`, empty
  for a receiver with its own stick. When it is set the template adds
  the `ULTRAFEEDER_CONFIG` line and `After=` and `Wants=` on the source; a
  second default, `airspyGraphs`, adds `ENABLE_AIRSPY` and `URL_AIRSPY`
  (off for the stand-in of CI, which has no statistics). `sdrEnabled` must
  then be false, so the ultrafeeder of chain 2 no longer gets the USB bus.
  CI already runs the ultrafeeders with `sdrEnabled = false`; that branch
  exists and is tested.
- piaware-rx2 and its feeder id do not change: it keeps reading
  `ultrafeeder-rx2`, so MLAT still sees one clock, that of the Airspy.
  Fallback when the timestamps do not survive readsb: `beastHost` of
  piaware-rx2 becomes `airspy-rx2`.
- `ci/check-receivers.py`: a receiver has either an eight-digit `sdrSerial`
  or a `beastSource` that the host runs on the same network, never both;
  at most one ultrafeeder reads a source. The serial of the Airspy has its
  own format and its own check.
- Host check: `sdrSerials` holds what sysfs shows for each receiver; the
  value for the Airspy is read from the real device first (step 1). The
  check also compares the USB vendor and product id (review finding
  R2-MON-002), so another device with the same serial does not pass.
- Health check: the chain gets a third member,
  `ultrafeeder-rx2:piaware-rx2:airspy-rx2`; when it is there, the check
  tests that its service is active and names it in the alert. The readsb
  message counter stays the proof that data flows.
- CI: the host `ci-dual` does not run `airspy-rx2` (no stick). A stand-in
  container on `adsb-rx2` serves the Beast test frames on port 30005 and
  `beastSource` of the CI host points at it. The test asserts that the
  counter of the second receiver rises, that the first stays still, that
  piaware-rx2 connects, and that the frames leave the ultrafeeder with the
  timestamps they came in with (`ci/beast-read.py`, after review finding
  R2-CI-003 is fixed).
- No new secrets, no new firewall rules, no change to the DVB blacklist or
  SELinux. `container_use_devices` is already on.

Order for chain 2 (Airspy Mini), each step its own pull request where it
changes the repository:

1. Identify (owner, workstation). Done on 2027-01-02, nothing written to
   the device; the values are in `local/host-facts.md`. USB id
   `1d50:60a1`; sysfs shows the serial as `AIRSPY SN:637862DC2F4528D7`,
   `airspy_adsb` wants `0x637862DC2F4528D7`; firmware 1.0.0-rc10, newer
   than the rc7 that `airspy_adsb` needs. The device declares at most
   500 mA; what it really draws is still unknown. The serial in sysfs
   contains a space, so `sdrSerials` of the host check can no longer be a
   list separated by spaces: the host check gets one entry per receiver as
   `<vendor>:<product>=<serial>`, separated by semicolons.
2. Baseline. The coverage recording with the current sticks runs since
   2026-12-30. Before it is used, `scripts/coverage-compare.py` gets the
   fixes of review finding R2-CODE-003 (below), so that before and after
   are measured the same way.
3. Monitoring first: the fixes of R2-MON-001 and R2-MON-002 (below) are
   rolled out before the hardware changes. The temperature and USB alerts
   are the safety net of this experiment and must not read "ok" when a
   reading is missing.
4. Build with the chain still on the RTL stick: the `beastSource` branch,
   the component `airspy-rx2` (not yet on the production host), the
   checker, the stand-in test in CI. Built on 2027-01-02. The rendered
   units of the Pi must not change in this step; that is checked on the
   Pi after the rollout (no restart of a receiver).
5. STOP (physical). The owner replaces stick `00001092` by the Airspy Mini:
   SMA to the DC-blocked side of the external bias tee, which keeps
   feeding the active antenna; never two DC supplies on one cable. Which
   USB port is decided then; the powered hub is at hand. Between pulling
   the stick and the next step chain 2 is down and its alerts are expected.
6. Switch the manifest in one pull request: `airspy-rx2` on the production
   host, `sdrEnabled = false` and `beastSource` for `ultrafeeder-rx2`,
   `sdrSerials` and `chains` of the health check. Going back is reverting
   this pull request and putting the stick back.
7. Check on the Pi, in this order: `airspy-rx2` runs and opened the right
   device; no lost samples in `/stats.json`; the readsb counter of chain 2
   rises; piaware-rx2 connected and its MLAT client synchronized;
   under-voltage and USB events zero; per-core CPU load and temperature
   (the fan follows); chain 1 undisturbed. When MLAT does not synchronize:
   the fallback above.
   Found on 2027-01-02: MLAT of chain 2 reports "clock unstable" in every
   status line, also after a restart of `piaware-rx2`, without reported
   lost buffers. Ruled out by trying: CPU governor `performance` and more
   usbfs memory (kept, `ansible/host.yml`, tag `sdr-tuning`), and the RTL
   stick on the shared USB 2.0 hub (chain 1 stopped for half an hour).
   Measured: the Beast timestamps of chain 2 fall behind those of chain 1
   by odd multiples of 4096 samples a few times in five minutes. That is
   the block of the firmware with bit packing on, so the loss is in the
   stick and the Beast path after the decoder is not involved. Measures in
   this order, one per pull request, each followed by a restart of
   `piaware-rx2` and ten minutes of measuring the steps: (a) bit packing
   off: done, loses less but not nothing, stays off; (b) a fixed gain:
   dropped, the steps occur with the gain constant; (c) a load test on the
   host: more steps under load, not tied to the disk alone; (d) the stick
   on the workstation, which separates the Pi from the stick, and a
   powered hub (owner). If the Pi cannot fetch the blocks in time whatever
   is tried: MLAT on chain 1 only, or one chain on a second host.
   The fallback above is not needed for this and is incomplete as written:
   the template of piaware uses `beastHost` also for the unit order and
   for the address of the MLAT results, and `ci/check-receivers.py` allows
   only an ultrafeeder there.
8. 24 to 48 hours for stability (under-voltage, USB, lost samples, MLAT,
   temperature), then about a week of coverage against chain 1 as the
   reference, over comparable hours. Gain is tuned only after the first
   stable day, one change at a time. Message counts of readsb and
   airspy_adsb are not comparable; position slots are.

To verify on the hardware before relying on it:

- that readsb passes the Airspy timestamps on to piaware unchanged, so MLAT
  keeps working (otherwise piaware reads the Airspy container directly);
- lost samples, per-core CPU load and temperature with both receivers and
  the SSD on the one USB controller (calculated USB load about 23 MB/s on
  the shared USB 2 bus: 18 MB/s for 12 MSPS with bit packing (24 without) plus about
  5 MB/s for the RTL stick; 20 MSPS is not planned);
- the current the receivers draw. The Pi gives 1.2 A to all USB ports
  together, whatever the power supply; the Pro Stick Plus takes 300 mA and
  the Airspy is not specified. Have the powered hub at hand;
- that a restart of `airspy-rx2` alone, and a reboot, bring the chain back
  without help, and what the ultrafeeder health check does meanwhile (it
  kills an unhealthy ultrafeeder);
- the antenna connectors: both receivers have SMA.

Chain 1 (Pro Stick Plus), when it has arrived and chain 2 is stable:

- Only the serial changes. The new stick keeps the serial it comes with,
  and `sdrSerial`, `sdrSerials` and the serials in
  `ci/integration-test.sh` follow, provided it is eight digits and differs
  from every other receiver. `scripts/set-sdr-serial.sh` is not tested
  with this stick and has the gaps of review finding R2-CODE-002; it is
  used only when the serial is unusable, and after those gaps are closed.
- STOP (physical): the owner swaps the stick; chain 2 is the reference.
- The same checks and the same waiting as steps 7 and 8 above.

## Follow-up of the review of 2027-01-02

An independent review of the repository and the running Pi (report kept
outside git, finding ids `R2-…`). Every finding was checked against the
code on 2027-01-02. This is what the stack takes from it, in the order it
is built. Each item is its own pull request with the test named in it.

Before the Airspy goes in:

1. Host check reports a missing reading as a problem (R2-MON-002,
   confirmed by reading). Today a failed `df`, an unreadable temperature,
   a failed journal query, a failed `systemctl` or a missing `SUPPORT_END`
   all read as "ok". Every reading is checked for success and shape before
   it is compared; "unavailable" is a problem of its own. An empty kernel
   log is fine, a failed query is not. The SDR check also compares vendor
   and product id. Test: the cases in `ci/integration-test.sh`, with
   stubs for each failing source.
2. Health check survives bad input and checks the chains side by side
   (R2-MON-001, reproduced: a counter of `null` or text ends the script
   with exit 1 before any alert, for both chains; an empty first reading
   counts as growth). The counter must be a whole number twice. The chains
   run next to each other instead of one after the other, so the second
   chain no longer waits up to an hour for the first; `After=` names the
   units of every chain; `timeout` gets `--kill-after`. The README states
   the resulting worst case instead of "75 minutes". Test: empty, `null`,
   text, a reset counter, and one chain that hangs while the other
   reports.
3. Coverage measurement compares like with like (R2-CODE-003, confirmed by
   reading). A poll in which one receiver did not answer is dropped and
   counted as rejected, instead of counting everything the other heard as
   exclusive. Positions of type `adsr` and `tisb` are left out, like MLAT:
   they were not received here. A reply whose `now` did not advance is
   stale and rejected. The report can select hours, so a baseline is
   repeatable. The baseline of 2026-12-30 had no failed polls and stays
   valid.

With the Airspy work:

4. `ci/beast-read.py` reads frames by their length (R2-CI-003, confirmed by
   reading): type decides the length, doubled `0x1a` is undone while
   reading, a short frame is not counted. The stand-in test of phase 9
   relies on it.
5. `ci/check-receivers.py` checks what a host really gets (R2-CI-002): the
   defaults with the overrides of the CI vaults applied, the names of the
   volumes, and that every secret a template uses is declared. It is
   rewritten for `beastSource` anyway.
6. The integration test also tries the other chain by address, not only by
   name, in both directions, and checks the map and SkyAware of the second
   receiver (rest of R2-CI-001). The part of that finding about a
   comparison of a counter with itself is wrong: the counter is read again
   before it is compared.

After that, small and independent:

7. `adsb-notify.sh` takes a lock per key and accepts only `ok` or `fail`
   as the stored state (R2-MON-003).
8. `mirror-fedora.yml` resolves the digest of the source once, copies that
   digest and compares with it, instead of reading the moving tag twice
   (R2-SUPPLY-001).
9. `scripts/set-secrets.sh`: the run without an argument refuses to
   replace a vault that already has a second receiver, stops when the
   existing feeder id cannot be read, checks the ranges of the
   coordinates, does not echo what is typed and cleans up its temporary
   file (R2-CODE-001). Not needed for the Airspy: no secret changes.
10. README: the order of a rebuild with two vault scopes, the restart a
    rotated secret needs, and the real alert delays (R2-DOC-001,
    R2-GITOPS-003).

Decided by the owner on 2027-01-02: the order above is approved, and these
are not done:

- R2-SEC-002: the firewalld zone stays as it is. (The review saw the
  interface in the zone `trusted`; the playbook does not set a zone.)
- R2-SEC-003: the ntfy topic is not rotated.
- R2-DR-001: no further copy of the age key.
- R2-HOST-002: root login over ssh with the key stays.
- R2-SEC-001: the owner can push to `main` past the required checks;
  accepted for now on 2026-12-26 (SEC-002), unchanged.

Not taken over, with the reason:

- R2-SUPPLY-002 (signatures, SBOM, a gate on scanner results): too heavy
  for one home station, and the scanner counts say little about what is
  reachable here. Digest pins and CI stay the control. Whether upstream
  signs its images was not checked.
- R2-GITOPS-002 (interrupted Materia run): a property of Materia 0.8.3,
  not seen on the Pi; the recovery by hand is in the README. Revisit with
  a new Materia release.
- R2-HOST-001 (Ansible handlers after an interrupted run): only matters
  during a rebuild; goes with a rebuild rehearsal, if the owner wants one.
- R2-PODMAN-001 for the existing containers: narrowing USB access of a
  working decoder is a risk of its own. The new Airspy container starts
  narrow; chain 1 follows when its stick is replaced, if that went well.
- R2-CODE-002: the recovery card script has done its work; the serial
  script is avoided in phase 9 (see chain 1 above).
- R2-CI-004, R2-CI-005, R2-HW-001, R2-FAN-001, R2-ARCH-001: known, recorded
  in `docs/STATUS.md` or accepted earlier; no work.

## Fan control

Not a phase of the original brief. The case fan (official Raspberry Pi 4
Case Fan, three leads on pins 4, 6 and 12) is controlled by the component
`fan`: one container that reads the CPU temperature and drives GPIO 18 with
software PWM. Script, image, tests and measurements live in
`tedsluis/raspberry-pi-pwm-fan-control`; this repository only pins the image
and sets the options.

- Only the Pi runs the component. The CI hosts have no GPIO, so CI checks
  the syntax of the files and nothing else, and Renovate does not automerge
  updates of this image.
- The container gets `/dev/gpiochip0` and nothing else: no network, no
  capabilities, a read-only root filesystem. SELinux allows the device
  through the boolean `container_use_devices`, which the playbook already
  sets for the SDR sticks.
- Fail safe: the script claims the line with the internal pull-up. When the
  container stops, crashes or is killed, the line is released and the fan
  runs at full speed. The pull-up is lost at a reboot; what the fan does
  between power-on and the start of the service is recorded in
  `docs/STATUS.md`.
- No device-tree overlay and no change to `config.txt`.
- The host check already alerts on failed units and on 80 degrees.
