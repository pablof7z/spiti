"""Run Spiti search with the published CLI and evaluator on synthetic notes."""
import argparse
import datetime as dt
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
from zoneinfo import ZoneInfo


def run(argv, *, data=None, check=True):
    result = subprocess.run(argv, input=data, text=True, capture_output=True, timeout=30)
    if check and result.returncode:
        print(result.stdout, end="", file=sys.stderr)
        print(result.stderr, end="", file=sys.stderr)
        result.check_returncode()
    return result


def exercise(cli, engine):
    with tempfile.TemporaryDirectory(prefix="spiti-query-", dir="/tmp") as temp:
        root = Path(temp)
        local_cli = root / "spiti"
        shutil.copy2(cli, local_cli)
        shutil.copy2(engine, root / "spiti-search-engine")
        state = root / "state"
        socket = root / "peer.sock"
        config = root / "config.json"
        hook = {"command": ["/usr/bin/true"], "ignore_local": False, "ignore_agent_edits": False}
        config.write_text(json.dumps({"hooks": [
            {**hook, "id": "marked-path", "where": {"all": [
                ["path", "under", "/nest/README"], ["tags", "in", ["#marked"]],
            ]}},
            {**hook, "id": "marked-view", "view_path": "views/marked-readme.md"},
            {**hook, "id": "typed-hook", "frontmatter": {"created_by": "me", "Estimate": "5.0"}},
            {**hook, "id": "linked-todo-hook", "view_as": "todos",
             "where": ["property:priority", "=", "7"]},
        ]}), encoding="utf-8")
        daemon_flags = ["--config", config, "--state-dir", state, "--socket", socket]
        group = run([local_cli, "group", "create", "Search fixture", "--display-name", "CLI fixture", *daemon_flags]).stdout.strip()
        with subprocess.Popen([local_cli, "daemon", *daemon_flags],
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) as peer:
            try:
                deadline = time.monotonic() + 10
                while not socket.is_socket():
                    if peer.poll() is not None or time.monotonic() >= deadline:
                        raise RuntimeError("fixture peer failed to bind")
                    time.sleep(.025)
                exercise_search(local_cli, socket, group, daemon_flags)
            finally:
                peer.terminate()


