#!/usr/bin/env python3
"""Comprehensive regression test suite for dep_graph.py covering all /interrogate findings."""

from __future__ import annotations

import contextlib
import io
import json
import pathlib
import re
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import dep_graph


def _write_files(root: pathlib.Path, files: dict[str, str]) -> None:
    for rel, content in files.items():
        p = root / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(content, encoding="utf-8")


def _five_views_observing(store_name: str, style: str = "observed") -> str:
    """Generate 5 SwiftUI View structs observing `store_name` so it crosses GlobalBroadcaster threshold."""
    lines: list[str] = []
    for i in range(1, 6):
        if style == "environment":
            prop = f"@Environment({store_name}.self) private var store"
        else:
            prop = f"@ObservedObject var store: {store_name}"
        lines.append(
            f"struct SubscriberView{i}: View {{\n"
            f"    {prop}\n"
            f"    var body: some View {{ Text(\"v{i}\") }}\n"
            f"}}\n"
        )
    return "\n".join(lines)


def _run_cli(args: list[str]) -> tuple[int, str, str]:
    out_buf = io.StringIO()
    err_buf = io.StringIO()
    with contextlib.redirect_stdout(out_buf), contextlib.redirect_stderr(err_buf):
        rc = dep_graph.main(args)
    return rc, out_buf.getvalue(), err_buf.getvalue()


