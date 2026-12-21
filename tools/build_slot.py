"""Enter the M3 host build slot before performing worktree-local admission."""

from __future__ import annotations

import os
import pathlib
import re
import subprocess
import sys


M3_MIN_WARM_FREE_GIB = 40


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


def enter_build_slot(script: pathlib.Path, label: str, fixture_env: str, argv: list[str]) -> int:
    coordinator = os.environ.get(fixture_env) or str(pathlib.Path.home() / ".local/bin/build-slot")
    # Keep the entire worker under supervision with no separate CLI bypass.
    worker = (
        "import runpy, sys; "
        "sys.path.insert(0, sys.argv[1]); "
        "raise SystemExit(runpy.run_path(sys.argv[2])['main'](sys.argv[3:], admitted=True))"
    )
    try:
        os.execv(
            coordinator,
            [coordinator, "run", "--label", label, "--",
             sys.executable, "-c", worker, str(script.parent), str(script), *argv],
        )
    except OSError as exc:
        print(
            f"tools/{script.name}: could not start build-slot at {coordinator}: {exc.strerror}. "
            "Install the M3 build coordinator before running heavy build commands.",
            file=sys.stderr,
        )
        return 2
