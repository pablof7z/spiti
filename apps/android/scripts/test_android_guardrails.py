import pathlib
import runpy
import tempfile
import unittest


class AndroidPluginGuardrailTests(unittest.TestCase):
    def test_workspace_path_rule_checks_registered_plugin_sources(self):
        script = pathlib.Path(__file__).with_name("check-android-guardrails.py")
        check = runpy.run_path(str(script))["check_path_layer_guardrails"]
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory) / "test"
            root.mkdir()
            (root / "plugins.yaml").write_text(
                "plugins:\n"
                "  - id: example\n"
                "    android_gradle_dir: extensions/example\n"
                "    android_project: ':example'\n"
                "    android_class: ExamplePlugin\n"
                "    platforms: [android]\n"
                "  - id: unregistered\n"
                "    android_gradle_dir: extensions/unregistered\n",
                encoding="utf-8",
            )
            relatives = (
                "extensions/example/src/main/WorkspacePath.kt",
                "extensions/example/src/test/PluginTest.kt",
                "extensions/example/build/generated/Generated.kt",
                "extensions/unregistered/src/main/Unregistered.kt",
                "apps/android/core-domain/src/main/kotlin/io/f7z/spiti/domain/workspace/WorkspacePath.kt",
            )
            for relative_path in relatives:
                path = root / relative_path
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text('val stem = path.removeSuffix(".md")\n', encoding="utf-8")

            errors = []
            check(errors, root)
            self.assertEqual(len(errors), 1)
            self.assertIn("extensions/example/src/main/WorkspacePath.kt:1", errors[0])
