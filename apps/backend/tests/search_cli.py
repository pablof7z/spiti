"""Run Spiti search with the published CLI and evaluator on synthetic notes."""
import argparse
import datetime as dt
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
from zoneinfo import ZoneInfo


def run(argv, *, data=None, check=True):
    return subprocess.run(argv, input=data, text=True, capture_output=True,
                          check=check, timeout=30)


def rule(rule_id, field, operator, kind, value):
    return {"rule": {"_0": {
        "id": rule_id, "field": field, "op": operator, "value": {kind: {"_0": value}}
    }}}


def exercise(cli, engine):
    with tempfile.TemporaryDirectory(prefix="spiti-query-", dir="/tmp") as temp:
        root = Path(temp)
        local_cli = root / "spiti"
        shutil.copy2(cli, local_cli)
        shutil.copy2(engine, root / "spiti-search-engine")
        state = root / "state"
        socket = root / "peer.sock"
        fixture = [local_cli, "--state-dir", state, "--socket", socket]
        group = run(fixture + ["group", "create", "Search fixture", "--display-name", "CLI fixture"]).stdout.strip()
        with subprocess.Popen(fixture + ["daemon"],
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) as peer:
            try:
                deadline = time.monotonic() + 10
                while not socket.is_socket():
                    if peer.poll() is not None or time.monotonic() >= deadline:
                        raise RuntimeError("fixture peer failed to bind")
                    time.sleep(.025)
                exercise_search(local_cli, socket, group, root)
            finally:
                peer.terminate()


