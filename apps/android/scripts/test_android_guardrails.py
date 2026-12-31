import pathlib
import runpy
import tempfile
import unittest


class AndroidPluginGuardrailTests(unittest.TestCase):
    def test_workspace_path_rule_checks_plugin_android_sources(self):
        script = pathlib.Path(__file__).with_name("check-android-guardrails.py")
        check = runpy.run_path(str(script))["check_path_layer_guardrails"]
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory) / "test"
            root.mkdir()
            relatives = (
                "plugins/example/android/src/main/WorkspacePath.kt",
                "plugins/example/android/src/test/PluginTest.kt",
                "plugins/example/android/build/generated/Generated.kt",
                "apps/android/core-domain/src/main/kotlin/io/f7z/spiti/domain/workspace/WorkspacePath.kt",
            )
            for relative_path in relatives:
                path = root / relative_path
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text('val stem = path.removeSuffix(".md")\n', encoding="utf-8")

            errors = []
            check(errors, root)
            self.assertEqual(len(errors), 1)
            self.assertIn("plugins/example/android/src/main/WorkspacePath.kt:1", errors[0])
