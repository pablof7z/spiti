import json
import tempfile
import unittest
from pathlib import Path

import visual_assert


class VisualAssertTests(unittest.TestCase):
    def test_detect_provider_precedence_and_codex_fallback(self) -> None:
        self.assertEqual(
            visual_assert.detect_provider("auto", env={"GEMINI_API_KEY": "k", "OPENAI_API_KEY": "o"}, which=lambda _: None),
            "gemini",
        )
        self.assertEqual(
            visual_assert.detect_provider("auto", env={"ANTHROPIC_API_KEY": "a"}, which=lambda _: None),
            "anthropic",
        )
        self.assertEqual(
            visual_assert.detect_provider("auto", env={"OPENAI_API_KEY": "o"}, which=lambda _: None),
            "openai",
        )
        self.assertEqual(
            visual_assert.detect_provider("auto", env={"OPENROUTER_API_KEY": "r"}, which=lambda _: None),
            "openrouter",
        )
        self.assertEqual(
            visual_assert.detect_provider("auto", env={}, which=lambda name: "/usr/local/bin/codex" if name == "codex" else None),
            "codex",
        )
        with self.assertRaises(visual_assert.VisualAssertConfigError):
            visual_assert.detect_provider("auto", env={}, which=lambda _: None)

    def test_parse_structured_response_strips_fences_and_recomputes_pass(self) -> None:
        raw = """```json
        {
          "pass": true,
          "statements": [
            {"statement": "Header visible", "pass": true, "reasoning": "Visible at top."},
            {"statement": "No clipped verb", "pass": false, "reasoning": "Verb is clipped to 'n'."}
          ]
        }
        ```"""
        passed, statements = visual_assert.parse_structured_response(raw, ["Header visible", "No clipped verb"])
        self.assertFalse(passed)
        self.assertEqual(len(statements), 2)
        self.assertTrue(statements[0].passed)
        self.assertFalse(statements[1].passed)

    def test_run_spec_matches_xcresult_manifest_and_handles_missing_and_comparison(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            attachments = root / "attachments"
            attachments.mkdir()
            img1 = attachments / "ABC-1.png"
            img2 = attachments / "ABC-2.png"
            img1.write_bytes(b"\x89PNG\r\n\x1a\n")
            img2.write_bytes(b"\x89PNG\r\n\x1a\n")

            manifest = [
                {
                    "testIdentifier": "BlockWorkspaceWorkflowTests/testOmnibar",
                    "attachments": [
                        {
                            "exportedFileName": "ABC-1.png",
                            "suggestedHumanReadableName": "Omnibar Root Search_0.png",
                        },
                        {
                            "exportedFileName": "ABC-2.png",
                            "suggestedHumanReadableName": "Omnibar New View Path_0.png",
                        },
                    ],
                }
            ]
            (attachments / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")

            spec = {
                "checks": [
                    {
                        "name": "new-view-path",
                        "match": "Omnibar New View Path",
                        "assertions": ["Verb is visible", "No raw slash paths"],
                    },
                    {
                        "name": "header-stability",
                        "before": "Omnibar Root Search",
                        "after": "Omnibar New View Path",
                        "assertions": ["Header height is unchanged"],
                    },
                    {
                        "name": "missing-shot",
                        "match": "Nonexistent Capture",
                        "assertions": ["Something"],
                    },
                ]
            }
            spec_path = root / "spec.json"
            spec_path.write_text(json.dumps(spec), encoding="utf-8")

            seen_media: list[list[str]] = []

            def fake_provider(media: list[Path], prompt: str, _model: str, _env: dict[str, str]) -> str:
                seen_media.append([p.name for p in media])
                if len(media) == 2:
                    self.assertIn("Image 1 is BEFORE, Image 2 is AFTER", prompt)
                    return json.dumps(
                        {
                            "pass": True,
                            "statements": [
                                {"statement": "Header height is unchanged", "pass": True, "reasoning": "Same height."}
                            ],
                        }
                    )
                return json.dumps(
                    {
                        "pass": True,
                        "statements": [
                            {"statement": "Verb is visible", "pass": True, "reasoning": "Clear."},
                            {"statement": "No raw slash paths", "pass": True, "reasoning": "Rich rows."},
                        ],
                    }
                )

            results = visual_assert.run_spec(
                spec_path=spec_path,
                attachments_dir=attachments,
                provider="gemini",
                model="gemini-2.5-flash",
                provider_override=fake_provider,
            )

            self.assertEqual(seen_media, [["ABC-2.png"], ["ABC-1.png", "ABC-2.png"]])
            self.assertEqual(len(results), 3)
            self.assertTrue(results[0].passed)
            self.assertTrue(results[1].passed)
            self.assertFalse(results[2].passed)
            self.assertIn("No attachment matching", results[2].error or "")

    def test_publish_results_to_spiti_deduplicates_and_skips_failed_checks(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            img1 = root / "shot1.png"
            img2 = root / "shot2.png"
            img1.write_bytes(b"\x89PNG\r\n\x1a\n")
            img2.write_bytes(b"\x89PNG\r\n\x1a\n")

            results = [
                visual_assert.CheckResult(
                    name="Check A",
                    media_paths=[str(img1)],
                    provider="codex",
                    model="codex-default",
                    passed=True,
                    statements=[],
                ),
                visual_assert.CheckResult(
                    name="Check B",
                    media_paths=[str(img1), str(img2)],
                    provider="codex",
                    model="codex-default",
                    passed=True,
                    statements=[],
                ),
                visual_assert.CheckResult(
                    name="Check Failed",
                    media_paths=[str(img2)],
                    provider="codex",
                    model="codex-default",
                    passed=False,
                    statements=[],
                ),
            ]
            calls: list[list[str]] = []

            class FakeProc:
                returncode = 0
                stdout = ""
                stderr = ""

            def fake_runner(cmd: list[str], **_kwargs: object) -> FakeProc:
                calls.append(cmd)
                return FakeProc()

            attached = visual_assert.publish_results_to_spiti(
                results,
                note_path="projects/spiti/work/navigation/test",
                group="personal",
                runner=fake_runner,  # type: ignore[arg-type]
            )
            self.assertEqual(attached, [str(img1), str(img2)])
            self.assertEqual(len(calls), 2)
            self.assertEqual(
                calls[0],
                ["spiti", "attach", "projects/spiti/work/navigation/test", str(img1), "--alt", "Check A", "-g", "personal"],
            )


if __name__ == "__main__":
    unittest.main()
