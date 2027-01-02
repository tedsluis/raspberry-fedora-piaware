# raspberry-fedora-piaware

A Raspberry Pi 4B (8 GB) that boots Fedora Server 45 from a USB SSD and runs
two PiAware ADS-B receivers, each on its own SDR stick, as rootful Podman
quadlets, deployed by [Materia](https://primamateria.systems) from this
repository.

Updates arrive as Renovate pull requests, are tested in GitHub Actions,
merged automatically, rolled out by Materia on the Pi and verified by a
health check. After the first installation no manual work is needed.

Progress and open points: [docs/STATUS.md](docs/STATUS.md). Design decisions
and deviations from upstream documentation: [docs/PLAN.md](docs/PLAN.md).

## How it works

### Deployment chain and trust boundaries

Whatever is on `main` runs as root on the Pi within 15 minutes. The GitHub
account, the branch protection of `main` and the CI test are therefore the
security boundary of the Pi.

```mermaid
flowchart LR
  subgraph upstream["Upstream (not controlled)"]
    IMG["ghcr.io images<br/>ultrafeeder, piaware, materia"]
  end
  subgraph github["GitHub (write access to main = root on the Pi)"]
    REN["Renovate app<br/>01:00-03:00"] -->|PR with new digest| PR["Pull request"]
    PR --> CI["CI: Lint + Integration arm64<br/>no SDR, no FlightAware, fake secrets"]
    CI -->|green: automerge| MAIN["main"]
    OWNER["Owner<br/>pull requests, admin can bypass"] --> MAIN
  end
  subgraph pi["Raspberry Pi (home LAN)"]
    MAT["materia-update.timer<br/>every 15 min, root, Podman socket"] --> Q["quadlets, units, scripts"]
    Q --> SVC["ultrafeeder, piaware<br/>ultrafeeder-rx2, piaware-rx2"]
    MAT --> HC["adsb-healthcheck"]
    KEY["age key /etc/materia/key.txt"] --> MAT
  end
  IMG -. digest lookup .-> REN
  MAIN -->|https pull, no signature check| MAT
  IMG -->|pull at service restart| SVC
```

### ADS-B data flows

The diagram shows one receiver. The second one is the same chain with its
own stick, containers and network; its host ports are 8082, 8083, 30015 and
31015. See "Two receivers" below.

```mermaid
flowchart LR
  SDR["RTL2832U stick"] -->|USB| RSB["readsb<br/>(ultrafeeder)"]
  RSB -->|files in /run| WEB1["nginx: tar1090, graphs1090<br/>container :80"]
  RSB -->|"Beast TCP :30005 (adsb network)"| BS["beast-splitter<br/>(piaware)"]
  BS --> D1090["dump1090-fa (net only)"]
  D1090 --> FAUP["faup1090"] --> PIA["piaware"]
  D1090 --> MLC["fa-mlat-client"]
  PIA -->|"TLS, TCP 1200"| FA["FlightAware"]
  MLC -->|UDP, port per session| FA
  FA -->|MLAT results over TCP 1200| MLC
  MLC -->|"Beast TCP :31004"| HUB["mlathub (ultrafeeder)"] -->|"localhost :30004"| RSB
  D1090 --> WEB2["lighttpd: SkyAware<br/>container :8080"]
  LAN["Any device that can reach the Pi"] -->|"host :8080"| WEB1
  LAN -->|"host :8081"| WEB2
  RSB -->|"Beast out, host :30005"| MAP["A map on another machine<br/>(optional)"]
  HUB -->|"MLAT results, host :31005"| MAP
```

Ports 22 (ssh), 8080, 8081, 30005 and 31005 are reachable on the Pi, and
8082, 8083, 30015 and 31015 for the second receiver. The 30000 and 31000
ports are read-only Beast outputs, so that another machine on the network
can show a receiver on its own map: 30005 and 30015 have the aircraft,
31005 and 31015 the MLAT results. The Beast inputs exist on the container network
only, so nothing can be fed into the stack from outside. MLAT results are
shown on the map and are not sent back to FlightAware; do not pass them on
to other sites either (FlightAware's MLAT results licence). All connections
to the outside are outgoing; no port forwarding on the router is needed.

A machine that reads these ports must use them for display only. Feeding
FlightAware or another network from data that mixes this receiver with
another one breaks MLAT; every receiver feeds by itself.

### Monitoring and recovery

```mermaid
flowchart TB
  T1["materia-update.timer<br/>every 15 min"] --> M["materia update"]
  M -->|exit 0| OK["materia-ok + adsb-healthcheck"]
  M -->|"exit 1 or timeout (45 min)"| F["materia-failed"]
  T2["adsb-healthcheck.timer<br/>every 15 min"] --> H["adsb-healthcheck.sh<br/>5 checks per receiver,<br/>each retried 10 min,<br/>one alert per receiver"]
  OK --> H
  T3["adsb-hostcheck.timer<br/>hourly"] --> HO["adsb-hostcheck.sh<br/>disk, failed units, voltage, USB,<br/>SDR sticks, temperature,<br/>Fedora end of life"]
  H --> N["adsb-notify.sh<br/>on state change, daily reminder"]
  HO --> N
  F --> N
  N -->|https| NTFY["ntfy topic"] --> PHONE["Owner's phone"]
  PODH["Podman HealthCmd"] -->|"ultrafeeder unhealthy: kill"| SYSD["systemd Restart=on-failure<br/>every 30 s, never gives up"]
  SYSD --> CT["containers"]
  WD["Hardware watchdog"] -->|"systemd hangs 15 s: reset"| PIHOST["Pi"]
  FAW["FlightAware<br/>no data for 12 hours"] -->|e-mail| PHONE
  X["Pi down or offline"] -. no alert from the Pi itself .-> PHONE
```

Every alert except FlightAware's own comes from the Pi. When the Pi is down
or offline, the only signal is FlightAware's notification.

### Parts

| Part | What | Where |
|------|------|-------|
| ultrafeeder | readsb on the RTL2832U stick, tar1090 map on port 8080 | `components/ultrafeeder` |
| piaware | feeds FlightAware, returns MLAT results, SkyAware on port 8081 | `components/piaware` |
| ultrafeeder-rx2, piaware-rx2 | a second receiver on its own stick (an Airspy Mini, see airspy-rx2): map on port 8082, SkyAware on 8083, Beast outputs on 30015 and 31015 | `components/ultrafeeder-rx2`, `components/piaware-rx2` |
| airspy-rx2 | `airspy_adsb` decodes for the Airspy Mini, the stick of the second receiver; `ultrafeeder-rx2` reads its Beast output inside the network of that receiver | `components/airspy-rx2` |
| fan | PWM control of the case fan on GPIO 18, by CPU temperature; only on the Pi, not in CI | `components/fan` |
| materia | Materia's own quadlet and timer | `components/materia` |
| healthcheck | checks the stack after each rollout and every 15 minutes | `components/healthcheck` |
| host baseline | users, ssh, firewall, updates, Materia bootstrap | `ansible/host.yml` |

Images are pinned as `tag@sha256:digest`. Versions change only through git;
`podman auto-update` is disabled.

### Two receivers

A second SDR stick with its own antenna runs as a second, separate chain:
its own ultrafeeder, piaware, feeder id, network and volumes. Nothing on the
Pi combines the two. A map on another machine can read both Beast outputs
and combine them there.

The chains must stay separate because of MLAT. Beast timestamps count the
sample clock of one stick, and an MLAT client that reads two sticks through
one decoder gets two unrelated clocks. So every decoder reads exactly one
stick, chosen by its serial, and every piaware reads exactly one decoder.
Never point a feeder at a decoder that combines receivers.

The second chain uses the same templates as the first; the files under
`components/ultrafeeder-rx2` and `components/piaware-rx2` are copies that
`ci/check-receivers.py` keeps identical. Everything that tells the receivers
apart (names, ports, serial, secret names) is a default in their
`MANIFEST.toml`. To switch the second receiver on or off, change the
component list of the host in `MANIFEST.toml` and `chains` and `sdrSerials`
in `components/healthcheck/MANIFEST.toml`; the lint job checks that they
agree. Removing the components keeps the volumes with their history.

`scripts/coverage-compare.py` shows what each receiver adds to the other. It
reads `data/aircraft.json` of the receivers every ten seconds and counts, per
distance, altitude and direction, the positions that both or only one of
them received:

```sh
scripts/coverage-compare.py record rx1=http://<address>:8080 rx2=http://<address>:8082
scripts/coverage-compare.py report
```

## Repository layout

```
MANIFEST.toml          which host runs which Materia components
components/            Materia components (quadlets, units, scripts)
attributes/            sops-encrypted secrets for the Pi
ci/                    integration test, lint checks, test attributes, test host image
ansible/               host baseline playbook
scripts/               recovery card, secrets, SDR serial and coverage helpers
.github/workflows/     CI, and the weekly copy of the Fedora base image to GHCR
renovate.json          update policy
```

## Secrets

The station coordinates and the FlightAware feeder id are stored encrypted
with [sops](https://github.com/getsops/sops) and an age key in
`attributes/raspberry-fedora-piaware.enc.yml`. Materia hands them to the
containers as Podman secrets, so they are not in the quadlet files or in
`podman inspect`. On the Pi itself they are visible in the journal, in the
process list and, for the coordinates, in the web interfaces on ports 8080
to 8083.

The age private key exists in two places only: `/etc/materia/key.txt` on the
Pi and `~/.config/sops/age/keys.txt` on the owner's workstation. Keep a
backup of it. To change the secrets, run in your own terminal:

```
PI_HOST=<address> scripts/set-secrets.sh
```

and commit the resulting file. CI never sees these secrets; it uses
`ci/attributes/vault.toml` and `ci/attributes-dual/vault.toml` with fake
values.

`scripts/set-secrets.sh rx2` adds the secrets of a second receiver (the
position of its antenna and a feeder id of its own) and leaves the existing
values untouched. `scripts/set-secrets.sh feeder-id` gives the first receiver
another feeder id, for example to continue an older site at FlightAware.
Never use one feeder id on two receivers at the same time.

## What you need

- Raspberry Pi 4B, a power supply that can feed it and the SSD, a wired
  network connection with DHCP.
- An SSD in a USB 3 enclosure that supports UAS, and a micro SD card that is
  used once to update the bootloader.
- An RTL2832U SDR stick with a 1090 MHz antenna for every receiver. Two
  sticks need different serials; see "Giving an SDR stick its own serial".
- A workstation with Fedora, an ssh key pair in `~/.ssh/id_rsa`, and this
  repository.
- A FlightAware account, to claim a feeder id for every receiver.
- A long, random ntfy topic, subscribed to in the ntfy app on your phone.
  The topic name is the only protection of the topic.
- A GitHub repository with the settings below.

### GitHub settings

These exist only on GitHub and are not restored by anything in this
repository:

| Setting | Value |
|---------|-------|
| Renovate | The Renovate GitHub App installed with access to this repository |
| Settings, General | "Allow auto-merge" and "Automatically delete head branches" on |
| Settings, Branches, rule for `main` | Require a pull request; require the status checks `Lint` and `Integration (arm64)`; no force pushes, no deletion |
| Settings, Actions, General | Workflow permissions read-only; approval for fork pull requests from all external contributors |
| Settings, Code security | Secret scanning and push protection on |

## Rebuilding from scratch

Tools on the workstation (Fedora): `arm-image-installer`, `age`,
`ShellCheck`, `yamllint`, `gh`, plus a repo-local Ansible and sops:

```
/usr/bin/python3 -m venv .venv
.venv/bin/pip install -r ansible/requirements.txt
.venv/bin/ansible-galaxy collection install -p .venv/collections -r ansible/requirements.yml
mkdir -p .tools   # put the sops binary from the sops releases page in .tools/sops
```

1. **Bootloader.** Write the recovery card and boot the Pi from it once,
   until the screen shows PASS and the green LED blinks rapidly:

   ```
   scripts/make-eeprom-recovery-card.sh /dev/sdX
   ```

   The script uses the "SD Card Boot" image (`BOOT_ORDER=0xf41`: SD first,
   then USB).

2. **Fedora on the SSD.** Download the Fedora Server 45 aarch64 raw image,
   verify it against the signed CHECKSUM file, then, after checking the
   device name with `lsblk`:

   ```
   sudo arm-image-installer --image=Fedora-Server-Host-Generic-45-1.4.aarch64.raw.xz \
       --target=rpi4 --media=/dev/sdX --resizefs --addkey=$HOME/.ssh/id_rsa.pub --norootpass
   ```

   Connect the SSD to a blue USB 3 port, plug in the network cable and power
   on. The console shows an `initial-setup` menu; ignore it, the playbook
   disables it.

3. **Host baseline.** The first run connects as root, later runs as the
   admin user:

   ```
   PI_HOST=<address> PI_USER=root .venv/bin/ansible-playbook ansible/host.yml
   PI_HOST=<address> .venv/bin/ansible-playbook ansible/host.yml
   ```

   The playbook is idempotent. It also copies the age key to the Pi and runs
   Materia once; from then on Materia's timer takes over and deploys
   everything on `main`. Every run installs pending package updates and
   reboots the Pi when they require it.

4. **Secrets.** If the age key was lost, create a new one with
   `age-keygen -o ~/.config/sops/age/keys.txt`, put its public key in
   `.sops.yaml`, run `scripts/set-secrets.sh` and rerun the playbook. A new
   feeder id must be claimed at FlightAware; an existing id can be entered
   instead. The id of an existing feeder is shown on its statistics page at
   FlightAware.

   On a new installation run `scripts/set-secrets.sh` before the playbook.
   It asks for the latitude and longitude, the feeder id (or requests a new
   one through the Pi) and the ntfy topic URL, and writes the encrypted
   file. Then run `scripts/set-secrets.sh rx2` for the second receiver.
   Commit that file through a pull request.

5. **Check.** About 20 minutes after the playbook has finished:

   ```
   ssh tedsluis@<address>
   systemctl is-system-running               # running
   sudo podman ps                            # two ultrafeeders and two piawares, healthy
   systemctl list-timers 'materia*' 'adsb*'  # three timers with a next run
   sudo podman exec piaware piaware-status   # connected to FlightAware
   ```

   Open `http://<address>:8080/` and `http://<address>:8082/` for the
   maps. piaware needs up to two hours before its health state leaves
   "starting". On the FlightAware statistics page of each site, set the
   exact location and height of the antenna and switch MLAT on (without a
   location no MLAT client starts), and check that the site reports data.

### What is not in git

Keep these somewhere safe; a rebuild needs them:

- The age private key (`~/.config/sops/age/keys.txt`). Without it the
  encrypted attributes must be entered again.
- The ssh key pair that the playbook installs for the admin user.
- The GitHub settings in the table above.
- The address and hardware details of the Pi (`local/`, ignored by git).
- The map history and graphs live in two Podman volumes per receiver on
  the Pi and are not backed up; after a rebuild they start empty. The
  statistics at FlightAware are kept as long as the same feeder id is used.
- Which antenna is on which stick; see phase 8 in `docs/PLAN.md`.

## Daily operation

Normally there is nothing to do. Look at the map and at the open pull
requests now and then.

| What | Where |
|------|-------|
| Live map with history and range (tar1090) | `http://<address>:8080/`, second receiver `:8082` |
| Performance graphs (graphs1090) | `http://<address>:8080/graphs1090/`, second receiver `:8082` |
| FlightAware's view of the receiver (SkyAware) | `http://<address>:8081/`, second receiver `:8083` |
| Beast output for a map on another machine | `<address>:30005` (aircraft), `<address>:31005` (MLAT results); second receiver `:30015` and `:31015` |
| Feeder statistics, MLAT state, site settings | your "My ADS-B" page at FlightAware, one site per receiver |
| Pending and held-back updates | the Dependency Dashboard issue in this repository |

What happens by itself:

| When | What |
|------|------|
| Every 15 minutes | Materia rolls out `main`; a changed quadlet restarts its container |
| After every rollout and every 15 minutes | `adsb-healthcheck` |
| Hourly | `adsb-hostcheck` |
| Nightly, 01:00-03:00 | Renovate opens pull requests: Materia any night, the ADS-B images on Tuesday and Friday, CI and Ansible dependencies on Monday |
| Nightly, around 04:00 | Fedora package updates, with a reboot when needed |

Renovate merges its own pull requests when CI is green, except updates of
Ansible (no test in CI) and an update that was reverted before; those wait
for a manual merge.

On the Pi:

```
sudo materia plan                         # what would change
sudo systemctl start materia-update       # roll out now instead of waiting
journalctl -u materia-update -u adsb-healthcheck -u adsb-hostcheck
sudo podman ps                            # container and health state
sudo podman exec piaware piaware-status   # FlightAware connection and MLAT
cat /var/lib/adsb-healthcheck/*.state     # last reported state per check
```

The containers of the second receiver are `airspy-rx2`, `ultrafeeder-rx2`
and `piaware-rx2`. The state files are `health` for the first receiver,
`health-ultrafeeder-rx2` for the second, `host` and `materia`.

The container logs (`journalctl -u ultrafeeder -u piaware`, and the same
for the second receiver) contain the coordinates and the feeder id; do not
paste them anywhere unfiltered.

Changes to the host itself (`ansible/host.yml`) are not rolled out by
Materia. After merging such a change, run the playbook from the workstation
as in step 3. The whole playbook also upgrades the packages and may reboot;
add `--tags sdr-tuning` to apply only the CPU governor and the usbfs memory.

`scripts/beast-ts-compare.py` compares the Beast timestamps of the two
receivers for the same aircraft messages and lists every step, which is
what an MLAT server reports as an unstable clock:
`scripts/beast-ts-compare.py <pi>:30015 <pi>:30005 --seconds 600`.

Alerts go to ntfy when a check starts failing, once a day while it keeps
failing, and when it recovers. `adsb-healthcheck` covers the ADS-B stack and
can take up to 75 minutes to report a dead feed (15 minutes until the next
run, then five checks that each retry for ten minutes); the receivers are
checked side by side, so that holds for each of them; `adsb-hostcheck` runs
hourly and covers disk space, failed units, under-voltage, USB disconnects
and resets, the presence of every SDR stick, temperature and the end of life
of the Fedora release. Under-voltage and USB trouble are counted in the
kernel log of the last 24 hours, so such an alert clears only after a full
day without a new event. While the host check fails,
`systemctl is-system-running` says `degraded`. Nothing alerts when the Pi
itself is down.

A changed secret reaches a container only when it restarts: after
`scripts/set-secrets.sh` and the next rollout, restart the containers that
use it on the Pi, for example `sudo systemctl restart ultrafeeder piaware`
or `sudo systemctl restart piaware-rx2`.

The operating system updates itself every night around 04:00
(`dnf5-automatic`) and reboots when needed. Renovate opens pull requests
between 01:00 and 03:00, so that a rollout is finished before that.

### Giving an SDR stick its own serial

readsb picks its stick by serial number, and generic sticks all leave the
factory as `00000001`. A second stick therefore needs another serial before
it goes into the Pi. Do this on the workstation, with only that stick
plugged in:

```sh
sudo scripts/set-sdr-serial.sh             # show the stick, save its EEPROM
sudo scripts/set-sdr-serial.sh 00001092    # the same, then write the serial
```

The script takes `rtl_eeprom` from the pinned ultrafeeder image, saves the
EEPROM under `local/sdr-eeprom/` first, asks for confirmation, and checks
the serial after the stick is replugged. Use eight digits with a leading
zero: readsb reads a short number as a device index. `--restore <file>`
writes a saved EEPROM back.

### When an alert arrives

| Alert | First look | Usual fix |
|-------|-----------|-----------|
| ADS-B health check failed | `sudo podman ps`, `journalctl -u adsb-healthcheck -n 30`; the alert names the receiver | Wait for the recovery message after a rollout or an internet outage; otherwise restart that receiver: `sudo systemctl restart ultrafeeder piaware` or `sudo systemctl restart airspy-rx2 ultrafeeder-rx2 piaware-rx2` |
| "readsb message counter" in that alert | Is the SDR stick still there: `lsusb` | Replug the stick; readsb retries by itself |
| Materia rollout failed | `journalctl -u materia-update -n 50` | Often GitHub or the registry was unreachable and the next run succeeds; after a bad change see "Rolling back" |
| Host check failed | `sudo /usr/local/bin/adsb-hostcheck.sh` | Depends on the line that says PROBLEM: free disk space with `sudo podman image prune`, read `systemctl --failed`, replace a weak power supply |
| "under-voltage events" in that alert | `sudo journalctl _TRANSPORT=kernel --since -24h \| grep -i voltage` | Use the official 5.1 V 3 A power supply and its cable; put the SDR sticks on a powered USB hub |
| "disconnects or resets" in that alert | `sudo journalctl _TRANSPORT=kernel --since -24h \| grep 'usb '` | Expected for a day after replugging something; otherwise check the cable, the hub and the power supply |
| "cannot read ..." in that alert | Run the check by hand and look at the line | The check could not take that reading (disk usage, units, kernel log, USB devices, temperature, end of support) and does not know whether it is fine; find out why the source is gone |
| "no stick with serial" or "sticks with serial" in that alert | `grep . /sys/bus/usb/devices/*/serial` | Replug the stick; two sticks with the same serial need a new serial on one of them (`scripts/set-sdr-serial.sh`). The expected sticks are `sdrSerials` in `components/healthcheck/MANIFEST.toml`, as `<USB vendor>:<product>=<serial>` |
| FlightAware: no data | Is the Pi reachable over ssh | Power, network, or the SSD |

### Upgrading Fedora

Fedora 45 is supported until 2027-12-08; the host check warns 60 days
before. The CI test host is pinned to the release the Pi runs, so upgrade
both together: follow Fedora's
[offline upgrade instructions](https://docs.fedoraproject.org/en-US/quick-docs/upgrading-fedora-offline/)
on the Pi (`dnf system-upgrade`), then raise the Fedora version in
`.github/workflows/mirror-fedora.yml`, run that workflow once by hand, and
raise the version in `ci/Containerfile` (with the new digest) and in this
README through a pull request.

## Rolling back

Materia deploys whatever is on `main`, so a rollback is a revert:

```
git revert <bad commit>
```

Open a pull request with the revert; once CI is green it merges and the Pi
returns to the previous version within 15 minutes. In an emergency the owner
can push the revert directly to `main` and run
`sudo systemctl start materia-update` on the Pi.

A reverted image update comes back: Renovate sees the old digest and opens
the same pull request again on its next scheduled night. It leaves automerge
off for that pull request ("a matching PR was automerged previously"), so it
stays open until someone merges it. To keep a bad build out, add a rule to
`packageRules` in `renovate.json` in the same pull request as the revert:

```
{
  "description": "Bad build, see <link>. Remove when upstream has a newer one",
  "matchPackageNames": ["ghcr.io/sdr-enthusiasts/docker-piaware"],
  "matchJsonata": ["newDigest = \"sha256:<the bad digest>\""],
  "enabled": false
}
```

Renovate then skips that one digest and proposes the next build as usual.

If Materia itself is broken, for example after an update of the Materia
image, it cannot apply the revert. Merge the revert, then run the previous
image once by hand on the Pi; it rewrites its own quadlet from `main`:

```
sudo MATERIA_IMAGE=ghcr.io/stryan/materia:<version>@sha256:<digest> materia update
```

The previous image reference is in the reverted commit.

## Testing

`ci/run-integration.sh` runs the same integration test as GitHub Actions on
a workstation with rootful Podman: a Fedora 45 systemd container deploys the
repository with Materia using the CI attributes, without an SDR, with a
dummy feeder id and without a route to the internet, and injects Beast
frames into ultrafeeder. `ci/run-integration.sh ci-dual` does the same
with two receivers and then checks that the second has its own identity,
that neither sees the data of the other, and that stopping the second
leaves the first running.

The test host is built on a copy of the Fedora base image:
`ghcr.io/tedsluis/raspberry-fedora-piaware/fedora`, pinned by digest in
`ci/Containerfile`. Fedora rebuilds `quay.io/fedora/fedora:45` every day and
quay.io removes the previous manifest within a day or two, so a digest
pinned there stops existing. The workflow `Mirror Fedora` copies the image
to GHCR every Sunday night, where manifests are kept; Renovate moves the pin
to the new copy in its weekly pull request for CI dependencies, and CI tests
it before it merges. The workflow can also be started by hand (Actions,
`Mirror Fedora`, `Run workflow`).
