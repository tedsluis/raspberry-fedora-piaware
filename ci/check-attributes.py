#!/usr/bin/env python3
"""Fail if the production and CI attributes do not cover the same names.

CI renders the templates with ci/attributes*/vault.toml (one directory per
CI host), production with the encrypted attributes. A name that exists in
only one of them means CI tests something else than what the Pi gets: a
template variable that is missing in production makes every Materia run on
the Pi fail.

A component that only a CI host runs is skipped: its secrets are added to
production when the Pi starts running it, and from then on they are checked.

Only names are compared. SOPS leaves them readable; values stay encrypted.
An attribute that only CI sets is fine when the component has a default.
"""

import pathlib
import re
import sys
import tomllib

PRODUCTION = pathlib.Path("attributes/raspberry-fedora-piaware.enc.yml")
CI = sorted(pathlib.Path("ci").glob("attributes*/vault.toml"))
MANIFEST = pathlib.Path("MANIFEST.toml")
PRODUCTION_HOST = "raspberry-fedora-piaware"


def production_names() -> dict[str, set[str]]:
    """Read component and attribute names from the SOPS file without PyYAML."""
    names: dict[str, set[str]] = {}
    component = None
    inside = False
    for line in PRODUCTION.read_text(encoding="utf-8").splitlines():
        if re.match(r"^\S", line):
            inside = line.startswith("components:")
            continue
        if not inside:
            continue
        if match := re.match(r"^ {4}([A-Za-z0-9_-]+):\s*$", line):
            component = match.group(1)
            names[component] = set()
        elif (match := re.match(r"^ {8}([A-Za-z0-9_-]+):", line)) and component:
            names[component].add(match.group(1))
    return names


def defaults(component: str) -> set[str]:
    manifest = pathlib.Path("components") / component / "MANIFEST.toml"
    data = tomllib.loads(manifest.read_text(encoding="utf-8"))
    return set(data.get("Defaults", {}))


def main() -> int:
    production = production_names()
    ci: dict[str, set[str]] = {}
    for vault in CI:
        components = tomllib.loads(vault.read_text(encoding="utf-8")).get("components", {})
        for name, values in components.items():
            ci.setdefault(name, set()).update(values)
    manifest = tomllib.loads(MANIFEST.read_text(encoding="utf-8"))
    deployed = set(manifest["Hosts"][PRODUCTION_HOST]["Components"])
    if not production:
        print(f"FAILED: no attribute names found in {PRODUCTION}")
        return 1
    failed = False
    for component in sorted(set(production) | set(ci)):
        if component not in deployed and component not in production:
            print(f"skipped: {component} (not on {PRODUCTION_HOST})")
            continue
        in_production = production.get(component, set())
        in_ci = ci.get(component, set())
        for name in sorted(in_production - in_ci):
            print(f"FAILED: {component}.{name} is set in production but not in CI")
            failed = True
        for name in sorted(in_ci - in_production - defaults(component)):
            print(
                f"FAILED: {component}.{name} is set in CI, but production has "
                "neither the attribute nor a default"
            )
            failed = True
        if not failed:
            print(f"ok: {component}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
