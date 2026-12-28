"""Host classification, Sira slot guard, and canonical simulator lookup."""

from __future__ import annotations

import json
import pathlib
import re
import subprocess
import sys


M3_MIN_WARM_FREE_GIB = 40


def is_m3_host(brand: str | None = None) -> bool:
    if brand is None:
        if sys.platform != "darwin":
            return False
        try:
            brand = subprocess.check_output(
                ["/usr/sbin/sysctl", "-n", "machdep.cpu.brand_string"],
                text=True,
                stderr=subprocess.DEVNULL,
            ).strip()
        except (OSError, subprocess.SubprocessError):
            # An unknown Mac must still pass host and disk admission.
            return True
    if brand.startswith("Intel"):
        return False
    generation = re.match(r"^Apple M([1-9][0-9]*)(?: |$)", brand)
    return generation is None or generation[1] == "3"


def sira_bin() -> pathlib.Path:
    return pathlib.Path.home() / ".local" / "bin" / "sira"


def format_sira_command(
    suggested_cmd: str,
    *,
    interactive: bool = False,
    claim: str | None = None,
    task: str = "<task>",
    action: str = "<action>",
) -> str:
    parts = ["sira", "run", "--task", f'"{task}"', "--action", f'"{action}"']
    if interactive:
        parts.append("--interactive")
    if claim:
        parts.extend(["--claim", claim])
    parts.extend(["--", suggested_cmd])
    return " ".join(parts)


def require_sira_slot(
    suggested_cmd: str,
    *,
    host_is_m3: bool | None = None,
    interactive: bool = False,
    claim: str | None = None,
) -> int:
    """Enforce active Sira admission on M3 only; non-M3 and CI always pass."""
    m3 = is_m3_host(None) if host_is_m3 is None else host_is_m3
    if not m3:
        return 0
    coordinator = sira_bin()
    try:
        result = subprocess.run(
            [str(coordinator), "check-context"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )
        if result.returncode == 0:
            return 0
    except OSError:
        pass

    sira_cmd = format_sira_command(
        suggested_cmd,
        interactive=interactive,
        claim=claim,
    )
    print(
        f"ERROR: M3 requires running this command inside a Sira slot ({coordinator} check-context failed).\n"
        f"Run:\n  {sira_cmd}",
        file=sys.stderr,
        flush=True,
    )
    return 2


def resolve_simulator_udid(
    form_factor: str = "iphone",
    *,
    host_is_m3: bool | None = None,
) -> str:
    """Resolve the canonical simulator UDID for the current host and form factor."""
    if form_factor not in ("iphone", "ipad"):
        raise ValueError(f"Unsupported simulator form factor: {form_factor!r}")

    raw = subprocess.check_output(
        ["xcrun", "simctl", "list", "devices", "available", "-j"],
        text=True,
    )
    data = json.loads(raw)
    devices = data.get("devices", {})

    m3 = is_m3_host(None) if host_is_m3 is None else host_is_m3
    if m3:
        target_name = (
            "M3 Shared Review iPad" if form_factor == "ipad" else "M3 Shared Review iPhone"
        )
        matches: list[str] = []
        for runtime, simulators in devices.items():
            if "iOS" not in runtime:
                continue
            for simulator in simulators:
                udid = simulator.get("udid")
                name = simulator.get("name")
                if udid and simulator.get("isAvailable", True) and name == target_name:
                    matches.append(udid)
        if len(matches) != 1:
            raise RuntimeError(
                f"Expected exactly 1 available {target_name!r} simulator on M3 (found {len(matches)}). "
                "See ~/.agents/skills/m1-simulator-tests/SKILL.md."
            )
        return matches[0]

    want_ipad = form_factor == "ipad"
    booted_ios26: list[tuple[str, str]] = []
    avail_ios26: list[tuple[str, str]] = []
    booted_any: list[tuple[str, str]] = []
    avail_any: list[tuple[str, str]] = []

    for runtime, simulators in devices.items():
        if "iOS" not in runtime:
            continue
        is_26 = "iOS-26" in runtime
        for simulator in simulators:
            if not simulator.get("isAvailable", True):
                continue
            name = simulator.get("name", "")
            udid = simulator.get("udid", "")
            if not udid:
                continue
            if ("iPad" in name) != want_ipad:
                continue
            state = simulator.get("state", "")
            if state == "Booted":
                (booted_ios26 if is_26 else booted_any).append((name, udid))
            else:
                (avail_ios26 if is_26 else avail_any).append((name, udid))

    for bucket in (booted_ios26, avail_ios26, booted_any, avail_any):
        if bucket:
            bucket.sort(key=lambda item: item[0])
            return bucket[0][1]

    raise RuntimeError(f"No available iOS {form_factor} simulator found.")
