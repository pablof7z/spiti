import importlib.util
import json
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch


MODULE_PATH = Path(__file__).with_name("mosaico-presence-bridge.py")
SPEC = importlib.util.spec_from_file_location("mosaico_presence_bridge", MODULE_PATH)
BRIDGE = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
SPEC.loader.exec_module(BRIDGE)


class FetchAgentNoteMapTests(unittest.TestCase):
    def test_default_map_refresh_avoids_sustained_catalog_scans(self):
        self.assertGreaterEqual(BRIDGE.NOTE_MAP_REFRESH_SECS, 60.0)
        self.assertLess(BRIDGE.NOTE_MAP_RETRY_SECS, BRIDGE.LEASE_TTL_SECS)

    def test_queries_only_working_handles_without_reading_each_note(self):
        calls = []

        def fake_run(command, **kwargs):
            calls.append((command, kwargs))
            query = json.loads(kwargs["input"])
            rules = query["where"]["all"]
            handle_rule = next(
                rule for rule in rules
                if rule[0] == "property:mosaico-agent"
            )
            self.assertIn(["property:status", "=", "in-progress"], rules)
            handle = handle_rule[2]
            paths = {
                "spiti-perf": ["/projects/spiti/work/performance"],
                "system-perf": ["/projects/infrastructure/work/system"],
            }[handle]
            return type("Result", (), {
                "returncode": 0,
                "stdout": json.dumps({"matchingNotePaths": paths}),
            })()

        with patch.object(BRIDGE.subprocess, "run", side_effect=fake_run):
            result, succeeded = BRIDGE.fetch_agent_note_map(
                "personal",
                {"spiti-perf", "system-perf"},
            )

        self.assertTrue(succeeded)
        self.assertEqual(result, {
            "spiti-perf": ["/projects/spiti/work/performance"],
            "system-perf": ["/projects/infrastructure/work/system"],
        })
        self.assertEqual(len(calls), 2)
        self.assertTrue(all(call[0][:3] == ["spiti", "search", "--view"] for call in calls))
        self.assertFalse(any(call[0][1] == "read" for call in calls))

    def test_retains_cached_paths_when_one_handle_query_fails(self):
        failure = type("Result", (), {"returncode": 1, "stdout": ""})()
        with patch.object(BRIDGE.subprocess, "run", return_value=failure):
            result, succeeded = BRIDGE.fetch_agent_note_map(
                "personal",
                {"spiti-perf"},
                cached={"spiti-perf": ["/projects/spiti/work/performance"]},
            )

        self.assertFalse(succeeded)
        self.assertEqual(result, {
            "spiti-perf": ["/projects/spiti/work/performance"],
        })

    def test_search_timeout_retains_cache_and_requests_retry(self):
        with patch.object(
            BRIDGE.subprocess,
            "run",
            side_effect=subprocess.TimeoutExpired(["spiti", "search"], 15),
        ):
            result, succeeded = BRIDGE.fetch_agent_note_map(
                "personal",
                {"spiti-perf"},
                cached={"spiti-perf": ["/projects/spiti/work/performance"]},
            )

        self.assertFalse(succeeded)
        self.assertEqual(result["spiti-perf"], ["/projects/spiti/work/performance"])
        self.assertFalse(BRIDGE.map_refresh_due(4.9, {"spiti-perf"}, {"spiti-perf"}, 0, 0, True))
        self.assertTrue(BRIDGE.map_refresh_due(5.0, {"spiti-perf"}, {"spiti-perf"}, 0, 0, True))

    def test_mosaico_poll_timeout_is_not_an_empty_working_set(self):
        with patch.object(
            BRIDGE.subprocess,
            "run",
            side_effect=subprocess.TimeoutExpired(["mosaico", "session"], 10),
        ):
            self.assertIsNone(BRIDGE.fetch_working_sessions())


if __name__ == "__main__":
    unittest.main()
