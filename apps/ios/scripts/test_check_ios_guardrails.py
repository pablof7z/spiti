#!/usr/bin/env python3
"""Unit and regression tests for deterministic guardrails and diff hazard scanning in check-ios-guardrails.py."""

import importlib.util
import pathlib
import subprocess
import tempfile
import unittest

SCRIPT_PATH = pathlib.Path(__file__).with_name("check-ios-guardrails.py")
SPEC = importlib.util.spec_from_file_location("check_ios_guardrails", SCRIPT_PATH)
assert SPEC and SPEC.loader
MOD = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MOD)


def _init_temp_git_repo(root: pathlib.Path) -> None:
    subprocess.run(["git", "-C", str(root), "init", "-q", "-b", "master"], check=True)
    subprocess.run(["git", "-C", str(root), "config", "user.email", "test@example.com"], check=True)
    subprocess.run(["git", "-C", str(root), "config", "user.name", "Test"], check=True)


class GuardrailsTests(unittest.TestCase):
    def test_no_animation_timelineview_handles_multiline_block_comments_and_strings(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            target = root / "apps" / "ios" / "Spiti" / "Countdown.swift"
            target.parent.mkdir(parents=True)
            # Comments (line + block) and strings must not trigger.
            target.write_text(
                "import SwiftUI\n"
                "// TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { _ in }\n"
                "/*\n"
                "TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { _ in }\n"
                "*/\n"
                "let doc = \"TimelineView(.animation)\"\n"
                "struct Good { var body: some View { TimelineView(.periodic(from: .now, by: 1.0)) { _ in EmptyView() } } }\n",
                encoding="utf-8",
            )
            self.assertEqual(MOD.check_no_animation_timelineview(root), [])

            # Single-line violation.
            target.write_text(
                "import SwiftUI\n"
                "struct Bad { var body: some View { TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { _ in EmptyView() } } }\n",
                encoding="utf-8",
            )
            errors = MOD.check_no_animation_timelineview(root)
            self.assertEqual(len(errors), 1)
            self.assertIn("no-animation-timelineview", errors[0])

            # Multi-line TimelineView(\n  .animation) violation.
            target.write_text(
                "import SwiftUI\n"
                "struct BadMulti {\n"
                "  var body: some View {\n"
                "    TimelineView(\n"
                "      .animation(minimumInterval: 1.0 / 30.0)\n"
                "    ) { _ in EmptyView() }\n"
                "  }\n"
                "}\n",
                encoding="utf-8",
            )
            errors = MOD.check_no_animation_timelineview(root)
            self.assertEqual(len(errors), 1)
            self.assertIn("no-animation-timelineview", errors[0])

    def test_workspace_store_published_ratchet_blocks_all_bypasses_and_ignores_comments_strings(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            store = root / "apps" / "ios" / "Spiti" / "Store" / "WorkspaceStore.swift"
            store.parent.mkdir(parents=True)
            store.write_text(
                "final class WorkspaceStore {\n"
                "    var paths: [String] = []\n"
                "    // @Published var commentedOutCounter = 0\n"
                "    /*\n"
                "    @Published var blockCommented = 0\n"
                "    */\n"
                "    let help = \"Never add @Published var foo here\"\n"
                "}\n",
                encoding="utf-8",
            )
            self.assertEqual(MOD.check_workspace_store_published_ratchet(root), [])

            # Multi-line modifier between @Published and var.
            store.write_text(
                "final class WorkspaceStore {\n"
                "    @Published\n"
                "    private(set)\n"
                "    var sneakyCounter: Int = 0\n"
                "}\n",
                encoding="utf-8",
            )
            errors = MOD.check_workspace_store_published_ratchet(root)
            self.assertEqual(len(errors), 1)
            self.assertIn("sneakyCounter", errors[0])

            # Two @Published declarations on the same line are both rejected.
            store.write_text(
                "final class WorkspaceStore {\n"
                "    @Published var paths: [String] = []; @Published var sneakySecond: Int = 0\n"
                "}\n",
                encoding="utf-8",
            )
            errors = MOD.check_workspace_store_published_ratchet(root)
            self.assertEqual(len(errors), 2)
            self.assertIn("paths", errors[0])
            self.assertIn("sneakySecond", errors[1])

    def test_diff_hazards_staged_reverted_plusplus_python_comments_and_invalid_base(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _init_temp_git_repo(root)
            (root / "apps" / "ios" / "Spiti").mkdir(parents=True)
            (root / "apps" / "ios" / "Spiti" / "Foo.swift").write_text("struct Clean {}\n", encoding="utf-8")
            (root / "tool.py").write_text("# init\n", encoding="utf-8")
            (root / "poll.ts").write_text("let x = 0;\n", encoding="utf-8")
            subprocess.run(["git", "-C", str(root), "add", "."], check=True)
            subprocess.run(["git", "-C", str(root), "commit", "-q", "-m", "init"], check=True)

            # 1. Staged-only hazards must be detected.
            (root / "apps" / "ios" / "Spiti" / "Foo.swift").write_text(
                "struct Dirty {\n  @Published var x = 0\n  func f() async { try? await Task.sleep(for: .seconds(1)) }\n}\n",
                encoding="utf-8",
            )
            subprocess.run(["git", "-C", str(root), "add", "apps/ios/Spiti/Foo.swift"], check=True)
            staged_res = MOD.scan_diff_hazards_from_text(MOD.collect_live_git_diff(root, "master"))
            self.assertTrue(staged_res["requiresSignalTrace"])
            self.assertIn("timer-or-poll-loop", {h["kind"] for h in staged_res["hazards"]})

            # 2. Committed hazard later reverted in working tree must NOT report phantom hazard.
            subprocess.run(["git", "-C", str(root), "checkout", "-q", "-b", "feat"], check=True)
            subprocess.run(["git", "-C", str(root), "commit", "-q", "-m", "add hazard"], check=True)
            (root / "apps" / "ios" / "Spiti" / "Foo.swift").write_text("struct Clean {}\n", encoding="utf-8")
            reverted_res = MOD.scan_diff_hazards_from_text(MOD.collect_live_git_diff(root, "master"))
            self.assertFalse(reverted_res["requiresSignalTrace"])

            # 3. Python # comments must not trigger hazards.
            (root / "tool.py").write_text(
                "# init\n# Avoid time.sleep and subprocess.run in hot loops\n",
                encoding="utf-8",
            )
            py_res = MOD.scan_diff_hazards_from_text(MOD.collect_live_git_diff(root, "master"))
            self.assertFalse(py_res["requiresSignalTrace"])

            # 4. Added line starting with `++ ` inside hunk must not disable rest of file.
            (root / "poll.ts").write_text("let x = 0;\n++ x;\nwhile (true) { }\n", encoding="utf-8")
            ts_res = MOD.scan_diff_hazards_from_text(MOD.collect_live_git_diff(root, "master"))
            self.assertTrue(ts_res["requiresSignalTrace"])
            self.assertIn("while-loop", {h["kind"] for h in ts_res["hazards"]})

            # 5. Nonexistent base_ref must fail loudly.
            with self.assertRaises(RuntimeError):
                MOD.collect_live_git_diff(root, "nonexistent/ref")

    def test_no_unannotated_timers_or_sleeps_blocks_polling_and_allows_explicit_reasons(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            (root / "apps" / "ios" / "Spiti").mkdir(parents=True)
            (root / "crates" / "demo" / "src").mkdir(parents=True)
            (root / "apps" / "backend" / "deploy" / "hooks").mkdir(parents=True)

            # Unannotated Swift Timer, Rust tokio::time::sleep, and Python time.sleep must all fail.
            (root / "apps" / "ios" / "Spiti" / "BadPoller.swift").write_text(
                "func start() {\n    Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in }\n}\n",
                encoding="utf-8",
            )
            (root / "crates" / "demo" / "src" / "lib.rs").write_text(
                "async fn poll() {\n    // timer-allow: polling\n    tokio::time::sleep(d).await;\n}\n",
                encoding="utf-8",
            )
            (root / "apps" / "backend" / "deploy" / "hooks" / "bridge.py").write_text(
                "import time\ntime.sleep(2)\n",
                encoding="utf-8",
            )
            errors = MOD.check_no_unannotated_timers_or_sleeps(root)
            self.assertEqual(len(errors), 3)
            self.assertTrue(all("[no-unannotated-timer-or-sleep]" in e for e in errors))

            # Valid non-polling annotations and #[cfg(test)] blocks pass cleanly.
            (root / "apps" / "ios" / "Spiti" / "BadPoller.swift").write_text(
                "func retry() async {\n    // timer-allow: retry-backoff\n    try? await Task.sleep(for: .seconds(1))\n}\n",
                encoding="utf-8",
            )
            (root / "crates" / "demo" / "src" / "lib.rs").write_text(
                "#[cfg(test)]\nmod tests {\n    async fn t() { let _ = '}'; tokio::time::sleep(d).await; }\n}\n",
                encoding="utf-8",
            )
            (root / "apps" / "backend" / "deploy" / "hooks" / "bridge.py").write_text(
                '"""Never call time.sleep(1) in hooks."""\nimport time\n# timer-allow: retry-backoff\ntime.sleep(2)\n',
                encoding="utf-8",
            )
            self.assertEqual(MOD.check_no_unannotated_timers_or_sleeps(root), [])

            # Imported/aliased calls, Swift Timer(timeInterval:), Rust #[cfg(test)] struct fields,
            # string-literal timer-allow bypasses, hyphenated suffixes, and prev-line bleed must all fail.
            (root / "apps" / "ios" / "Spiti" / "Bypasses.swift").write_text(
                'let s = "timer-allow: timeout"; let t = Timer(timeInterval: 0.2, repeats: true) { _ in }\n'
                '// timer-allow: timeout-polling\n'
                'DispatchQueue.main.asyncAfter(deadline: .now() + 1) {}\n'
                'Task.sleep(for: .seconds(1)) // timer-allow: ui-delay\n'
                'Thread.sleep(forTimeInterval: 1)\n',
                encoding="utf-8",
            )
            (root / "crates" / "demo" / "src" / "imported.rs").write_text(
                "use tokio::{sync::Mutex, time::{sleep, interval}};\n"
                "struct Store {\n"
                "    #[cfg(test)]\n"
                "    hook: Option<u8>,\n"
                "}\n"
                "#[allow(dead_code)] async fn prod() { let _ = interval(d); sleep(d).await; }\n",
                encoding="utf-8",
            )
            (root / "apps" / "backend" / "deploy" / "hooks" / "aliased.py").write_text(
                "from time import sleep as s\n"
                "s(1)\n",
                encoding="utf-8",
            )
            bypass_errors = MOD.check_no_unannotated_timers_or_sleeps(root)
            self.assertEqual(len(bypass_errors), 3)

            # Block comments and string literals must NOT trigger false positives.
            (root / "apps" / "ios" / "Spiti" / "Bypasses.swift").write_text(
                '/* Timer.scheduledTimer(...) */\nlet msg = "Avoid Task.sleep polling"\n',
                encoding="utf-8",
            )
            (root / "crates" / "demo" / "src" / "imported.rs").write_text(
                '/* tokio::time::sleep(d).await; */\nconst MSG: &str = "avoid std::thread::sleep";\n',
                encoding="utf-8",
            )
            (root / "apps" / "backend" / "deploy" / "hooks" / "aliased.py").write_text(
                '"""time.sleep(1)"""\nMSG = "asyncio.sleep(1)"\n',
                encoding="utf-8",
            )
            self.assertEqual(MOD.check_no_unannotated_timers_or_sleeps(root), [])

            # Parent directory named "tests" must not suppress scanning inside root.
            nested = root / "tests" / "checkout"
            (nested / "apps" / "backend" / "src").mkdir(parents=True)
            (nested / "apps" / "backend" / "src" / "main.rs").write_text(
                "fn main() { std::thread::sleep(d); }\n",
                encoding="utf-8",
            )
            self.assertEqual(len(MOD.check_no_unannotated_timers_or_sleeps(nested)), 1)

    def test_plugin_host_forbids_published_note_data_and_editor_decorations(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            host = root / "apps" / "ios" / "Spiti" / "Extensions" / "SpitiExtensionHost.swift"
            host.parent.mkdir(parents=True)
            host.write_text(
                "final class SpitiExtensionHost: ObservableObject {\n"
                "    @Published private(set) var noteDataRevision: Int = 0\n"
                "    @Published private(set) var editorDecorationsRevision: Int = 0\n"
                "}\n",
                encoding="utf-8",
            )
            errors = MOD.check_plugin_host_perf_and_isolation(root)
            self.assertEqual(len(errors), 2)
            self.assertTrue(all("no-published-high-freq-plugin-host" in err for err in errors))

    def test_no_deleted_code_tombstone_tests_covers_comments_allowlist_and_all_dirs(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            # Clean files: comments, allowlisted line, and legitimate user-deletion behavior tests.
            swift_clean = root / "apps" / "ios" / "SpitiTests" / "CleanTests.swift"
            swift_clean.parent.mkdir(parents=True)
            swift_clean.write_text(
                "// func testFooRejectsRemovedBar() {}\n"
                "// Expected deleted verb to be rejected\n"
                "func testAllRootsDeletedShowsEmptyState() {}\n"
                "func testStickyRetentionPrunesDeletedNotes() {}\n"
                'func testAllowed() { _ = "Expected deleted verb to be rejected" } // guardrail-allow(no-deleted-code-tombstone-tests): temp migration (expires 2099-01-01, approved: pablo)\n',
                encoding="utf-8",
            )
            self.assertEqual(MOD.check_no_deleted_code_tombstone_tests(root), [])

            # Real violations across every covered directory.
            cases = [
                (
                    root / "apps" / "ios" / "SpitiTests" / "BadSwiftTests.swift",
                    "func testMacAppCommandDecodesRunAndRejectsDeletedVerbs() {}\n",
                ),
                (
                    root / "apps" / "ios" / "SpitiUIReviewTests" / "BadUITests.swift",
                    "func testNoteActionsMenuOmitsRemovedInsertWidgetsMenu() {}\n",
                ),
                (
                    root / "plugins" / "demo" / "ios" / "Tests" / "BadPluginTests.swift",
                    'let msg = "Expected deleted verb to be rejected"\n',
                ),
                (
                    root / "apps" / "backend" / "tests" / "bad_cli.rs",
                    "let removed_subcmd = run();\n",
                ),
                (
                    root / "crates" / "demo" / "src" / "lib.rs",
                    "fn rejects_removed_event() {}\n",
                ),
                (
                    root / "plugins" / "demo" / "rust" / "tests" / "bad.rs",
                    'assert!(err, "removed field must be rejected");\n',
                ),
            ]
            for path, content in cases:
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(content, encoding="utf-8")

            errors = MOD.check_no_deleted_code_tombstone_tests(root)
            self.assertEqual(len(errors), len(cases), errors)
            self.assertTrue(all("[no-deleted-code-tombstone-tests]" in err for err in errors))

    def test_spiti_host_no_carve_outs_catches_tuple_forced_targets_and_protocol_guarded(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            proto = root / "crates" / "spiti-host" / "src" / "control_socket" / "protocol.rs"
            proto.parent.mkdir(parents=True)
            proto.write_text(
                "pub enum ControlRequest {\n"
                "    Guarded {\n"
                "        group_id: Uuid,\n"
                "    },\n"
                "}\n",
                encoding="utf-8",
            )
            ws = root / "crates" / "notes-peer" / "src" / "workspace_ops.rs"
            ws.parent.mkdir(parents=True)
            ws.write_text(
                "pub fn plan_checked_sync_updates(\n"
                "    store: &mut CheckpointStore,\n"
                "    edited_notes: &[(WorkspacePath, Option<String>, String)],\n"
                "    forced_targets: &[(WorkspacePath, bool)],\n"
                ") -> Result<Vec<(WorkspacePath, String)>> {\n"
                "    Ok(Vec::new())\n"
                "}\n",
                encoding="utf-8",
            )
            errors = MOD.check_spiti_host_no_carve_outs(root)
            self.assertEqual(len(errors), 2, errors)
            self.assertTrue(any("protocol.rs" in e for e in errors), errors)
            self.assertTrue(any("workspace_ops.rs" in e for e in errors), errors)

    def test_no_deleted_omnibar_placement_abstractions_catches_all_symbols_and_allows_clean_code(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            clean = root / "apps" / "ios" / "Spiti" / "CleanOmnibar.swift"
            clean.parent.mkdir(parents=True)
            clean.write_text(
                "import SwiftUI\n"
                "// PanePlacement, OpenDisposition, LauncherURLAction, askParameters are deleted\n"
                "/*\n"
                "CommandTarget.launcherPreset\n"
                "CommandStepArgument.ask\n"
                "tryFocusOtherWindowOwningLayout\n"
                "*/\n"
                'let note = "PaneTargetName PaneCommandTarget CommandParameterID.splitSize"\n'
                "struct OpenDispositionPresentation {}\n"
                "struct OpenDispositionContextMenuButtons: View { var body: some View { EmptyView() } }\n"
                "let d: Disposition = .split(.right, nil)\n"
                "let allowed = PanePlacement() // guardrail-allow(no-deleted-omnibar-placement-abstractions): migration (expires 2099-01-01, approved: pablo)\n",
                encoding="utf-8",
            )
            self.assertEqual(MOD.check_no_deleted_omnibar_placement_abstractions(root), [])

            cases = [
                (root / "apps" / "ios" / "Spiti" / "Bad1.swift", "let x: PanePlacement = .current\n", "PanePlacement"),
                (root / "apps" / "ios" / "Spiti" / "Bad2.swift", "let x: OpenDisposition = .current\n", "OpenDisposition"),
                (root / "apps" / "ios" / "Spiti" / "Bad3.swift", "let x = LauncherURLAction()\n", "LauncherURLAction"),
                (root / "apps" / "ios" / "Spiti" / "Bad4.swift", "let x = LauncherItem.Kind.urlAction\n", "LauncherItem.Kind.urlAction"),
                (root / "apps" / "ios" / "Spiti" / "Bad5.swift", "let x = LauncherItem.Kind.create\n", "LauncherItem.Kind.create"),
                (root / "apps" / "ios" / "Spiti" / "Bad6.swift", "let x = CommandTarget.launcherPreset\n", "CommandTarget.launcherPreset"),
                (root / "apps" / "ios" / "SpitiExtensionPoints" / "Sources" / "Bad7.swift", "let x = CommandParameterID.splitSize\n", "CommandParameterID.splitSize"),
                (root / "apps" / "ios" / "SpitiExtensionPoints" / "Sources" / "Bad8.swift", "let x = CommandSemanticType.splitSize\n", "CommandSemanticType.splitSize"),
                (root / "apps" / "ios" / "SpitiExtensionPoints" / "Sources" / "Bad9.swift", "let x = ParameterProvenance.typeDynamic\n", "ParameterProvenance.typeDynamic"),
                (root / "apps" / "ios" / "Spiti" / "Bad10.swift", "let x = CommandStepArgument.ask\n", "CommandStepArgument.ask"),
                (root / "apps" / "ios" / "Spiti" / "Bad11.swift", "func run(askParameters: [String]) {}\n", "askParameters"),
                (root / "apps" / "ios" / "Spiti" / "Bad12.swift", "func tryFocusOtherWindowOwningLayout() {}\n", "tryFocusOtherWindowOwningLayout"),
                (root / "apps" / "ios" / "SpitiTests" / "Bad13.swift", "let x: PaneTargetName = .left\n", "PaneTargetName"),
                (root / "plugins" / "demo" / "ios" / "Sources" / "Bad14.swift", "let x: PaneCommandTarget = .active\n", "PaneCommandTarget"),
            ]
            for path, content, _ in cases:
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(content, encoding="utf-8")

            errors = MOD.check_no_deleted_omnibar_placement_abstractions(root)
            self.assertEqual(len(errors), len(cases), errors)
            self.assertTrue(all("[no-deleted-omnibar-placement-abstractions]" in err for err in errors))
            for _, _, symbol in cases:
                self.assertTrue(any(f"`{symbol}`" in err for err in errors), f"Missing error for {symbol}: {errors}")

    def test_json_decoding_boundaries_guardrails(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            # Clean files: Bridges, plugin Transports, comments, and pure Foundation codecs.
            bridge = root / "apps" / "ios" / "Spiti" / "Bridges" / "Bridge.swift"
            bridge.parent.mkdir(parents=True)
            bridge.write_text(
                "import Foundation\n"
                "import NotesPeer\n"
                "import SpitiHost\n"
                "@_spi(SpitiHostTransport) import SpitiExtensionPoints\n"
                "func f(n: LocalNotes) throws { _ = try n.pathSettings(); _ = JSONDecoder() }\n",
                encoding="utf-8",
            )
            transport = root / "plugins" / "demo" / "ios" / "Sources" / "DemoPlugin" / "Transports" / "Client.swift"
            transport.parent.mkdir(parents=True)
            transport.write_text(
                "import Foundation\n"
                "func decode(_ d: Data) throws -> Int { try JSONDecoder().decode(Int.self, from: d) }\n",
                encoding="utf-8",
            )
            comment_only = root / "apps" / "ios" / "Spiti" / "SafeView.swift"
            comment_only.write_text(
                "import SwiftUI\n"
                "// JSONDecoder() in a comment must not trigger\n"
                "struct SafeView: View { var body: some View { EmptyView() } }\n",
                encoding="utf-8",
            )
            self.assertEqual(MOD.check_json_decoding_boundaries(root), [])

            # Violations for all 5 rules.
            bad_view = root / "apps" / "ios" / "Spiti" / "BadView.swift"
            bad_view.write_text("import SwiftUI\nlet d = JSONDecoder()\n", encoding="utf-8")

            bad_plugin = root / "plugins" / "demo" / "ios" / "Sources" / "DemoPlugin" / "Bad.swift"
            bad_plugin.write_text("import Foundation\nlet d = JSONDecoder()\n", encoding="utf-8")

            bad_transport = root / "plugins" / "demo" / "ios" / "Sources" / "DemoPlugin" / "Transports" / "BadTransport.swift"
            bad_transport.write_text("import SpitiExtensionPoints\n", encoding="utf-8")

            bad_host_import = root / "apps" / "ios" / "Spiti" / "BadHost.swift"
            bad_host_import.write_text("import SpitiHost\n", encoding="utf-8")

            bad_spi = root / "plugins" / "demo" / "ios" / "Tests" / "BadTests.swift"
            bad_spi.parent.mkdir(parents=True)
            bad_spi.write_text("@_spi(SpitiHostTransport) import SpitiExtensionPoints\n", encoding="utf-8")

            bad_notes_peer = root / "apps" / "ios" / "Spiti" / "BadNotesPeer.swift"
            bad_notes_peer.write_text("import NotesPeer\nfunc f(n: LocalNotes) throws { _ = try n.pathSettings() }\n", encoding="utf-8")

            errors = MOD.check_json_decoding_boundaries(root)
            joined = "\n".join(errors)
            self.assertEqual(len(errors), 6, joined)
            for rule in (
                "no-json-codec-in-swiftui",
                "no-json-codec-outside-plugin-transports",
                "no-spiti-host-import-outside-bridges",
                "no-spi-host-transport-outside-bridges",
                "no-raw-notes-peer-json-outside-bridges",
            ):
                self.assertIn(f"[{rule}]", joined)

    def test_no_sync_coordinator_store_reload(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            coord = root / "apps" / "ios" / "Spiti" / "Store" / "WorkspaceSyncCoordinator.swift"
            coord.parent.mkdir(parents=True)
            coord.write_text(
                "import Foundation\n"
                "// store.reload() and store.reconcileFolderAsync(forceReload: true) in comments are fine\n"
                "final class WorkspaceSyncCoordinator {\n"
                "    func renameGroup(_ name: String) throws { try store.renameGroup(name) }\n"
                "}\n",
                encoding="utf-8",
            )
            self.assertEqual(MOD.check_no_sync_coordinator_store_reload(root), [])

            coord.write_text(
                "import Foundation\n"
                "final class WorkspaceSyncCoordinator {\n"
                "    func a() throws { try store.reload() }\n"
                "    func b() async { await store.reconcileFolderAsync(forceReload: true) }\n"
                "}\n",
                encoding="utf-8",
            )
            errors = MOD.check_no_sync_coordinator_store_reload(root)
            self.assertEqual(len(errors), 2, errors)
            self.assertTrue(all("[no-sync-coordinator-store-reload]" in err for err in errors))

    def test_spiti_folder_layer_dag_guardrail(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            spiti = root / "apps" / "ios" / "Spiti"
            for rel, content in [
                ("Store/WorkspaceStore.swift", "final class WorkspaceStore {}\n"),
                ("Bridges/HostBridge.swift", "final class HostBridge { var s: WorkspaceStore? }\n"),
                ("Extensions/ExtHost.swift", "final class ExtHost { var b: HostBridge?; var s: WorkspaceStore? }\n"),
                ("Commands/CmdRouter.swift", "final class CmdRouter { var e: ExtHost? }\n"),
                ("Shell/RootShell.swift", "final class RootShell { var r: CmdRouter? }\n"),
                ("App/SpitiApp.swift", "struct SpitiApp { var shell: RootShell? }\n"),
            ]:
                p = spiti / rel
                p.parent.mkdir(parents=True, exist_ok=True)
                p.write_text(content, encoding="utf-8")
            self.assertEqual(MOD.check_spiti_folder_layer_dag(root), [])

            # Inject real past regressions: Store -> Shell, Extensions -> Commands, Shell -> App
            (spiti / "Store" / "BadStore.swift").write_text("struct BadStore { var x: RootShell? }\n", encoding="utf-8")
            (spiti / "Extensions" / "BadExt.swift").write_text("struct BadExt { var r: CmdRouter? }\n", encoding="utf-8")
            (spiti / "Shell" / "BadShell.swift").write_text("struct BadShell { var a: SpitiApp? }\n", encoding="utf-8")
            errors = MOD.check_spiti_folder_layer_dag(root)
            self.assertEqual(len(errors), 3, errors)
            self.assertTrue(all("[spiti-folder-layer-dag]" in err for err in errors))
            self.assertTrue(any("`Spiti/Store`" in err and "`RootShell`" in err for err in errors))
            self.assertTrue(any("`Spiti/Extensions`" in err and "`CmdRouter`" in err for err in errors))
            self.assertTrue(any("`Spiti/Shell`" in err and "`SpitiApp`" in err for err in errors))


if __name__ == "__main__":
    unittest.main()
