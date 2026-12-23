#!/usr/bin/env python3
"""Unit tests for apps/ios/scripts/spiti-mac-relauncher.py."""

from __future__ import annotations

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


class NormalizeNotesMarkdownTests(unittest.TestCase):
    def test_unescapes_shell_escaped_bullet_newlines(self) -> None:
        raw = (
            r"- Unified App Command hook action\n"
            r"- Hook-controlled event context fields\n"
            r"- In-process Mac UI command bridge"
        )
        expected = (
            "- Unified App Command hook action\n"
            "- Hook-controlled event context fields\n"
            "- In-process Mac UI command bridge"
        )
        self.assertEqual(relauncher.normalize_notes_markdown(raw), expected)

    def test_unescapes_crlf_and_blank_lines(self) -> None:
        raw = r"Paragraph 1\r\n\r\nParagraph 2\n- Item"
        expected = "Paragraph 1\n\nParagraph 2\n- Item"
        self.assertEqual(relauncher.normalize_notes_markdown(raw), expected)

    def test_preserves_inline_code_and_fenced_code_blocks(self) -> None:
        raw = (
            r"- Fixed `\n` rendering in What Changed notices\n"
            "- Preserves fenced blocks:\n"
            "```bash\n"
            r'printf "a\nb"'
            "\n```\n"
            r"- Preserves escaped \\n outside code"
        )
        expected = (
            "- Fixed `\\n` rendering in What Changed notices\n"
            "- Preserves fenced blocks:\n"
            "```bash\n"
            'printf "a\\nb"\n'
            "```\n"
            "- Preserves escaped \\\\n outside code"
        )
        self.assertEqual(relauncher.normalize_notes_markdown(raw), expected)

    def test_render_changes_markdown_normalizes_legacy_entries(self) -> None:
        rendered = relauncher.render_changes_markdown(
            [
                {
                    "title": "Hook palette commands & event context",
                    "timestamp": "2026-12-23T03:35:34+02:00",
                    "notes": r"- First\n- Second\n- Third",
                }
            ]
        )
        self.assertIn("- First\n- Second\n- Third\n", rendered)
        self.assertNotIn(r"\n", rendered)

    def test_stage_persists_normalized_notes_in_pending_and_status(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            state_dir = tmp_path / "state"
            target_app = tmp_path / "Applications" / "Spiti+.app"
            src_app = tmp_path / "src" / "Spiti.app"
            src_app.mkdir(parents=True)
            (src_app / "Info.plist").write_text("stub", encoding="utf-8")

            env = {
                "SPITI_MAC_RESTART_DIR": str(state_dir),
                "SPITI_MAC_APP_PATH": str(target_app),
                "SPITI_MAC_RESTART_SKIP_CODESIGN": "1",
                "SPITI_MAC_RESTART_NO_LAUNCHD": "1",
            }
            args = mock.Mock(
                app=str(src_app),
                title="Test update",
                notes=r"- One\n- Two",
                notes_file=None,
                build="test-build",
            )
            with (
                mock.patch.dict(os.environ, env, clear=False),
                mock.patch.object(relauncher, "is_app_running", return_value=True),
                mock.patch.object(relauncher, "post_darwin_notification"),
            ):
                rc = relauncher.cmd_stage(args)
                self.assertEqual(rc, 0)
                pending = json.loads((state_dir / "pending.json").read_text(encoding="utf-8"))
                self.assertEqual(pending["changes"][0]["notes"], "- One\n- Two")

                coordinator = relauncher.RelauncherCoordinator(target_app)
                status = coordinator.status_payload()
                self.assertEqual(status["changes"][0]["notes"], "- One\n- Two")


if __name__ == "__main__":
    unittest.main()
