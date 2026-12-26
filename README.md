# raspberry-fedora-piaware

A Raspberry Pi 4B (8 GB) that boots Fedora Server 45 from a USB SSD and runs
a PiAware ADS-B feeder as rootful Podman quadlets, deployed by
[Materia](https://primamateria.systems) from this repository.

Updates arrive as Renovate pull requests, are tested in GitHub Actions,
merged automatically, rolled out by Materia on the Pi and verified by a
health check. After the first installation no manual work is needed.

Progress and open points: [docs/STATUS.md](docs/STATUS.md). Design decisions
and deviations from upstream documentation: [docs/PLAN.md](docs/PLAN.md).

## How it works

```
Renovate PR -> GitHub Actions (lint + arm64 integration) -> automerge to main
                                                                 |
Pi: materia-update.timer (every 15 min) -> materia update <------+
        -> quadlets restarted -> adsb-healthcheck.service
```

| Part | What | Where |
|------|------|-------|
| ultrafeeder | readsb on the RTL2832U stick, tar1090 map on port 8080 | `components/ultrafeeder` |
| piaware | feeds FlightAware, returns MLAT results, SkyAware on port 8081 | `components/piaware` |
| materia | Materia's own quadlet and timer | `components/materia` |
| healthcheck | checks the stack after each rollout and every 15 minutes | `components/healthcheck` |
| host baseline | users, ssh, firewall, updates, Materia bootstrap | `ansible/host.yml` |

Images are pinned as `tag@sha256:digest`. Versions change only through git;
`podman auto-update` is disabled.

## Repository layout

```
MANIFEST.toml          which host runs which Materia components
components/            Materia components (quadlets, units, scripts)
attributes/            sops-encrypted secrets for the Pi
ci/                    integration test, test attributes, test host image
ansible/               host baseline playbook
scripts/               recovery card and secrets helpers
.github/workflows/     CI
renovate.json          update policy
```

## Secrets

The station coordinates and the FlightAware feeder id are stored encrypted
with [sops](https://github.com/getsops/sops) and an age key in
`attributes/raspberry-fedora-piaware.enc.yml`. Materia hands them to the
containers as Podman secrets, so they are not in the quadlet files or in
`podman inspect`. On the Pi itself they are visible in the journal, in the
process list and, for the coordinates, in the web interfaces on ports 8080
and 8081.

The age private key exists in two places only: `/etc/materia/key.txt` on the
Pi and `~/.config/sops/age/keys.txt` on the owner's workstation. Keep a
backup of it. To change the secrets, run in your own terminal:

```
PI_HOST=<address> scripts/set-secrets.sh
```

and commit the resulting file. CI never sees these secrets; it uses
`ci/attributes/vault.toml` with fake values.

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
   everything on `main`.

4. **Secrets.** If the age key was lost, create a new one with
   `age-keygen -o ~/.config/sops/age/keys.txt`, put its public key in
   `.sops.yaml`, run `scripts/set-secrets.sh` and rerun the playbook. A new
   feeder id must be claimed at FlightAware; an existing id can be entered
   instead.

## Daily operation

On the Pi:

```
sudo materia plan                         # what would change
sudo systemctl start materia-update       # roll out now instead of waiting
journalctl -u materia-update -u adsb-healthcheck
sudo podman ps                            # container and health state
```

Alerts go to ntfy when a check starts failing, once a day while it keeps
failing, and when it recovers. `adsb-healthcheck` covers the ADS-B stack and
can take up to 75 minutes to report a dead feed; `adsb-hostcheck` runs
hourly and covers disk space, failed units, under-voltage, temperature and
the end of life of the Fedora release. Nothing alerts when the Pi itself is
down.

A changed secret reaches a container only when it restarts: after
`scripts/set-secrets.sh`, run
`sudo systemctl restart ultrafeeder piaware` on the Pi.

The operating system updates itself every night around 04:00
(`dnf5-automatic`) and reboots when needed. Renovate opens pull requests
between 01:00 and 03:00, so that a rollout is finished before that.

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
frames into ultrafeeder.