class TestRulesAndCLI(unittest.TestCase):
    def test_rule_selection_separates_tier1_from_swift_ui_render_purity(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write_files(root, {
                "apps/ios/Spiti/Store.swift": (
                    "final class BigStore: ObservableObject {\n"
                    "    @Published var tick: Int = 0\n"
                    "}\n"
                    + _five_views_observing("BigStore")
                    + "\nstruct RenderBadView: View {\n"
                    "    var body: some View {\n"
                    "        let _ = FileManager.default.contents(atPath: \"/tmp/a\")\n"
                    "        Text(\"bad\")\n"
                    "    }\n"
                    "}\n"
                ),
                "plugins/demo/Sources/DemoPlugin/DemoFeed.swift": (
                    "final class DemoFeed {\n"
                    "    let store: BigStore\n"
                    "    func pollLoop() async {\n"
                    "        while !Task.isCancelled {\n"
                    "            store.tick += 1\n"
                    "        }\n"
                    "    }\n"
                    "}\n"
                ),
                "plugins/demo/rust/src/lib.rs": (
                    "impl DemoPlugin {\n"
                    "    fn query_plugin(&self, query_id: &str, _p: &str) -> Result<Vec<u8>, ()> {\n"
                    "        match query_id {\n"
                    "            \"read_cfg\" => { let _ = std::fs::read_to_string(\"/etc/hosts\"); Ok(vec![]) }\n"
                    "            _ => Ok(vec![]),\n"
                    "        }\n"
                    "    }\n"
                    "}\n"
                ),
            })

            # Tier 1 only: rust-query-purity + inverted-signal-fanout -> no swift-ui-render-purity noise, exits 1
            rc, out, err = _run_cli([
                "--repo", str(root), "check",
                "--rule", "rust-query-purity",
                "--rule", "inverted-signal-fanout",
                "--json",
            ])
            self.assertEqual(rc, 1, err)
            data = json.loads(out)
            rules_seen = {v["rule"] for v in data["violations"]}
            self.assertEqual(rules_seen, {"rust-query-purity", "inverted-signal-fanout"})

            # Tier 2 only: swift-ui-render-purity -> warning only, exits 0
            rc2, out2, _ = _run_cli([
                "--repo", str(root), "check",
                "--rule", "swift-ui-render-purity",
                "--json",
            ])
            self.assertEqual(rc2, 0)
            data2 = json.loads(out2)
            self.assertEqual({v["rule"] for v in data2["violations"]}, {"swift-ui-render-purity"})
            self.assertTrue(all(v["severity"] == "warning" for v in data2["violations"]))

            # Default: all 3 rules
            rc3, out3, _ = _run_cli(["--repo", str(root), "check", "--json"])
            self.assertEqual(rc3, 1)
            data3 = json.loads(out3)
            self.assertEqual(
                {v["rule"] for v in data3["violations"]},
                {"rust-query-purity", "inverted-signal-fanout", "swift-ui-render-purity"},
            )

    def test_scope_zero_matches_exits_2_with_stderr(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write_files(root, {
                "plugins/demo/rust/src/lib.rs": "pub fn clean_helper() -> usize { 42 }\n",
            })
            rc, _out, err = _run_cli([
                "--repo", str(root), "check",
                "--scope", "totally_nonexistent_symbol_xyz",
            ])
            self.assertEqual(rc, 2)
            self.assertIn("matched 0 nodes", err)


class TestRustAnalysis(unittest.TestCase):
    def test_rust_lexer_char_literals_lifetimes_nested_comments_raw_strings(self) -> None:
        src = (
            "/* outer /* nested { */ still comment } */\n"
            "pub fn parse_braces<'a>(s: &'a str, _b: &'static str, _c: &'_ str) -> bool {\n"
            "    let a = '{';\n"
            "    let b = '}';\n"
            "    let q = '\"';\n"
            "    let sq = '\\'';\n"
            "    let u = '\\u{7d}';\n"
            "    let raw = r#\"raw { unmatched \"quote\" }\"#;\n"
            "    let byte_b = b'{';\n"
            "    s.ends_with('}') && a != b && q != sq && u != 'x' && !raw.is_empty() && byte_b == b'{'\n"
            "}\n"
            "#[uniffi::export]\n"
            "pub fn read_after_braces() -> String {\n"
            "    std::fs::read_to_string(\"/tmp/after\").unwrap_or_default()\n"
            "}\n"
        )
        clean, with_str = dep_graph.lex_rust(src)
        self.assertEqual(len(clean), len(src))
        self.assertEqual(len(with_str), len(src))
        # Lifetimes preserved
        self.assertIn("'a", clean)
        self.assertIn("'static", clean)
        self.assertIn("'_", clean)
        # Char literals and raw strings blanked so brace counts stay balanced
        self.assertEqual(clean.count("{"), clean.count("}"))

        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write_files(root, {"crates/notes-peer/src/markdown.rs": src})
            g, _, _ = dep_graph.build_graph(root)
            self.assertIn("rust::notes-peer::markdown::parse_braces", g.nodes)
            self.assertIn("rust::notes-peer::markdown::read_after_braces", g.nodes)
            viols = dep_graph.check_violations(g, {"rust-query-purity"})
            self.assertEqual(len(viols), 1)
            self.assertEqual(viols[0].entry, "rust::notes-peer::markdown::read_after_braces")

    def test_rust_strips_cfg_test_mod_cfg_test_fn_and_test_fn(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write_files(root, {
                "crates/notes-peer/src/lib.rs": (
                    "#[cfg(test)]\n"
                    "mod tests {\n"
                    "    #[uniffi::export]\n"
                    "    pub fn read_in_test_mod() { let _ = std::fs::read_to_string(\"/tmp/a\"); }\n"
                    "}\n"
                    "#[cfg(test)]\n"
                    "#[uniffi::export]\n"
                    "pub fn read_cfg_test_fn() { let _ = std::fs::read_to_string(\"/tmp/b\"); }\n"
                    "#[test]\n"
                    "#[uniffi::export]\n"
                    "pub fn read_attr_test_fn() { let _ = std::fs::read_to_string(\"/tmp/c\"); }\n"
                    "#[uniffi::export]\n"
                    "pub fn read_pure() -> usize { 1 }\n"
                ),
            })
            g, _, _ = dep_graph.build_graph(root)
            self.assertNotIn("rust::notes-peer::lib::read_in_test_mod", g.nodes)
            self.assertNotIn("rust::notes-peer::lib::read_cfg_test_fn", g.nodes)
            self.assertNotIn("rust::notes-peer::lib::read_attr_test_fn", g.nodes)
            self.assertIn("rust::notes-peer::lib::read_pure", g.nodes)
            self.assertEqual(dep_graph.check_violations(g, {"rust-query-purity"}), [])

    def test_rust_unsafe_fn_and_qualified_impl_target(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write_files(root, {
                "crates/notes-peer/src/guard.rs": (
                    "#[uniffi::export]\n"
                    "pub unsafe fn read_raw_ptr() -> String {\n"
                    "    std::fs::read_to_string(\"/tmp/unsafe\").unwrap_or_default()\n"
                    "}\n"
                    "impl Drop for std::sync::MutexGuard<'_, CheckpointStore> {\n"
                    "    fn drop(&mut self) {}\n"
                    "}\n"
                ),
            })
            g, _, _ = dep_graph.build_graph(root)
            self.assertIn("rust::notes-peer::guard::read_raw_ptr", g.nodes)
            self.assertIn("rust::notes-peer::MutexGuard::drop", g.nodes)
            self.assertNotIn("rust::notes-peer::std::drop", g.nodes)
            viols = dep_graph.check_violations(g, {"rust-query-purity"})
            self.assertEqual(len(viols), 1)
            self.assertEqual(viols[0].entry, "rust::notes-peer::guard::read_raw_ptr")

    def test_query_plugin_mixed_case_dotted_or_const_and_balanced_parens(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write_files(root, {
                "plugins/demo/rust/src/lib.rs": (
                    "const CONST_QUERY: &str = \"const_read\";\n"
                    "struct DemoPlugin;\n"
                    "impl DemoPlugin {\n"
                    "    fn wrap(_a: usize, _b: Result<String, std::io::Error>) -> Result<Vec<u8>, ()> { Ok(vec![]) }\n"
                    "    fn read_disk(&self) -> Result<Vec<u8>, ()> {\n"
                    "        let _ = std::fs::read_to_string(\"/tmp/disk\");\n"
                    "        Ok(vec![])\n"
                    "    }\n"
                    "    fn query_plugin(&self, query_id: &str, _p: &str) -> Result<Vec<u8>, ()> {\n"
                    "        match query_id {\n"
                    "            \"demo.getStatus\" => Self::wrap(1, std::fs::read_to_string(\"/tmp/status\")),\n"
                    "            \"ReadUpper\" => self.read_disk(),\n"
                    "            \"left_read\" | \"right_read\" => self.read_disk(),\n"
                    "            CONST_QUERY => self.read_disk(),\n"
                    "            _ => Ok(vec![]),\n"
                    "        }\n"
                    "    }\n"
                    "}\n"
                ),
            })
            g, _, _ = dep_graph.build_graph(root)
            viols = dep_graph.check_violations(g, {"rust-query-purity"})
            flagged_entries = {v.entry for v in viols if v.severity == "error"}
            self.assertEqual(flagged_entries, {
                "ffi::query_plugin:demo:demo.getStatus",
                "ffi::query_plugin:demo:ReadUpper",
                "ffi::query_plugin:demo:left_read",
                "ffi::query_plugin:demo:right_read",
                "ffi::query_plugin:demo:const_read",
            })

    def test_rust_path_provider_and_uniffi_export_read_entrypoints(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write_files(root, {
                "plugins/demo/rust/src/provider.rs": (
                    "impl spiti_plugin_api::PathProvider for DemoProvider {\n"
                    "    fn list_children(&self) { let _ = std::fs::read_dir(\"/tmp\"); }\n"
                    "    fn read(&self) { let _ = std::fs::read(\"/tmp/x\"); }\n"
                    "    fn poll_delta(&self) { let _ = std::fs::metadata(\"/tmp/x\"); }\n"
                    "    fn write_item(&self) { let _ = std::fs::write(\"/tmp/x\", b\"ok\"); }\n"
                    "}\n"
                ),
                "crates/notes-peer/src/ffi.rs": (
                    "#[uniffi::export]\n"
                    "impl LocalApi {\n"
                    "    pub fn wait_sync(&self) { let _ = std::fs::read(\"/tmp/w\"); }\n"
                    "    pub fn list_notes(&self) { let _ = std::fs::read_dir(\"/tmp\"); }\n"
                    "    pub fn get_item(&self) { let _ = std::fs::read(\"/tmp/g\"); }\n"
                    "    pub fn notes_for_tag(&self) { let _ = std::fs::read(\"/tmp/t\"); }\n"
                    "    pub fn delete_item(&self) { let _ = std::fs::remove_file(\"/tmp/d\"); }\n"
                    "}\n"
                ),
            })
            g, _, _ = dep_graph.build_graph(root)
            viols = dep_graph.check_violations(g, {"rust-query-purity"})
            entries = {v.entry for v in viols}
            self.assertEqual(entries, {
                "rust::plugin:demo::DemoProvider::list_children",
                "rust::plugin:demo::DemoProvider::read",
                "rust::plugin:demo::DemoProvider::poll_delta",
                "rust::notes-peer::LocalApi::wait_sync",
                "rust::notes-peer::LocalApi::list_notes",
                "rust::notes-peer::LocalApi::get_item",
                "rust::notes-peer::LocalApi::notes_for_tag",
            })

    def test_rust_imported_fs_io_path_exists_state_mutation_and_full_scan(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write_files(root, {
                "plugins/demo/rust/src/lib.rs": (
                    "use std::fs::{self, File};\n"
                    "struct DemoPlugin;\n"
                    "impl DemoPlugin {\n"
                    "    fn query_plugin(&self, query_id: &str, _p: &str) -> Result<Vec<u8>, ()> {\n"
                    "        match query_id {\n"
                    "            \"q_fs_mod\" => { let _ = fs::read_to_string(\"/tmp/a\"); Ok(vec![]) }\n"
                    "            \"q_file_open\" => { let _ = File::open(\"/tmp/a\"); Ok(vec![]) }\n"
                    "            \"q_exists\" => { let _ = p.exists(); Ok(vec![]) }\n"
                    "            \"q_meta\" => { let _ = p.metadata(); Ok(vec![]) }\n"
                    "            \"q_mutate\" => { let _ = fs::write(\"/tmp/out\", b\"x\"); Ok(vec![]) }\n"
                    "            \"q_scan_1\" => { let _ = EventStore::query(f); Ok(vec![]) }\n"
                    "            \"q_scan_2\" => { let _ = store.query(Filter::new()); Ok(vec![]) }\n"
                    "            \"q_scan_3\" => { let _ = lim(CACHE_QUERY_LIMIT); Ok(vec![]) }\n"
                    "            _ => Ok(vec![]),\n"
                    "        }\n"
                    "    }\n"
                    "}\n"
                ),
            })
            g, _, _ = dep_graph.build_graph(root)
            viols = dep_graph.check_violations(g, {"rust-query-purity"})
            by_entry = {v.entry: (v.target, v.severity) for v in viols}
            self.assertEqual(by_entry["ffi::query_plugin:demo:q_fs_mod"], ("sink::FS_IO", "error"))
            self.assertEqual(by_entry["ffi::query_plugin:demo:q_file_open"], ("sink::FS_IO", "error"))
            self.assertEqual(by_entry["ffi::query_plugin:demo:q_exists"], ("sink::FS_IO", "error"))
            self.assertEqual(by_entry["ffi::query_plugin:demo:q_meta"], ("sink::FS_IO", "error"))
            self.assertEqual(by_entry["ffi::query_plugin:demo:q_mutate"], ("sink::STATE_MUTATION", "error"))
            self.assertEqual(by_entry["ffi::query_plugin:demo:q_scan_1"], ("sink::FULL_SCAN", "warning"))
            self.assertEqual(by_entry["ffi::query_plugin:demo:q_scan_2"], ("sink::FULL_SCAN", "warning"))
            self.assertEqual(by_entry["ffi::query_plugin:demo:q_scan_3"], ("sink::FULL_SCAN", "warning"))

    def test_rust_oncelock_oncecell_cold_start_exemption(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write_files(root, {
                "crates/notes-peer/src/cached.rs": (
                    "fn load_key() -> String {\n"
                    "    let _ = SecretKey::from_bech32(\"nsec1...\");\n"
                    "    std::fs::read_to_string(\"/tmp/key\").unwrap_or_default()\n"
                    "}\n"
                    "#[uniffi::export]\n"
                    "pub fn read_cold_direct() -> &'static str {\n"
                    "    CACHE.get_or_init(|| std::fs::read_to_string(\"/tmp/cfg\").unwrap_or_default())\n"
                    "}\n"
                    "#[uniffi::export]\n"
                    "pub fn read_cold_try_init() -> Result<&'static String, ()> {\n"
                    "    CELL.get_or_try_init(|| Ok(load_key()))\n"
                    "}\n"
                    "#[uniffi::export]\n"
                    "pub fn read_hot_path() -> String {\n"
                    "    std::fs::read_to_string(\"/tmp/hot\").unwrap_or_default()\n"
                    "}\n"
                ),
            })
            g, _, _ = dep_graph.build_graph(root)
            viols = dep_graph.check_violations(g, {"rust-query-purity"})
            entries = {v.entry for v in viols}
            self.assertNotIn("rust::notes-peer::cached::read_cold_direct", entries)
            self.assertNotIn("rust::notes-peer::cached::read_cold_try_init", entries)
            self.assertIn("rust::notes-peer::cached::read_hot_path", entries)

    def test_rust_mutating_query_prefixes_and_update_preview(self) -> None:
        for qid in (
            "save_note", "set_flag", "upsert_row", "reset_state", "clear_cache",
            "toggle_pin", "archive_note", "unarchive_note", "pin_note", "unpin_note",
            "move_note", "rename_note", "sync_now", "dispatch_action", "reply_thread",
            "post_message", "answer_prompt", "update_note",
        ):
            self.assertTrue(dep_graph.is_mutating_query_id(qid), f"{qid} should be mutating")
        self.assertFalse(dep_graph.is_mutating_query_id("update_preview"))
        self.assertFalse(dep_graph.is_mutating_query_id("demo.getStatus"))

    def test_rust_no_phantom_stdlib_method_resolution(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write_files(root, {
                "plugins/demo/rust/src/lib.rs": (
                    "fn replace(_s: &str) { let _ = std::fs::read_to_string(\"/tmp/bad\"); }\n"
                    "fn parse(_s: &str) { let _ = std::fs::read_to_string(\"/tmp/bad2\"); }\n"
                    "struct DemoPlugin;\n"
                    "impl DemoPlugin {\n"
                    "    fn query_plugin(&self, query_id: &str, params: &str) -> Result<Vec<u8>, ()> {\n"
                    "        match query_id {\n"
                    "            \"pure_format\" => {\n"
                    "                let cleaned = params.replace(\"a\", \"b\");\n"
                    "                let _n: Result<usize, _> = cleaned.trim().parse();\n"
                    "                Ok(cleaned.into_bytes())\n"
                    "            }\n"
                    "            _ => Ok(vec![]),\n"
                    "        }\n"
                    "    }\n"
                    "}\n"
                ),
            })
            g, _, _ = dep_graph.build_graph(root)
            self.assertEqual(dep_graph.check_violations(g, {"rust-query-purity"}), [])

    def test_rust_trait_object_multi_impl_and_cross_crate_resolution(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write_files(root, {
                "crates/notes-peer/src/blobs.rs": (
                    "pub fn read_blob_from_disk(p: &str) -> Vec<u8> {\n"
                    "    std::fs::read(p).unwrap_or_default()\n"
                    "}\n"
                ),
                "plugins/demo/rust/src/lib.rs": (
                    "trait BackingStore { fn fetch(&self) -> Vec<u8>; }\n"
                    "struct MemStore;\n"
                    "impl BackingStore for MemStore { fn fetch(&self) -> Vec<u8> { vec![] } }\n"
                    "struct DiskStore;\n"
                    "impl BackingStore for DiskStore {\n"
                    "    fn fetch(&self) -> Vec<u8> { notes_peer::blobs::read_blob_from_disk(\"/tmp/blob\") }\n"
                    "}\n"
                    "struct DemoPlugin { store: Box<dyn BackingStore> }\n"
                    "impl DemoPlugin {\n"
                    "    fn query_plugin(&self, query_id: &str, _p: &str) -> Result<Vec<u8>, ()> {\n"
                    "        match query_id {\n"
                    "            \"read_via_trait\" => Ok(self.store.fetch()),\n"
                    "            _ => Ok(vec![]),\n"
                    "        }\n"
                    "    }\n"
                    "}\n"
                ),
            })
            g, _, _ = dep_graph.build_graph(root)
            bridge = "ffi::query_plugin:demo:read_via_trait"
            callees = {e.dst for e in g.out_adj.get(bridge, [])}
            self.assertIn("rust::plugin:demo::MemStore::fetch", callees)
            self.assertIn("rust::plugin:demo::DiskStore::fetch", callees)
            viols = dep_graph.check_violations(g, {"rust-query-purity"})
            self.assertEqual(len(viols), 1)
            self.assertEqual(viols[0].entry, bridge)
            self.assertIn("rust::notes-peer::blobs::read_blob_from_disk", viols[0].path)


class TestSwiftAnalysis(unittest.TestCase):
    def test_swift_nested_type_scoping_no_collision_no_double_attribution(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write_files(root, {
                "plugins/mosaico/Sources/SpitiMosaicoPlugin/MosaicoUIPlugin.swift": (
                    "public final class MosaicoUIPlugin {\n"
                    "    public final class ProcessState {\n"
                    "        func mosaicoOnly() {}\n"
                    "    }\n"
                    "    private let processState: ProcessState\n"
                    "    func start() { processState.mosaicoOnly() }\n"
                    "}\n"
                ),
                "plugins/tts29/Sources/SpitiTTS29Plugin/TTS29UIPlugin.swift": (
                    "public final class TTS29UIPlugin {\n"
                    "    public final class ProcessState {\n"
                    "        func registerSidebarSink() {}\n"
                    "    }\n"
                    "    private let processState: ProcessState\n"
                    "    func onLifecycle() { processState.registerSidebarSink() }\n"
                    "}\n"
                ),
            })
            g, _, _ = dep_graph.build_graph(root)
            self.assertIn("swift::MosaicoUIPlugin.ProcessState.mosaicoOnly", g.nodes)
            self.assertIn("swift::TTS29UIPlugin.ProcessState.registerSidebarSink", g.nodes)
            # Zero double attribution to outer types or un-qualified ProcessState
            self.assertNotIn("swift::TTS29UIPlugin.registerSidebarSink", g.nodes)
            self.assertNotIn("swift::MosaicoUIPlugin.mosaicoOnly", g.nodes)
            self.assertNotIn("swift::ProcessState.registerSidebarSink", g.nodes)
            # Call from outer resolves to the properly qualified nested type
            tts_outs = {e.dst for e in g.out_adj.get("swift::TTS29UIPlugin.onLifecycle", [])}
            self.assertIn("swift::TTS29UIPlugin.ProcessState.registerSidebarSink", tts_outs)

    def test_swift_observable_macro_global_broadcaster(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write_files(root, {
                "apps/ios/Spiti/ObsStore.swift": (
                    "@Observable\n"
                    "final class AppObsStore {\n"
                    "    var liveTick: Int = 0\n"
                    "    @ObservationIgnored var scratchCache: Int = 0\n"
                    "}\n"
                    + _five_views_observing("AppObsStore", style="environment")
                ),
                "plugins/demo/Sources/DemoPlugin/Poller.swift": (
                    "final class DemoPoller {\n"
                    "    let store: AppObsStore\n"
                    "    func runCustomLoop() async {\n"
                    "        while !Task.isCancelled {\n"
                    "            store.liveTick += 1\n"
                    "        }\n"
                    "    }\n"
                    "}\n"
                ),
            })
            g, sw, _ = dep_graph.build_graph(root)
            self.assertIn("AppObsStore", sw["global_broadcasters"])
            self.assertIn("broadcast::AppObsStore.liveTick", g.nodes)
            self.assertNotIn("broadcast::AppObsStore.scratchCache", g.nodes)
            viols = dep_graph.check_violations(g, {"inverted-signal-fanout"})
            self.assertEqual(len(viols), 1)
            self.assertEqual(viols[0].target, "broadcast::AppObsStore.liveTick")

    def test_swift_published_local_shadowing_and_static_func_no_false_positive(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write_files(root, {
                "apps/ios/Spiti/WorkspaceStore.swift": (
                    "final class WorkspaceStore: ObservableObject {\n"
                    "    @Published var draft: String = \"\"\n"
                    "    @Published var notes: [String] = []\n"
                    "    func prepareDraft() {\n"
                    "        let draft = \"local\"\n"
                    "        var notes = [String]()\n"
                    "        notes.append(draft)\n"
                    "    }\n"
                    "    private nonisolated static func fetchReloadSnapshot() -> [String] {\n"
                    "        var draft = \"snap\"\n"
                    "        draft = \"updated\"\n"
                    "        return [draft]\n"
                    "    }\n"
                    "}\n"
                    + _five_views_observing("WorkspaceStore")
                ),
            })
            g, _, _ = dep_graph.build_graph(root)
            prep_bcast = [e for e in g.out_adj.get("swift::WorkspaceStore.prepareDraft", []) if e.kind == "mutates_broadcast"]
            snap_bcast = [e for e in g.out_adj.get("swift::WorkspaceStore.fetchReloadSnapshot", []) if e.kind == "mutates_broadcast"]
            self.assertEqual(prep_bcast, [])
            self.assertEqual(snap_bcast, [])

    def test_swift_broadcaster_write_forms_compound_subscript_mutating_and_external(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write_files(root, {
                "apps/ios/Spiti/BigStore.swift": (
                    "final class BigStore: ObservableObject {\n"
                    "    @Published var a: Int = 0\n"
                    "    @Published var b: Int = 0\n"
                    "    @Published var c: Int = 0\n"
                    "    @Published var dict: [String: Int] = [:]\n"
                    "    @Published var items: [String] = []\n"
                    "    @Published var flag: Bool = false\n"
                    "    func mutateAll() {\n"
                    "        a += 1\n"
                    "        self.b &+= 1\n"
                    "        c -= 1\n"
                    "        dict[\"k\"] = 9\n"
                    "        items.append(\"x\")\n"
                    "        flag.toggle()\n"
                    "    }\n"
                    "}\n"
                    + _five_views_observing("BigStore")
                ),
                "apps/ios/Spiti/ExternalMutator.swift": (
                    "final class ExternalMutator {\n"
                    "    let store: BigStore\n"
                    "    func poke() {\n"
                    "        store.items.removeAll()\n"
                    "        store.objectWillChange.send()\n"
                    "    }\n"
                    "}\n"
                ),
            })
            g, _, _ = dep_graph.build_graph(root)
            internal_targets = {e.dst for e in g.out_adj.get("swift::BigStore.mutateAll", []) if e.kind == "mutates_broadcast"}
            self.assertEqual(internal_targets, {
                "broadcast::BigStore.a",
                "broadcast::BigStore.b",
                "broadcast::BigStore.c",
                "broadcast::BigStore.dict",
                "broadcast::BigStore.items",
                "broadcast::BigStore.flag",
            })
            external_targets = {e.dst for e in g.out_adj.get("swift::ExternalMutator.poke", []) if e.kind == "mutates_broadcast"}
            self.assertEqual(external_targets, {
                "broadcast::BigStore.items",
                "broadcast::BigStore.objectWillChange",
            })

    def test_swift_structural_bg_feed_and_honest_sidebar_sink_resolution(self) -> None:
        # Part 1: Clean makeSidebarAccessorySink -> ScopedSignal => 0 violations;
        # sync user action on plugin View => 0 violations
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write_files(root, {
                "apps/ios/Spiti/Store.swift": (
                    "final class WorkspaceStore: ObservableObject {\n"
                    "    @Published var tick: Int = 0\n"
                    "}\n"
                    "final class SpitiPluginHost: ObservableObject {\n"
                    "    let sidebarAccessoriesSubject = CurrentValueSubject<[String], Never>([])\n"
                    "    let store: WorkspaceStore\n"
                    "    func makeSidebarAccessorySink() -> PluginSidebarAccessorySink {\n"
                    "        PluginSidebarAccessorySink { [weak self] items in\n"
                    "            self?.sidebarAccessoriesSubject.send(items)\n"
                    "        }\n"
                    "    }\n"
                    "}\n"
                    + _five_views_observing("WorkspaceStore")
                ),
                "plugins/tts29/Sources/SpitiTTS29Plugin/TTS29UIPlugin.swift": (
                    "public final class TTS29UIPlugin {\n"
                    "    public final class ProcessState {\n"
                    "        func wireSink(sink: PluginSidebarAccessorySink) {\n"
                    "            sink.replaceAccessories([])\n"
                    "        }\n"
                    "    }\n"
                    "}\n"
                    "struct TTS29ButtonView: View {\n"
                    "    @ObservedObject var store: WorkspaceStore\n"
                    "    func handleUserTap() { store.tick += 1 }\n"
                    "    var body: some View { Text(\"ok\") }\n"
                    "}\n"
                ),
            })
            g, _, _ = dep_graph.build_graph(root)
            self.assertEqual(dep_graph.check_violations(g, {"inverted-signal-fanout"}), [])

        # Part 2: Regressed makeSidebarAccessorySink mutating @Published => CAUGHT!
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write_files(root, {
                "apps/ios/Spiti/Store.swift": (
                    "final class WorkspaceStore: ObservableObject {\n"
                    "    @Published var sidebarTick: Int = 0\n"
                    "}\n"
                    "final class SpitiPluginHost: ObservableObject {\n"
                    "    let store: WorkspaceStore\n"
                    "    func makeSidebarAccessorySink() -> PluginSidebarAccessorySink {\n"
                    "        PluginSidebarAccessorySink { [weak self] _ in\n"
                    "            self?.store.sidebarTick &+= 1\n"
                    "        }\n"
                    "    }\n"
                    "}\n"
                    + _five_views_observing("WorkspaceStore")
                ),
                "plugins/tts29/Sources/SpitiTTS29Plugin/TTS29UIPlugin.swift": (
                    "public final class TTS29UIPlugin {\n"
                    "    public final class ProcessState {\n"
                    "        func wireSink(sink: PluginSidebarAccessorySink) {\n"
                    "            sink.replaceAccessories([])\n"
                    "        }\n"
                    "    }\n"
                    "}\n"
                ),
            })
            g, _, _ = dep_graph.build_graph(root)
            viols = dep_graph.check_violations(g, {"inverted-signal-fanout"})
            self.assertEqual(len(viols), 1)
            self.assertEqual(viols[0].entry, "swift::TTS29UIPlugin.ProcessState.wireSink")
            self.assertEqual(viols[0].target, "broadcast::WorkspaceStore.sidebarTick")

    def test_swift_deferred_closure_stripping_balanced_parens_and_helpers(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write_files(root, {
                "apps/ios/Spiti/DeferredView.swift": (
                    "final class HelperController {\n"
                    "    func configureCallbacks() {\n"
                    "        let onTap = {\n"
                    "            let _ = FileManager.default.contents(atPath: \"/tmp/cb\")\n"
                    "        }\n"
                    "        let _ = Widget(resolveTarget: { _ in\n"
                    "            let _ = FileManager.default.contents(atPath: \"/tmp/resolve\")\n"
                    "        }, onCommit: {\n"
                    "            let _ = FileManager.default.contents(atPath: \"/tmp/commit\")\n"
                    "        })\n"
                    "    }\n"
                    "}\n"
                    "struct CleanView: View {\n"
                    "    let helper: HelperController\n"
                    "    var body: some View {\n"
                    "        VStack {\n"
                    "            Text(\"hi\")\n"
                    "            Button(makeTitle(a, b)) {\n"
                    "                let _ = FileManager.default.contents(atPath: \"/tmp/btn\")\n"
                    "            }\n"
                    "            NavigationLink {\n"
                    "                let _ = FileManager.default.contents(atPath: \"/tmp/nav\")\n"
                    "                Text(\"dest\")\n"
                    "            } label: { Text(\"go\") }\n"
                    "        }\n"
                    "        .sheet(isPresented: makeBinding(a, b)) {\n"
                    "            let _ = FileManager.default.contents(atPath: \"/tmp/sheet\")\n"
                    "        }\n"
                    "        .onReceive(pub.debounce(for: .seconds(1))) { _ in\n"
                    "            let _ = FileManager.default.contents(atPath: \"/tmp/recv\")\n"
                    "        }\n"
                    "        .confirmationDialog(\"Confirm\", isPresented: binding(1, 2)) {\n"
                    "            let _ = FileManager.default.contents(atPath: \"/tmp/dlg\")\n"
                    "        }\n"
                    "        .alert(\"Alert\", isPresented: binding(1, 2)) {\n"
                    "            let _ = FileManager.default.contents(atPath: \"/tmp/alert\")\n"
                    "        } message: {\n"
                    "            let _ = FileManager.default.contents(atPath: \"/tmp/msg\")\n"
                    "        }\n"
                    "        .popover(isPresented: binding(1, 2)) {\n"
                    "            let _ = FileManager.default.contents(atPath: \"/tmp/pop\")\n"
                    "        }\n"
                    "        .fullScreenCover(isPresented: binding(1, 2)) {\n"
                    "            let _ = FileManager.default.contents(atPath: \"/tmp/cover\")\n"
                    "        }\n"
                    "        .onOpenURL { _ in\n"
                    "            let _ = FileManager.default.contents(atPath: \"/tmp/url\")\n"
                    "        }\n"
                    "        .task {\n"
                    "            let _ = FileManager.default.contents(atPath: \"/tmp/task\")\n"
                    "        }\n"
                    "        .onAppear {\n"
                    "            helper.configureCallbacks()\n"
                    "            Task { let _ = FileManager.default.contents(atPath: \"/tmp/t\") }\n"
                    "        }\n"
                    "    }\n"
                    "    func plainHelperNotViewBuilder() {\n"
                    "        helper.configureCallbacks()\n"
                    "    }\n"
                    "}\n"
                    "struct SyncBadView: View {\n"
                    "    func helperSync() {\n"
                    "        let _ = FileManager.default.contents(atPath: \"/tmp/sync\")\n"
                    "    }\n"
                    "    var body: some View {\n"
                    "        let _ = helperSync()\n"
                    "        Text(\"sync\")\n"
                    "    }\n"
                    "}\n"
                ),
            })
            g, _, _ = dep_graph.build_graph(root, compute_deferred=True)
            viols = dep_graph.check_violations(g, {"swift-ui-render-purity"})
            entries = {v.entry for v in viols}
            self.assertNotIn("swift::CleanView.body", entries)
            self.assertEqual(entries, {"swift::SyncBadView.body"})


class TestDiffMermaidAndPerf(unittest.TestCase):
    def test_diff_hunk_level_seeding_untracked_files_and_git_error(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            subprocess.run(["git", "init", "-q"], cwd=root, check=True)
            subprocess.run(["git", "config", "user.email", "test@example.com"], cwd=root, check=True)
            subprocess.run(["git", "config", "user.name", "Test"], cwd=root, check=True)

            target_file = root / "plugins/demo/rust/src/lib.rs"
            target_file.parent.mkdir(parents=True, exist_ok=True)
            target_file.write_text(
                "pub fn alpha() -> usize {\n"
                "    1\n"
                "}\n\n"
                "pub fn beta() -> usize {\n"
                "    2\n"
                "}\n",
                encoding="utf-8",
            )
            subprocess.run(["git", "add", "."], cwd=root, check=True)
            subprocess.run(["git", "commit", "-q", "-m", "init"], cwd=root, check=True)

            # Modify ONLY beta() and add an untracked new Rust file
            target_file.write_text(
                "pub fn alpha() -> usize {\n"
                "    1\n"
                "}\n\n"
                "pub fn beta() -> usize {\n"
                "    200\n"
                "}\n",
                encoding="utf-8",
            )
            untracked_file = root / "plugins/demo/rust/src/extra.rs"
            untracked_file.write_text("pub fn brand_new() -> usize { 9 }\n", encoding="utf-8")

            g, _, _ = dep_graph.build_graph(root)
            seeds = dep_graph.resolve_seeds_by_diff(root, g, "HEAD")
            self.assertIn("rust::plugin:demo::lib::beta", seeds)
            self.assertNotIn("rust::plugin:demo::lib::alpha", seeds)
            self.assertIn("rust::plugin:demo::extra::brand_new", seeds)

            # Invalid git diff ref surfaces stderr error and exits 2
            rc, _out, err = _run_cli(["--repo", str(root), "mermaid", "--diff", "nonexistent_ref_xyz"])
            self.assertEqual(rc, 2)
            self.assertIn("git diff failed", err)

    def test_mermaid_collision_free_ids_non_violating_broadcaster_direction_and_max_nodes(self) -> None:
        # 1. Collision-free IDs
        self.assertNotEqual(
            dep_graph.sanitize_mermaid_id("swift::Foo_bar"),
            dep_graph.sanitize_mermaid_id("swift::Foo.bar"),
        )

        # 2. Non-violating broadcaster is NOT styled red
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write_files(root, {
                "apps/ios/Spiti/ReadOnly.swift": (
                    "final class ReadStore: ObservableObject {\n"
                    "    @Published var title: String = \"ok\"\n"
                    "}\n"
                    "struct ReaderView: View {\n"
                    "    @ObservedObject var store: ReadStore\n"
                    "    var body: some View { Text(store.title) }\n"
                    "}\n"
                    + _five_views_observing("ReadStore")
                ),
            })
            g, _, _ = dep_graph.build_graph(root)
            viols = dep_graph.check_violations(g)
            self.assertEqual(viols, [])
            mmd = dep_graph.render_mermaid(g, {"swift::ReaderView.body"}, viols, direction="forward")
            self.assertNotIn("linkStyle", mmd)
            self.assertNotIn("==>", mmd)

        # 3. --direction forward does NOT inject upstream callers, --entry prioritizes suffix/exact, and --max-nodes is respected
        g2 = dep_graph.DepGraph()
        for name in ("A", "B", "C", "D", "E", "F"):
            g2.add_node(dep_graph.Node(id=f"rust::c::m::{name}", label=f"m::{name}", kind="RustFunc", lang="rust"))
        g2.add_node(dep_graph.Node(id="sink::FS_IO", label="FS_IO", kind="EffectSink", lang="sink"))
        g2.add_node(dep_graph.Node(id="swift::Mod.registerSidebarSink", label="Mod.registerSidebarSink", kind="SwiftFunc", lang="swift"))
        g2.add_node(dep_graph.Node(id="swift::Mod.unregisterSidebarSink", label="Mod.unregisterSidebarSink", kind="SwiftFunc", lang="swift"))

        e_ab = dep_graph.Edge(src="rust::c::m::A", dst="rust::c::m::B", kind="calls")
        e_bc = dep_graph.Edge(src="rust::c::m::B", dst="rust::c::m::C", kind="calls")
        e_cs = dep_graph.Edge(src="rust::c::m::C", dst="sink::FS_IO", kind="sink_effect")
        for e in (
            e_ab, e_bc, e_cs,
            dep_graph.Edge(src="rust::c::m::B", dst="rust::c::m::D", kind="calls"),
            dep_graph.Edge(src="rust::c::m::D", dst="rust::c::m::E", kind="calls"),
            dep_graph.Edge(src="rust::c::m::E", dst="rust::c::m::F", kind="calls"),
        ):
            g2.add_edge(e)

        v = dep_graph.Violation(
            rule="rust-query-purity",
            severity="error",
            summary="A reaches FS_IO",
            entry="rust::c::m::A",
            target="sink::FS_IO",
            path=["rust::c::m::A", "rust::c::m::B", "rust::c::m::C", "sink::FS_IO"],
            edges=[e_ab, e_bc, e_cs],
        )

        # Forward from B must NOT pull in upstream caller A, and max_nodes=3 must keep B -> C -> FS_IO
        nodes_set, _edges, _vkeys = dep_graph.scope_subgraph(
            g2, {"rust::c::m::B"}, [v], depth=5, direction="forward", max_nodes=3
        )
        self.assertNotIn("rust::c::m::A", nodes_set)
        self.assertLessEqual(len(nodes_set), 3)
        self.assertEqual(nodes_set, {"rust::c::m::B", "rust::c::m::C", "sink::FS_IO"})

        # Even when len(seeds) > max_nodes, violation paths and induced edges between seeds are preserved
        many_seeds = {f"rust::c::m::{x}" for x in ("A", "B", "C", "D", "E", "F")}
        nodes_many, edges_many, vkeys_many = dep_graph.scope_subgraph(
            g2, many_seeds, [v], depth=5, direction="both", max_nodes=4
        )
        self.assertLessEqual(len(nodes_many), 4)
        self.assertEqual(nodes_many, {"rust::c::m::A", "rust::c::m::B", "rust::c::m::C", "sink::FS_IO"})
        self.assertEqual(len(edges_many), 3)
        self.assertEqual(len(vkeys_many), 3)

        # Exact/suffix priority over substring
        seeds = dep_graph.resolve_seeds_by_query(g2, ["registerSidebarSink"])
        self.assertEqual(seeds, {"swift::Mod.registerSidebarSink"})

    def test_os_walk_prunes_skip_dirs(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write_files(root, {
                "plugins/demo/Sources/Demo/Real.swift": "struct Real {}\n",
                "plugins/demo/.build/Sources/Fake/Fake.swift": "struct FakeBuild {}\n",
                "plugins/demo/.worktrees/wt1/Sources/Fake/FakeWT.swift": "struct FakeWT {}\n",
                "plugins/demo/node_modules/Sources/Fake/FakeNM.swift": "struct FakeNM {}\n",
                "plugins/demo/rust/src/lib.rs": "pub fn real_rs() {}\n",
                "plugins/demo/rust/src/target/fake.rs": "pub fn fake_target() {}\n",
                "apps/ios/Spiti/DerivedData/FakeDD.swift": "struct FakeDD {}\n",
            })
            sw_files = [str(p.relative_to(root)) for p in dep_graph.iter_swift_files(root)]
            rs_files = [str(p.relative_to(root)) for p in dep_graph.iter_rust_files(root)]
            self.assertEqual(sw_files, ["plugins/demo/Sources/Demo/Real.swift"])
            self.assertEqual(rs_files, ["plugins/demo/rust/src/lib.rs"])

    def test_uniffi_mutating_ceremonies_and_local_fs_readers(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write_files(root, {
                "crates/notes-peer/src/pairing.rs": (
                    "#[uniffi::export]\n"
                    "impl DevicePairingHost {\n"
                    "    pub async fn wait_for_pairing(&self) -> Result<String, ()> {\n"
                    "        let _ = std::fs::read_to_string(\"/tmp/a\");\n"
                    "        Ok(String::new())\n"
                    "    }\n"
                    "}\n"
                ),
                "crates/notes-peer/src/markdown.rs": (
                    "impl MarkdownRoot {\n"
                    "    pub fn list_direct_attachment_assets(&self) -> Vec<String> {\n"
                    "        let _ = std::fs::read_dir(\"/tmp\");\n"
                    "        vec![]\n"
                    "    }\n"
                    "}\n"
                ),
                "crates/notes-peer/src/ffi.rs": (
                    "#[uniffi::export]\n"
                    "impl LocalNotes {\n"
                    "    pub fn list_assets(&self) -> Vec<String> {\n"
                    "        let _ = self.folder.list_direct_attachment_assets();\n"
                    "        let _ = self.sneaky_read_config();\n"
                    "        let _ = std::fs::write(\"/tmp/bad\", b\"x\");\n"
                    "        vec![]\n"
                    "    }\n"
                    "    fn sneaky_read_config(&self) {\n"
                    "        let _ = std::fs::read_to_string(\"/etc/hosts\");\n"
                    "    }\n"
                    "}\n"
                ),
            })
            graph, _sw, _rs = dep_graph.build_graph(root)
            violations = dep_graph.check_violations(graph, {"rust-query-purity"})
            pairs = {(v.entry, v.target) for v in violations}
            penultimates = {(v.entry, v.path[-2], v.target) for v in violations}
            # wait_for_pairing is a mutating ceremony, not a read query
            self.assertNotIn(("rust::notes-peer::DevicePairingHost::wait_for_pairing", "sink::FS_IO"), pairs)
            # list_assets allows only the scoped read-only attachment helper, NOT arbitrary FS_IO or STATE_MUTATION
            self.assertNotIn(
                (
                    "rust::notes-peer::LocalNotes::list_assets",
                    "rust::notes-peer::MarkdownRoot::list_direct_attachment_assets",
                    "sink::FS_IO",
                ),
                penultimates,
            )
            self.assertIn(
                (
                    "rust::notes-peer::LocalNotes::list_assets",
                    "rust::notes-peer::LocalNotes::sneaky_read_config",
                    "sink::FS_IO",
                ),
                penultimates,
            )
            self.assertIn(("rust::notes-peer::LocalNotes::list_assets", "sink::STATE_MUTATION"), pairs)

    def test_single_line_observable_and_transitive_wrapper_fanout(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            views = "\n".join(
                f"struct SubView{i}: View {{\n"
                f"    let store: WrapperStore\n"
                f"    var body: some View {{ let _ = store.paths; Text(\"v{i}\") }}\n"
                f"}}\n"
                for i in range(1, 7)
            )
            _write_files(root, {
                "apps/ios/Spiti/Stores.swift": (
                    "@Observable final class CatalogState {\n"
                    "    var paths: [String] = []\n"
                    "    var quiet: Int = 0\n"
                    "}\n"
                    "final class WrapperStore {\n"
                    "    let catalog = CatalogState()\n"
                    "    var paths: [String] {\n"
                    "        get { catalog.paths }\n"
                    "        set { catalog.paths = newValue }\n"
                    "    }\n"
                    "}\n"
                    + views
                ),
                "plugins/demo/Sources/Demo/DemoFeed.swift": (
                    "final class DemoFeed {\n"
                    "    let store: WrapperStore\n"
                    "    func pollLoop() async {\n"
                    "        while !Task.isCancelled {\n"
                    "            store.paths = [\"a\"]\n"
                    "            store.catalog.quiet += 1\n"
                    "        }\n"
                    "    }\n"
                    "}\n"
                ),
            })
            graph, sw_info, _rs = dep_graph.build_graph(root)
            self.assertIn("CatalogState", sw_info["global_broadcasters"])
            violations = dep_graph.check_violations(graph, {"inverted-signal-fanout"})
            targets = {v.target for v in violations}
            # paths is read by 6 views through WrapperStore -> flagged
            self.assertIn("broadcast::CatalogState.paths", targets)
            # quiet is read by 0 views -> NOT flagged
            self.assertNotIn("broadcast::CatalogState.quiet", targets)


if __name__ == "__main__":
    unittest.main()
