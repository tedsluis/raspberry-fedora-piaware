# Conventions for this repository

Raspberry Pi 4B running Fedora 45 from a USB SSD, with a PiAware stack deployed
as rootful Podman quadlets by Materia from this repository.

Start every session by reading `docs/STATUS.md` (where we are) and
`docs/PLAN.md` (what is planned and why).

## Language

- Talk to the owner in Dutch.
- Everything in the repository (code, docs, commits, PRs) is in English.

## Hard rules

1. **Disks.** Never write to a block device without the owner's explicit
   confirmation of that exact device name. Show
   `lsblk -o NAME,SIZE,MODEL,SERIAL,TRAN,MOUNTPOINTS` first. Internal
   workstation disks are never touched.
2. **Private key.** Never read, print, copy or commit `~/.ssh/id_rsa`. Use it
   only via `ssh -i ~/.ssh/id_rsa -o IdentitiesOnly=yes`.
3. **Secrets.** The FlightAware feeder id and the exact station coordinates
   never appear in clear text in git, logs or CI output. They live encrypted in
   the Materia attributes; the decryption key exists only on the Pi and with
   the owner. The owner enters these values himself; do not ask for them in
   chat.
4. **sudo.** If sudo asks for a password, hand the exact command to the owner.
5. **Outward-facing.** Ask before creating a GitHub repo, pushing for the first
   time, or changing branch protection, auto-merge or other repo settings.
6. **Read first.** Verify against current upstream docs before building;
   record deviations in `docs/PLAN.md`.
7. **Reproducible.** Everything configured on the Pi over ssh exists as an
   idempotent script or playbook in this repo. No ad-hoc host changes.
8. **SELinux stays enforcing**, firewalld stays enabled.

## Working method

- Work phase by phase (see `docs/PLAN.md`); a phase is done only when its
  check passes. Update `docs/STATUS.md` after each step.
- At a **STOP (physical)** explain exactly what the owner must do and wait.
- Versions change only through git: no `podman auto-update`, no `:stable`
  or floating tags without a digest. One exception: the workflow
  `mirror-fedora.yml` follows the tag `quay.io/fedora/fedora:<release>`
  to copy it to GHCR; `ci/Containerfile` pins that copy by digest.
- `local/` is gitignored and holds host facts such as the MAC address.
- Keep `Image=` lines free of template syntax so Renovate can parse them.
