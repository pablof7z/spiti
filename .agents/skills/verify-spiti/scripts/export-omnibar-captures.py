#!/usr/bin/env python3
"""Collect Mac Omnibar images acknowledged by the synthetic app during XCTest."""

import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile


def export_captures(result: Path, evidence: Path) -> int:
    screenshot_dir = evidence / "screenshots"
    screenshot_dir.mkdir(exist_ok=True)
    fixture_storage = Path(tempfile.gettempdir()) / "SpitiUIReview"
    captures = []
    with tempfile.TemporaryDirectory(prefix="spiti-capture-receipts-") as temporary:
        receipts = Path(temporary)
        subprocess.run([
            "xcrun", "xcresulttool", "export", "attachments", "--path", str(result),
            "--output-path", str(receipts),
        ], check=True, stdout=subprocess.DEVNULL)
        manifest = json.loads((receipts / "manifest.json").read_text())
        for test in manifest:
            for attachment in test["attachments"]:
                exported = receipts / attachment["exportedFileName"]
                if attachment["isAssociatedWithFailure"]:
                    continue
                name = attachment["suggestedHumanReadableName"].split("_0_")[0]
                if exported.suffix == ".txt":
                    receipt = exported.read_text().strip()
                    if not re.fullmatch(r"[A-F0-9-]{36}/review-window-[0-9]+\.png", receipt):
                        continue
                    capture = fixture_storage / receipt
                elif exported.suffix == ".png" and name.endswith(" (App Screenshot)"):
                    capture = exported
                    name = name.removesuffix(" (App Screenshot)")
                else:
                    continue
                with capture.open("rb") as pixels:
                    if pixels.read(8) != b"\x89PNG\r\n\x1a\n":
                        raise ValueError(f"Invalid app window PNG: {capture}")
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
