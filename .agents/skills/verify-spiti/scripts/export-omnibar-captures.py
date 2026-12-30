#!/usr/bin/env python3
"""Collect app-rendered Mac Omnibar images retained in the XCTest result."""

import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

CAPTURE_PREFIX = "App-rendered Omnibar - "


def export_captures(result: Path, evidence: Path) -> int:
    screenshot_dir = evidence / "screenshots"
    screenshot_dir.mkdir(exist_ok=True)
    captures = []
    with tempfile.TemporaryDirectory(prefix="spiti-capture-attachments-") as temporary:
        attachments = Path(temporary)
        subprocess.run([
            "xcrun", "xcresulttool", "export", "attachments", "--path", str(result),
            "--output-path", str(attachments),
        ], check=True, stdout=subprocess.DEVNULL)
        manifest = json.loads((attachments / "manifest.json").read_text())
        for test in manifest:
            for attachment in test["attachments"]:
                name = attachment["suggestedHumanReadableName"]
                if not name.startswith(CAPTURE_PREFIX) or attachment["isAssociatedWithFailure"]:
                    continue
                capture = attachments / attachment["exportedFileName"]
                with capture.open("rb") as pixels:
                    if pixels.read(8) != b"\x89PNG\r\n\x1a\n":
                        raise ValueError(f"Invalid app window PNG: {capture}")
                name = name.removeprefix(CAPTURE_PREFIX).split("_0_")[0]
                slug = re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-")
                output = screenshot_dir / f"{len(captures) + 1:02d}-{slug}.png"
                shutil.copy2(capture, output)
                captures.append({"path": str(output), "test": test["testIdentifier"], "name": name})

    if not captures:
        raise ValueError("The Mac Omnibar drive recorded no app window captures")
    (evidence / "screenshots.json").write_text(json.dumps(captures, indent=2) + "\n")
    print(f"Exported {len(captures)} app window captures to {screenshot_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(export_captures(Path(sys.argv[1]), Path(sys.argv[2])))
