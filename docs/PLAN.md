# Plan

All phases below are implemented; of phase 8 the comparison of the coverage
is still running. `docs/STATUS.md` tracks what is proven and what is still
open. This document records the design and the reasons.

Upstream facts below were checked on 2026-12-25. "Unverified" means the
documentation did not settle it and it must be tested.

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

Decided by the owner on 2026-12-30. Both receivers are ordered. Nothing is
prepared or built before they have arrived (owner, 2026-12-30).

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
  messages in busy airspace, and a 0.5 ppm oscillator. The RTL-SDR Blog V3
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

What the code needs, found by reading it on 2026-12-30 (nothing built):

- Chain 1: only the serial. Either the new stick gets serial `00000001`
  (no change), or it keeps its own and `sdrSerial`, `sdrSerials` and the
  serials in `ci/integration-test.sh` change. `scripts/set-sdr-serial.sh`
  is not tested with this stick.
- Chain 2: readsb cannot read an Airspy. A new component runs
  `ghcr.io/sdr-enthusiasts/airspy_adsb` (pinned by digest, the USB bus
  mounted, serial of the Airspy, 12 MSPS, bit packing, bias tee not set)
  and offers Beast on port 30005 inside the network of the chain. The
  ultrafeeder of the chain runs net-only and reads it
  (`adsb,<host>,30005,beast_in`, `ENABLE_AIRSPY`, `URL_AIRSPY`). piaware
  and the feeder id stay.
- The ultrafeeder templates of both chains must stay identical
  (`ci/check-receivers.py`), so the Airspy variant becomes a branch in the
  shared template, chosen by a default in the manifest.
- `ci/check-receivers.py` expects an eight-digit `sdrSerial` for every
  ultrafeeder and does not know the new kind of component.
- The host check compares the `serial` file in sysfs with the expected
  serial; how an Airspy shows up there must be read from the real device.
- The health check still works through the readsb message counter; a check
  that the Airspy service is active makes the alert more precise.
- CI has no stick: the CI host does not run the Airspy component, and the
  net-only branch needs a test with a stand-in Beast source.
- No new firewall rules, no change to the DVB blacklist or SELinux.

To verify on the hardware before relying on it:

- that readsb passes the Airspy timestamps on to piaware unchanged, so MLAT
  keeps working (otherwise piaware reads the Airspy container directly);
- lost samples, per-core CPU load and temperature with both receivers and
  the SSD on the one USB controller (calculated USB load about 23 MB/s on
  the shared USB 2 bus; 20 MSPS is not planned);
- the current the receivers draw. The Pi gives 1.2 A to all USB ports
  together, whatever the power supply; the Pro Stick Plus takes 300 mA and
  the Airspy is not specified. Have the powered hub at hand.
- the antenna connectors: both receivers have SMA. The external bias tee
  keeps feeding the active antenna; never two DC supplies on one cable.

Order, once the receivers are there:

1. Keep recording the coverage with the current sticks until then, for a
   baseline of days instead of hours.
2. Replace the stick of chain 1; chain 2 is the reference. Compare over
   comparable hours.
3. Build and test the Airspy variant in CI with the chain still on the RTL
   stick, then replace the stick of chain 2 and switch the manifest; chain
   1 is the reference. Going back is the same switch reversed.
4. Per step: 24 to 48 hours for stability (under-voltage, USB, lost
   samples, MLAT), about a week for coverage. Message counts of readsb and
   airspy_adsb are not comparable; position slots are.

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
