#!/usr/bin/env python3
"""Fail if two receivers on one host would get in each other's way.

Every receiver is an ultrafeeder component and, optionally, a piaware
component. They share their templates, so everything that tells them apart
is a default in their manifests. For every host in MANIFEST.toml this checks:

- the copies of a template are identical to the original;
- container names, published ports, secret names and SDR serials are unique;
- a serial is eight digits with a leading zero (readsb reads a short number
  as a device index);
- every piaware reads an ultrafeeder that the host runs, and no two piawares
  read the same one: an MLAT client must see exactly one receiver clock;
- a piaware is on the network of its ultrafeeder.

For the production host, whose health check uses the defaults, the chains
and serials of the health check must match the receivers.
"""

import pathlib
import re
import sys
import tomllib

PRODUCTION_HOST = "raspberry-fedora-piaware"
COMPONENTS = pathlib.Path("components")
TEMPLATES = {
    "ultrafeeder": ["{name}.container.gotmpl", "{network}.network.gotmpl"],
    "piaware": ["{name}.container.gotmpl"],
}
PORTS = ["webPort", "beastPort", "mlatResultsPort"]
# USB vendor and product of the RTL2832U sticks, as the host check expects it.
RTLSDR_USB_ID = "0bda:2838"


def load(path: pathlib.Path) -> dict:
    return tomllib.loads(path.read_text(encoding="utf-8"))


def kind(component: str) -> str | None:
    for name in TEMPLATES:
        if component == name or component.startswith(name + "-"):
            return name
    return None


def template_errors() -> list[str]:
    """Compare every copy of a template with the original, byte for byte."""
    errors = []
    for directory in sorted(COMPONENTS.iterdir()):
        base = kind(directory.name)
        if base is None or directory.name == base:
            continue
        original = load(COMPONENTS / base / "MANIFEST.toml")["Defaults"]
        copy = load(directory / "MANIFEST.toml")["Defaults"]
        for pattern in TEMPLATES[base]:
            first = COMPONENTS / base / pattern.format(
                name=original["containerName"], network=original["networkName"]
            )
            second = directory / pattern.format(
                name=copy["containerName"], network=copy["networkName"]
            )
            if not second.is_file():
                errors.append(f"{second} is missing")
            elif first.read_bytes() != second.read_bytes():
                errors.append(f"{second} differs from {first}")
        missing = sorted(set(original) - set(copy))
        if missing:
            errors.append(f"{directory.name} has no default for {', '.join(missing)}")
    return errors


def duplicates(values: list[tuple[str, str]], what: str) -> list[str]:
    seen: dict[str, str] = {}
    errors = []
    for owner, value in values:
        if value in seen:
            errors.append(f"{what} {value} is used by {seen[value]} and {owner}")
        seen[value] = owner
    return errors


def host_errors(host: str, components: list[str]) -> list[str]:
    errors = []
    manifests = {
        name: load(COMPONENTS / name / "MANIFEST.toml")
        for name in components
        if kind(name)
    }
    defaults = {name: data["Defaults"] for name, data in manifests.items()}
    ultrafeeders = [name for name in defaults if kind(name) == "ultrafeeder"]
    piawares = [name for name in defaults if kind(name) == "piaware"]

    for name, values in defaults.items():
        if values["containerName"] != name:
            errors.append(f"{name}: containerName must be {name}")
    errors += duplicates(
        [(name, str(values[port])) for name, values in defaults.items() for port in PORTS if port in values],
        "port",
    )
    errors += duplicates(
        [(name, secret) for name, data in manifests.items() for secret in data.get("Secrets", [])],
        "secret",
    )
    errors += duplicates([(name, defaults[name]["networkName"]) for name in ultrafeeders], "network")
    serials = [(name, defaults[name]["sdrSerial"]) for name in ultrafeeders]
    errors += duplicates(serials, "SDR serial")
    for name, serial in serials:
        if not re.fullmatch(r"0[0-9]{7}", serial):
            errors.append(f"{name}: sdrSerial {serial} must be eight digits with a leading zero")

    readers: dict[str, str] = {}
    for name in piawares:
        source = defaults[name]["beastHost"]
        if source not in ultrafeeders:
            errors.append(f"{name} reads {source}, which this host does not run")
            continue
        if source in readers:
            errors.append(f"{readers[source]} and {name} both read {source}")
        readers[source] = name
        if defaults[name]["networkName"] != defaults[source]["networkName"]:
            errors.append(f"{name} is not on the network of {source}")

    if host == PRODUCTION_HOST and "healthcheck" in components:
        health = load(COMPONENTS / "healthcheck" / "MANIFEST.toml")["Defaults"]
        chains = " ".join(f"{name}:{readers.get(name, '')}" for name in ultrafeeders)
        if health["chains"] != chains:
            errors.append(f'healthcheck chains is "{health["chains"]}", expected "{chains}"')
        expected = ";".join(f"{RTLSDR_USB_ID}={serial}" for _, serial in serials)
        if health["sdrSerials"] != expected:
            errors.append(f'healthcheck sdrSerials is "{health["sdrSerials"]}", expected "{expected}"')
    return errors


def main() -> int:
    failed = False
    for error in template_errors():
        print(f"FAILED: {error}")
        failed = True
    if not failed:
        print("ok: template copies are identical")
    hosts = load(pathlib.Path("MANIFEST.toml"))["Hosts"]
    for host, data in hosts.items():
        errors = host_errors(host, data["Components"])
        for error in errors:
            print(f"FAILED: {host}: {error}")
        if errors:
            failed = True
        else:
            print(f"ok: {host}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
