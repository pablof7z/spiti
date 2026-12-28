#!/usr/bin/env python3
"""Unit tests for apps/ios/scripts/spiti-mac-relauncher.py."""

from __future__ import annotations

import argparse
import datetime
import importlib.util
import json
import os
import pathlib
import tempfile
import unittest
from unittest import mock

SCRIPT_PATH = pathlib.Path(__file__).resolve().with_name("spiti-mac-relauncher.py")
SPEC = importlib.util.spec_from_file_location("spiti_mac_relauncher", SCRIPT_PATH)
assert SPEC and SPEC.loader
relauncher = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(relauncher)


class SpitiMacRelauncherTests(unittest.TestCase):
    def test_normalize_and_merge_unique_paths(self) -> None:
        self.assertEqual(
            relauncher.normalize_changelog_path("projects/spiti/changelog/2026-12/28-foo.md"),
            "/projects/spiti/changelog/2026-12/28-foo",
        )
        self.assertEqual(
            relauncher.merge_unique_paths(
                ["/projects/spiti/changelog/2026-12/28-a"],
                ["projects/spiti/changelog/2026-12/28-a.md", "projects/spiti/changelog/2026-12/28-b"],
            ),
            ["/projects/spiti/changelog/2026-12/28-a", "/projects/spiti/changelog/2026-12/28-b"],
        )

    def test_render_since_last_launch_note_uses_path_in_filter(self) -> None:
        paths = [
            "/projects/spiti/changelog/2026-12/28-a",
            "/projects/spiti/changelog/2026-12/28-b",
            "/projects/spiti/changelog/2026-12/28-c",
        ]
        md = relauncher.render_since_last_launch_note(paths)
        self.assertIn("```spiti-view", md)
        self.assertIn('"in"', md)
        for path in paths:
            self.assertIn(path, md)

    def test_plan_changelog_archives_keeps_today_and_yesterday_flat(self) -> None:
        today = datetime.date(2026, 12, 28)
        paths = [
            "/projects/spiti/changelog",
            "/projects/spiti/changelog/since-last-launch",
            "/projects/spiti/changelog/2026-12-28-today-item",
            "/projects/spiti/changelog/2026-12-27-yesterday-item",
            "/projects/spiti/changelog/2026-12-26-two-days-ago",
            "/projects/spiti/changelog/2026-11-30-last-month",
            "/projects/spiti/changelog/2026-12/20-already-archived",
        ]
        moves = relauncher.plan_changelog_archives(paths, today=today)
        self.assertEqual(
            moves,
            [
                (
                    "/projects/spiti/changelog/2026-12-26-two-days-ago",
                    "/projects/spiti/changelog/2026-12/26-two-days-ago",
                ),
                (
                    "/projects/spiti/changelog/2026-11-30-last-month",
                    "/projects/spiti/changelog/2026-11/30-last-month",
                ),
            ],
        )

    def test_stage_swap_and_consume_applied_changes(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            state = root / "state"
            apps_dir = root / "apps"
            src_app = root / "built" / "Spiti.app"
            (src_app / "Contents" / "MacOS").mkdir(parents=True)
            (src_app / "Contents" / "MacOS" / "Spiti").write_text("binary", encoding="utf-8")
            target_app = apps_dir / "Spiti+.app"

            env_patch = {
                "SPITI_MAC_RESTART_DIR": str(state),
                "SPITI_MAC_APP_PATH": str(target_app),
                "SPITI_MAC_RESTART_NO_LAUNCHD": "1",
                "SPITI_MAC_RESTART_SKIP_CODESIGN": "1",
                "SPITI_MAC_RESTART_SKIP_OPEN": "1",
                "SPITI_MAC_RESTART_SKIP_SPITI_SYNC": "1",
            }
            with mock.patch.dict(os.environ, env_patch, clear=False), \
                mock.patch.object(relauncher, "is_app_running", return_value=True), \
                mock.patch.object(relauncher, "post_darwin_notification"):
                for slug in ["28-one", "28-two", "28-three"]:
                    args = argparse.Namespace(
                        app=str(src_app),
                        changelog=f"projects/spiti/changelog/2026-12/{slug}.md",
                        group="personal",
                        build="abc123",
                    )
                    self.assertEqual(relauncher.cmd_stage(args), 0)

                coordinator = relauncher.RelauncherCoordinator(target_app)
                status = coordinator.status_payload()
                self.assertTrue(status["staged"])
                self.assertEqual(status["generation"], 3)
                self.assertEqual(status["group"], "personal")
                self.assertEqual(
                    status["changelogPaths"],
                    [
                        "/projects/spiti/changelog/2026-12/28-one",
                        "/projects/spiti/changelog/2026-12/28-two",
                        "/projects/spiti/changelog/2026-12/28-three",
                    ],
                )

                with mock.patch.object(relauncher, "update_since_last_launch_view") as sync_mock:
                    with relauncher.deploy_lock():
                        self.assertTrue(relauncher.apply_staged_update_locked(target_app))
                    sync_mock.assert_called_once_with(
                        "personal",
                        [
                            "/projects/spiti/changelog/2026-12/28-one",
                            "/projects/spiti/changelog/2026-12/28-two",
                            "/projects/spiti/changelog/2026-12/28-three",
                        ],
                    )

                consumed = coordinator.consume_applied_changes(consume=True)
                self.assertEqual(consumed["group"], "personal")
                self.assertEqual(len(consumed["changelogPaths"]), 3)
                self.assertEqual(consumed["sinceLastLaunchPath"], "/projects/spiti/changelog/since-last-launch")

                # Consuming a second time returns empty list.
                empty = coordinator.consume_applied_changes(consume=True)
                self.assertEqual(empty["changelogPaths"], [])


if __name__ == "__main__":
    unittest.main()