def exercise_search(cli, socket, group, root):
    command = [cli, "--socket", socket, "--group", group]
    alice = "57b1164d-5747-46aa-9bc5-86aa1f5a751f"
    bob = "d62821f9-0ccd-4a80-9b14-0e61ed0a76b3"
    zone = "Asia/Tokyo"
    today = dt.datetime.now(ZoneInfo(zone)).date()
    recent = today - dt.timedelta(days=3)
    upcoming = today + dt.timedelta(days=11)
    prefix = "projects/move"
    entries = {
        f"{prefix}/movers.md": (
            f'---\ncreated_at: {recent}\nAssigned to: "[@Alice](household-member:{alice})"\n---\n'
            "# Movers\n\n- [ ] Call moving company #option1\n- [x] Already booked #option1\n"
            "- [ ] Excluded task #option1 #option3\n"
        ),
        f"{prefix}/utilities.md": (
            f"---\ndue: {upcoming}\n---\n# Utilities\n\n- [ ] Transfer electricity #option2\n"
        ),
        f"{prefix}/overdue.md": (
            f"---\ndue: {today - dt.timedelta(days=1)}\n---\n# Overdue\n\n- [ ] Past due #option2\n"
        ),
        f"{prefix}/later.md": (
            f"---\ndue: {today + dt.timedelta(days=12)}\n---\n# Later\n\n- [ ] Outside window #option2\n"
        ),
        f"{prefix}/bob.md": (
            f'---\ncreated_at: {recent}\nAssigned to: "[@Bob](household-member:{bob})"\n---\n'
            "# Bob\n\n- [ ] Bob's task #option1\n"
        ),
        "projects/move-other/outside.md": f"---\ncreated_at: {recent}\n---\n# Outside\n\n- [ ] Wrong path #option1\n",
        "contacts/plumber.md": "---\ntype: contact\n---\n# Niki Plumber\n",
        "README.md": "# Workspace Home\n\nRoot folder readme-token overview.\n",
        f"{prefix}/README.md": "# Move Overview\n\nFolder readme-token overview.\n",
        "views/move-overview/README.md": (
            '---\ntype: view\n---\n# Move Overview View\n\n'
            '```spiti-view\n{"viewAs":"notes","where":["path","under","/projects/move"]}\n```\n'
        ),
    }
    manifest = root / "edits.json"
    edits = []
    for index, (path, markdown) in enumerate(entries.items()):
        source = f"draft-{index}.md"
        (root / source).write_text(markdown)
        edits.append({"path": path, "file": source})
    manifest.write_text(json.dumps({"version": 1, "edits": edits}))
    run(command + ["edit", "--manifest", manifest])

    view = {
        "id": "test", "title": "Move tasks", "viewAs": "todos",
        "sort": {"field": "due", "direction": "descending"},
        "filter": {"id": "root", "match": "all", "children": [
            rule("open", "status", "notEquals", "string", "done"),
            rule("person", "assigned", "inList", "stringList", ["current_user", "unassigned"]),
            rule("folder", "path", "startsWith", "string", "/" + prefix),
            {"group": {"_0": {"id": "relative", "match": "any", "children": [
                rule("created", "created_at", "greaterThanOrEqual", "date", {"relativeDays": {"_0": -7}}),
                rule("due", "due", "greaterThanOrEqual", "date", {"relativeDays": {"_0": 7}}),
            ]}}},
            rule("includes", "tags", "inList", "stringList", ["option1", "option2"]),
            rule("excludes", "tags", "notInList", "stringList", ["option3"]),
        ]},
    }

    def search(args, query=None):
        return json.loads(run(command + ["search", *args], data=query).stdout)

    query = {
        "viewAs": "todos",
        "sort": "-due",
        "where": {"all": [
            ["status", "not in", ["done"]],
            ["assigned", "in", ["me", "unassigned"]],
            ["path", "under", "/" + prefix],
            {"any": [
                ["created_at", ">=", [3, "days", "ago"]],
                {"all": [
                    ["due", ">=", [0, "days", "in the future"]],
                    ["due", "<=", [11, "days", "in the future"]],
                ]},
            ]},
            ["tags", "in", ["#option1", "#option2"]],
            ["tags", "not in", ["#option3"]],
        ]},
    }

    for member, own in [(alice, "movers"), (bob, "bob")]:
        result = search(["--view", "-", "--as-member", member, "--time-zone", zone], json.dumps(query))
        assert result["group_id"] == group, result
        assert result["matchingCount"] == 2, result
        assert [page["path"] for page in result["todoGroups"]] == [
            f"{prefix}/utilities.md", f"{prefix}/{own}.md"
        ], result
        assert len(result["todoGroups"][1]["items"]) == 1, result

    cutoff = {"viewAs": "todos", "where": ["due", "<=", [11, "days", "in the future"]]}
    before_cutoff = search(["--view", "-", "--time-zone", zone], json.dumps(cutoff))
    assert {page["path"] for page in before_cutoff["todoGroups"]} == {
        f"{prefix}/overdue.md", f"{prefix}/utilities.md"
    }, before_cutoff

    for invalid, message in [
        (view, "Unknown query field 'filter'"),
        ({"viewAs": "todos", "wher": {"all": []}}, "Unknown query field"),
        ({"where": ["due", "=", "next7Days"]}, "Expected a date"),
        ({"where": ["due", ">=", [7, "days", "forwards"]]}, "Expected a relative date direction"),
        ({"where": ["due", ">=", [7, "months", "ago"]]}, "for a relative date"),
        ({"where": ["tags", "contains", "option1"]}, "Operator contains does not apply"),
        ({"where": ["assigned", "in", []]}, "Expected a non-empty list"),
    ]:
        rejected = run(command + ["search", "--view", "-"], data=json.dumps(invalid), check=False)
        assert rejected.returncode != 0 and not rejected.stdout and message in rejected.stderr, rejected

    contacts = search(["--view", "-", "--text", "Niki"], json.dumps(
        {"id": "contacts", "title": "Contacts", "viewAs": "contacts"}
    ))
    assert [entry["path"] for entry in contacts["entries"]] == ["contacts/plumber.md"], contacts

    matching_calendar = search(["--view", "-", "--text", "Utilities", "--time-zone", zone],
                               json.dumps({"id": "calendar", "title": "Calendar", "viewAs": "calendar"}))
    assert matching_calendar["calendarItems"][0]["startMs"] == int(
        dt.datetime.combine(upcoming, dt.time(), ZoneInfo(zone)).timestamp() * 1000
    ), matching_calendar
    assert search(["--text", "unmatchable fixture string"])["matchingCount"] == 0
    readme_hits = search(["--text", "readme-token"])
    assert readme_hits["matchingNotePaths"] == ["/", prefix], readme_hits
    assert sorted(entry["path"] for entry in readme_hits["entries"]) == ["/", prefix], readme_hits
    assert "readme.md" not in json.dumps(readme_hits).lower(), readme_hits
    folder_view_hits = search(["--view", "views/move-overview"])
    assert prefix in folder_view_hits["matchingNotePaths"], folder_view_hits
    assert "readme.md" not in json.dumps(folder_view_hits).lower(), folder_view_hits
    wrong_group = run([cli, "--socket", socket, "--group", "95f1e05a-c2ec-4d4e-9df5-6d3b8f5a25e5",
                       "search", "--text", "Utilities"], check=False)
    assert wrong_group.returncode != 0 and not wrong_group.stdout, wrong_group
    print("Spiti search passed nested rules, member and time zone overrides, contacts, empty results, and group isolation")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("spiti", type=lambda p: Path(p).resolve())
    parser.add_argument("engine", type=lambda p: Path(p).resolve())
    options = parser.parse_args()
    exercise(options.spiti, options.engine)
