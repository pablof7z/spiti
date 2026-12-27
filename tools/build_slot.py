"""Enter the M3 host build slot before performing worktree-local admission."""

from __future__ import annotations

import json
import os
import pathlib
import re
import subprocess
import sys


M3_MIN_WARM_FREE_GIB = 40
BUILD_ARGUMENTS = "SPITI_BUILD_SLOT_ARGUMENTS"


def is_m3_host(brand: str | None) -> bool:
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


def enter_build_slot(
    script: pathlib.Path, label: str, fixture_env: str, argv: list[str], *, interactive: bool = False
) -> int:
    bin_dir = pathlib.Path.home() / ".local/bin"
    fixture = os.environ.get(fixture_env)
    if fixture:
        coordinator = fixture
        service = "build-slot"
        admission = [coordinator, "run", "--label", label, "--"]
        fixture_worker = (
            "import runpy, sys; "
            "sys.path.insert(0, sys.argv[1]); "
            "raise SystemExit(runpy.run_path(sys.argv[2])['main'](sys.argv[3:], admitted=True))"
        )
        worker = [sys.executable, "-c", fixture_worker, str(script.parent), str(script), *argv]
    else:
        coordinator = str(bin_dir / "sira")
        service = "sira"
        task_title = os.environ.get("WORKLOAD_QUEUE_TITLE") or label
        admission = [coordinator, "run", "--task", task_title, "--external-worker"]
        reason = os.environ.get("WORKLOAD_QUEUE_REASON")
        if reason:
            admission.extend(["--action", reason])
        if interactive:
            admission.append("--interactive")
        admission.append("--")
        # Sira admits the tracked wrapper and forwards the original build arguments
        # separately from the short command it uses for policy and attribution.
        forwarded = os.environ.get("WORKLOAD_QUEUE_FORWARD_ENV", "").split(",")
        os.environ["WORKLOAD_QUEUE_FORWARD_ENV"] = ",".join(
            dict.fromkeys([*filter(None, forwarded), BUILD_ARGUMENTS])
        )
        os.environ[BUILD_ARGUMENTS] = json.dumps(argv)
        worker = [sys.executable, str(pathlib.Path(__file__).resolve()), str(script)]
    try:
        os.execv(coordinator, [*admission, *worker])
    except OSError as exc:
        print(
            f"tools/{script.name}: could not start {service} at {coordinator}: {exc.strerror}. "
            "Install Sira on M3 before running heavy build commands.",
            file=sys.stderr,
        )
        return 2


def run_worker(script: str) -> int:
    import runpy

    worker = pathlib.Path(script).resolve()
    if worker.name not in {"bazelw", "build_notes_peer.py", "xcode-verify"} or (
        worker.parent != pathlib.Path(__file__).resolve().parent
    ):
        print("build_slot.py: expected a Household build wrapper", file=sys.stderr)
        return 2
    coordinator = pathlib.Path.home() / ".local/bin/sira"
    if subprocess.run([coordinator, "check-context"], check=False).returncode:
        print("build_slot.py: worker requires an active Sira admission", file=sys.stderr)
        return 2
    argv = json.loads(os.environ.pop(BUILD_ARGUMENTS))
    return runpy.run_path(str(worker))["main"](argv, admitted=True)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("build_slot.py: expected a Household build wrapper")
    raise SystemExit(run_worker(sys.argv[1]))