def exercise_search(cli, socket, group, daemon_flags):
    rpc_flags = ["--socket", socket, "--group", group]
    alice = "57b1164d-5747-46aa-9bc5-86aa1f5a751f"
    bob = "d62821f9-0ccd-4a80-9b14-0e61ed0a76b3"
    zone = "Asia/Tokyo"
    today = dt.datetime.now(ZoneInfo(zone)).date()
    upcoming = today + dt.timedelta(days=11)
    prefix = "projects/move"
    def note(body, **properties):
        return {"content": body, "properties": properties} if properties else {"content": body}

    bounded = {"paths": ["/depth-check"], "maxDepth": 1}
    board = {
        "viewAs": "kanban",
        "sort": "title",
        "where": ["path", "under", "/board-fixture"],
        "kanbanConfig": {
            "childNotes": "grouped",
            "columns": [
                {"id": "done", "title": "Done", "color": "green", "startsFolded": True,
                 "filter": {"all": [["property:status", "=", "done"]]}},
                {"id": "doing", "title": "In progress", "color": "blue", "childPropertyKey": "phase",
                 "filter": {"all": [["property:status", "=", "in-progress"]]}},
                {"id": "other", "title": "Other", "color": "slate", "isFallback": True},
            ],
        },
    }
    readme_query = json.dumps({"viewAs": "notes", "where": ["tags", "in", ["#marked"]]})
    patches = {
        "/linked-task-owner": note("# Checklist\n\n- [ ] [Task](linked-priority.md)\n"),
        "/linked-priority": note("# Priority source\n", priority=7),
        f"/{prefix}/movers": note(
            "# Movers\n\n- [ ] Call moving company #option1\n- [x] Already booked #option1\n"
            "- [ ] Excluded task #option1 #option3\n",
            Reviewer=f"[@Alice](household-member:{alice})",
        ),
        f"/{prefix}/utilities": note(
            "# Utilities\n\n- [ ] Transfer electricity #option2\n",
            **{"Inspection day": str(upcoming), "Estimate": 5},
        ),
        f"/{prefix}/overdue": note(
            "# Overdue\n\n- [ ] Past due #option2\n",
            **{"Inspection day": str(today - dt.timedelta(days=1)), "Estimate": 3},
        ),
        f"/{prefix}/later": note(
            "# Later\n\n- [ ] Outside window #option2\n",
            **{"Inspection day": str(today + dt.timedelta(days=12))},
        ),
        f"/{prefix}/bob": note(
            "# Bob\n\n- [ ] Bob's task #option1\n",
            Reviewer=f"[@Bob](household-member:{bob})",
        ),
        "/projects/move-other/outside": note("# Outside\n\n- [ ] Wrong path #option1\n"),
        "/contacts/plumber": note("# Niki Plumber\n", type="contact"),
        "/home": note("# Workspace Home\n\nRoot folder readme-token overview.\n"),
        f"/{prefix}": note("# Move Overview\n\nFolder readme-token overview.\n"),
        "/views/move-overview": note(
            '# Move Overview View\n\n'
            '```spiti-view\n{"viewAs":"notes","where":["path","under","/projects/move"]}\n```\n',
            type="view",
        ),
        "/typed-street": note("# Street\n", type="Straße"),
        "/nest": note("# Parent\n"),
        "/nest/README": note("# Index\n\n#marked\n"),
        "/views/marked-readme": note(
            "# Marked Readme\n\n```spiti-view\n" + readme_query + "\n```\n",
            type="view",
        ),
        "/depth-check": note("# Scope"),
        "/depth-check/child": note("# Child"),
        "/depth-check/child/deep": note("# Deep"),
        "/depth-check-other/child": note("# Outside"),
        "/views/bounded-depth": note(
            "# Bounded Depth\n\n```spiti-view\n"
            + json.dumps({"viewAs": "notes", "where": ["path", "in", bounded]}) + "\n```\n",
            type="view",
        ),
        "/board-fixture/zulu": note("# Zulu", status="in-progress"),
        "/board-fixture/alpha": note("# Alpha", status="in-progress"),
        "/board-fixture/alpha/child": note("# Child", status="done", phase="review"),
        "/views/work-board": note(
            "# Work Board\n\n```spiti-view\n" + json.dumps(board) + "\n```\n",
            type="view",
        ),
    }
    run([cli, "apply", "-", *rpc_flags], data=json.dumps(patches))

    def search(args, query=None):
        return json.loads(run([cli, "search", *args, *rpc_flags], data=query).stdout)

    typed = search(["--view", "-"], json.dumps({"viewAs": "notes", "where": ["type", "=", "STRASSE"]}))
    assert typed["matchingNotePaths"] == ["/typed-street"], typed

    for view_arg in ["/views/marked-readme", "-"]:
        readme = search(["--view", view_arg], readme_query if view_arg == "-" else None)
        assert readme["matchingNotePaths"] == ["/nest/README"], (view_arg, readme)
        assert [entry["path"] for entry in readme["entries"]] == ["/nest/README"], (view_arg, readme)

    readme_board = search(["--view", "-"], json.dumps({
        **board, "where": ["tags", "in", ["#marked"]],
    }))
    readme_card_paths = [
        card["path"]
        for column in readme_board["kanbanBoard"]["columns"]
        for card in column["cards"]
    ]
    assert readme_card_paths == ["/nest/README"], readme_board

    for hook in ["marked-path", "marked-view"]:
        filtered = json.loads(run([
            cli, "hook", "test", hook, "--path", "/nest/README", "--dry-run", "--json",
            "--group", group, *daemon_flags,
        ]).stdout)
        assert filtered["matched"], filtered
        assert filtered["payload"]["path"] == "/nest/README", filtered

    for path, should_match in [("utilities", True), ("overdue", False)]:
        filtered = json.loads(run([
            cli, "hook", "test", "typed-hook", "--path", f"/{prefix}/{path}", "--dry-run", "--json",
            "--group", group, *daemon_flags,
        ]).stdout)
        assert filtered["matched"] is should_match, filtered

    linked_hook = json.loads(run([
        cli, "hook", "test", "linked-todo-hook", "--path", "/linked-task-owner", "--dry-run", "--json",
        "--group", group, *daemon_flags,
    ]).stdout)
    assert linked_hook["matched"], linked_hook

    board_result = search(["--view", "/views/work-board"])
    projection = board_result["kanbanBoard"]
    assert projection["totalVisibleCount"] == board_result["matchingCount"] == 2, projection
    done, doing, other = projection["columns"]
    assert done == {"id": "done", "title": "Done", "color": "green", "startsFolded": True,
                    "isCatchAll": False, "cards": []}, done
    assert doing["id"] == "doing" and doing["cards"] == [
        {"path": "/board-fixture/alpha", "title": "Alpha", "children": [
            {"path": "/board-fixture/alpha/child", "title": "Child", "propertyValue": "review"},
        ]},
        {"path": "/board-fixture/zulu", "title": "Zulu", "children": []},
    ], doing
    assert other["id"] == "other" and other["isCatchAll"] and not other["cards"], other
    assert board_result["matchingNotePaths"] == [
        "/board-fixture/alpha", "/board-fixture/alpha/child", "/board-fixture/zulu",
    ], board_result

    bounded_result = search(["--view", "/views/bounded-depth"])
    assert bounded_result["matchingNotePaths"] == ["/depth-check/child"], bounded_result
    assert "kanbanBoard" not in bounded_result, bounded_result
    excluded_result = search(["--view", "-"], json.dumps(
        {"viewAs": "notes", "where": ["path", "not in", bounded]}
    ))
    excluded_paths = set(excluded_result["matchingNotePaths"])
    assert "/depth-check/child" not in excluded_paths, excluded_result
    assert "/depth-check/child/deep" in excluded_paths, excluded_result

    query = {
        "viewAs": "todos",
        "sort": "-property:Inspection day",
        "where": {"all": [
            ["status", "not in", ["done"]],
            {"any": [
                ["property:Reviewer", "in", ["current_user"]],
                ["property:Reviewer", "empty"],
            ]},
            ["path", "under", "/" + prefix],
            {"any": [
                {"all": [
                    ["created_at", ">=", [3, "days", "ago"]],
                    ["tags", "in", ["#option1"]],
                ]},
                {"all": [
                    ["tags", "in", ["#option2"]],
                    ["property:Inspection day", ">=", [0, "days", "in the future"]],
                    ["property:Inspection day", "<=", [11, "days", "in the future"]],
                ]},
            ]},
            ["tags", "not in", ["#option3"]],
        ]},
    }

    for member, own in [(alice, "movers"), (bob, "bob")]:
        result = search(["--view", "-", "--as-member", member, "--time-zone", zone], json.dumps(query))
        assert result["group"], result
        assert "group_id" not in result, result
        assert result["matchingCount"] == 2, result
        assert [page["path"] for page in result["todoGroups"]] == [
            f"/{prefix}/utilities", f"/{prefix}/{own}"
        ], result
        assert len(result["todoGroups"][1]["items"]) == 1, result

    cutoff = {"viewAs": "todos", "where": ["property:Inspection day", "<=", [11, "days", "in the future"]]}
    before_cutoff = search(["--view", "-", "--time-zone", zone], json.dumps(cutoff))
    assert {page["path"] for page in before_cutoff["todoGroups"]} == {
        f"/{prefix}/overdue", f"/{prefix}/utilities"
    }, before_cutoff

    estimates = search(["--view", "-"], json.dumps(
        {"where": ["property:Estimate", ">=", "4.5"]}
    ))
    assert estimates["matchingNotePaths"] == [f"/{prefix}/utilities"], estimates

    for invalid, message in [
        ({"viewAs": "todos", "filter": {}}, "Unknown View option 'filter'"),
        ({"viewAs": "todos", "wher": {"all": []}}, "Unknown View option"),
        ({"where": ["property:Inspection day", ">=", "next7Days"]}, "Expected a date"),
        ({"where": ["property:Inspection day", ">=", [7, "days", "forwards"]]}, "for a relative date"),
        ({"where": ["property:Inspection day", ">=", [7, "fortnights", "ago"]]}, "for a relative date"),
        ({"where": ["tags", "contains", "option1"]}, "Operator contains does not apply"),
        ({"where": ["path", "in", {"paths": ["/depth-check"], "maxDepth": 0}]}, "positive maxDepth"),
        ({"where": ["property:Reviewer", "in", []]}, "Expected a non-empty list"),
    ]:
        rejected = run([cli, "search", "--view", "-", *rpc_flags], data=json.dumps(invalid), check=False)
        assert rejected.returncode != 0 and not rejected.stdout and message in rejected.stderr, (invalid, rejected)

    contacts = search(["--view", "-", "--text", "Niki"], json.dumps(
        {"title": "Contacts", "viewAs": "contacts"}
    ))
    assert [entry["path"] for entry in contacts["entries"]] == ["/contacts/plumber"], contacts

    matching_calendar = search(["--view", "-", "--text", "Utilities", "--time-zone", zone],
                               json.dumps({"title": "Calendar", "viewAs": "calendar"}))
    assert matching_calendar["calendarItems"][0]["propertyType"] == "date", matching_calendar
    assert matching_calendar["calendarItems"][0]["startMs"] == int(
        dt.datetime.combine(upcoming, dt.time(), ZoneInfo(zone)).timestamp() * 1000
    ), matching_calendar
    assert search(["--text", "unmatchable fixture string"])["matchingCount"] == 0
    readme_hits = search(["--text", "readme-token"])
    assert readme_hits["matchingNotePaths"] == ["/home", f"/{prefix}"], readme_hits
    assert sorted(entry["path"] for entry in readme_hits["entries"]) == ["/home", f"/{prefix}"], readme_hits
    assert "readme.md" not in json.dumps(readme_hits).lower(), readme_hits
    folder_view_hits = search(["--view", "/views/move-overview"])
    assert f"/{prefix}" in folder_view_hits["matchingNotePaths"], folder_view_hits
    assert "readme.md" not in json.dumps(folder_view_hits).lower(), folder_view_hits
    wrong_group = run([cli, "search", "--text", "Utilities", "--socket", socket,
                       "--group", "95f1e05a-c2ec-4d4e-9df5-6d3b8f5a25e5"], check=False)
    assert wrong_group.returncode != 0 and not wrong_group.stdout, wrong_group
    print("Spiti search passed pruned path identity, hook queries, Kanban columns and grouped cards, nested rules, member and time zone overrides, contacts, empty results, and group isolation")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("spiti", type=lambda p: Path(p).resolve())
    parser.add_argument("engine", type=lambda p: Path(p).resolve())
    options = parser.parse_args()
    exercise(options.spiti, options.engine)
