#!/usr/bin/env python3
"""Fail if two receivers on one host would get in each other's way.

Every receiver is an ultrafeeder component and, optionally, a piaware
component and a decoder for an Airspy. The ultrafeeders and the piawares
share their templates, so everything that tells them apart is a default in
their manifests. A CI host replaces some defaults in its vault; the checks
use the values the host really gets. For every host in MANIFEST.toml:

- the copies of a template are identical to the original;
- container names, published ports, secret names, networks and serials are
  unique, and every secret a template uses is declared by its component;
- an ultrafeeder has its volume files;
- an ultrafeeder with a stick has a serial of eight digits with a leading
  zero (readsb reads a short number as a device index);
- an ultrafeeder with a Beast source has no stick; on the production host
  the source is an Airspy decoder that the host runs on the same network,
  and no two ultrafeeders read the same source;
- every piaware reads an ultrafeeder that the host runs, and no two piawares
  read the same one: an MLAT client must see exactly one receiver clock;
- a piaware is on the network of its ultrafeeder.

For the production host, whose health check uses the defaults, the chains
and the expected USB devices of the health check must match the receivers.
"""

import pathlib
import re
import sys
import tomllib

PRODUCTION_HOST = "raspberry-fedora-piaware"
COMPONENTS = pathlib.Path("components")
# Attributes of the CI hosts; the production host has only secrets there.
VAULTS = {"ci": pathlib.Path("ci/attributes/vault.toml"), "ci-dual": pathlib.Path("ci/attributes-dual/vault.toml")}
TEMPLATES = {
    "ultrafeeder": ["{name}.container.gotmpl", "{network}.network.gotmpl"],
    "piaware": ["{name}.container.gotmpl"],
    "airspy": ["{name}.container.gotmpl"],
}
VOLUMES = ["{name}-globe-history.volume", "{name}-graphs1090.volume"]
PORTS = ["webPort", "beastPort", "mlatResultsPort"]
# USB vendor and product, as the host check expects them.
RTLSDR_USB_ID = "0bda:2838"
AIRSPY_USB_ID = "1d50:60a1"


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
        # Nothing to compare for the original, or when there is no original.
        if base is None or directory.name == base or not (COMPONENTS / base).is_dir():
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


def secret_errors(name: str, manifest: dict) -> list[str]:
    """Every attribute a template reads as a secret must be declared."""
    errors = []
    declared = manifest.get("Secrets", [])
    for template in sorted((COMPONENTS / name).glob("*.gotmpl")):
        for variable in re.findall(r"secretEnv \.(\w+)", template.read_text(encoding="utf-8")):
            secret = manifest["Defaults"].get(variable)
            if secret not in declared:
                errors.append(f"{name}: {template.name} uses secret {secret} ({variable}), which is not in Secrets")
    return errors


def host_errors(host: str, components: list[str]) -> list[str]:
    errors = []
    manifests = {
        name: load(COMPONENTS / name / "MANIFEST.toml")
        for name in components
        if kind(name)
    }
    overrides = load(VAULTS[host]).get("components", {}) if host in VAULTS else {}
    # What the host gets: the defaults with the values of its vault over them.
    values = {name: data["Defaults"] | overrides.get(name, {}) for name, data in manifests.items()}
    ultrafeeders = [name for name in values if kind(name) == "ultrafeeder"]
    piawares = [name for name in values if kind(name) == "piaware"]
    airspys = [name for name in values if kind(name) == "airspy"]

    for name, data in manifests.items():
        if values[name]["containerName"] != name:
            errors.append(f"{name}: containerName must be {name}")
        errors += secret_errors(name, data)
    errors += duplicates(
        [(name, str(settings[port])) for name, settings in values.items() for port in PORTS if port in settings],
        "port",
    )
    errors += duplicates(
        [(name, secret) for name, data in manifests.items() for secret in data.get("Secrets", [])],
        "secret",
    )
    errors += duplicates([(name, values[name]["networkName"]) for name in ultrafeeders], "network")
    for name in ultrafeeders:
        for pattern in VOLUMES:
            volume = COMPONENTS / name / pattern.format(name=name)
            if not volume.is_file():
                errors.append(f"{volume} is missing")

    # Receivers with a stick of their own.
    serials = [(name, values[name]["sdrSerial"]) for name in ultrafeeders if values[name]["sdrEnabled"]]
    errors += duplicates(serials, "SDR serial")
    for name, serial in serials:
        if not re.fullmatch(r"0[0-9]{7}", serial):
            errors.append(f"{name}: sdrSerial {serial} must be eight digits with a leading zero")

    # Receivers that read a decoder in another container.
    errors += duplicates([(name, values[name]["airspySerial"]) for name in airspys], "Airspy serial")
    for name in airspys:
        if not re.fullmatch(r"0x[0-9A-F]{16}", values[name]["airspySerial"]):
            errors.append(f"{name}: airspySerial must be 0x and sixteen hexadecimal digits in capitals")
    sources: dict[str, str] = {}
    for name in ultrafeeders:
        source = values[name]["beastSource"]
        if not source:
            if values[name]["airspyGraphs"]:
                errors.append(f"{name}: airspyGraphs needs a beastSource")
            continue
        if values[name]["sdrEnabled"]:
            errors.append(f"{name} has a stick (sdrEnabled) and a Beast source; it must be one of them")
        if source in sources:
            errors.append(f"{sources[source]} and {name} both read {source}")
        sources[source] = name
        if source in airspys:
            if values[source]["networkName"] != values[name]["networkName"]:
                errors.append(f"{source} is not on the network of {name}")
        elif host == PRODUCTION_HOST:
            errors.append(f"{name} reads {source}, which this host does not run")
    for name in airspys:
        if name not in sources:
            errors.append(f"no ultrafeeder reads {name}")

    readers: dict[str, str] = {}
    for name in piawares:
        source = values[name]["beastHost"]
        if source not in ultrafeeders:
            errors.append(f"{name} reads {source}, which this host does not run")
            continue
        if source in readers:
            errors.append(f"{readers[source]} and {name} both read {source}")
        readers[source] = name
        if values[name]["networkName"] != values[source]["networkName"]:
            errors.append(f"{name} is not on the network of {source}")

    if host == PRODUCTION_HOST and "healthcheck" in components:
        health = load(COMPONENTS / "healthcheck" / "MANIFEST.toml")["Defaults"]
        # A decoder of its own is the third member of a chain.
        chains = " ".join(
            f"{name}:{readers.get(name, '')}"
            + (f":{values[name]['beastSource']}" if values[name]["beastSource"] in airspys else "")
            for name in ultrafeeders
        )
        if health["chains"] != chains:
            errors.append(f'healthcheck chains is "{health["chains"]}", expected "{chains}"')
        devices = []
        for name in ultrafeeders:
            source = values[name]["beastSource"]
            if values[name]["sdrEnabled"]:
                devices.append(f"{RTLSDR_USB_ID}={values[name]['sdrSerial']}")
            elif source in airspys:
                # sysfs shows the serial of an Airspy as "AIRSPY SN:<hex>".
                devices.append(f"{AIRSPY_USB_ID}=AIRSPY SN:{values[source]['airspySerial'][2:]}")
        expected = ";".join(devices)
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
