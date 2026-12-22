#!/usr/bin/env python3
"""Run an admission wrapper with a test-only physical-host classification."""

from __future__ import annotations

import importlib.machinery
import importlib.util
import os
import pathlib
import sys


def load_wrapper(wrapper: pathlib.Path, module_name: str):
    sys.path.insert(0, str(wrapper.parent))
    try:
        loader = importlib.machinery.SourceFileLoader(module_name, str(wrapper))
        spec = importlib.util.spec_from_loader(loader.name, loader)
        if spec is None:
            raise RuntimeError(f"could not load wrapper: {wrapper}")
        module = importlib.util.module_from_spec(spec)
        loader.exec_module(module)
        return module
    finally:
        sys.path.pop(0)


def main(argv: list[str]) -> int:
    if not argv:
        raise SystemExit("usage: run_test_wrapper.py <wrapper> [args...]")

    wrapper = pathlib.Path(argv[0]).resolve()
    raw_host = os.environ.get("SPITI_TEST_HOST_IS_M3")
    if raw_host not in ("0", "1"):
        raise SystemExit("SPITI_TEST_HOST_IS_M3 must be 0 or 1")

    module = load_wrapper(wrapper, "_spiti_admission_wrapper")
    return module.main(argv[1:], host_is_m3=(raw_host == "1"))


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
