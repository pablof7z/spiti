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
        daemon_flags = ["--state-dir", state, "--socket", socket]
        group = run([local_cli, "group", "create", "Search fixture", "--display-name", "CLI fixture", *daemon_flags]).stdout.strip()
        with subprocess.Popen([local_cli, "daemon", *daemon_flags],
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
    patches = {
        f"/{prefix}/movers": note(
            "# Movers\n\n- [ ] Call moving company #option1\n- [x] Already booked #option1\n"
            "- [ ] Excluded task #option1 #option3\n",
            **{"Assigned to": f"[@Alice](household-member:{alice})"},
        ),
        f"/{prefix}/utilities": note(
            "# Utilities\n\n- [ ] Transfer electricity #option2\n", due=str(upcoming),
        ),
        f"/{prefix}/overdue": note(
            "# Overdue\n\n- [ ] Past due #option2\n", due=str(today - dt.timedelta(days=1)),
        ),
        f"/{prefix}/later": note(
            "# Later\n\n- [ ] Outside window #option2\n", due=str(today + dt.timedelta(days=12)),
        ),
        f"/{prefix}/bob": note(
            "# Bob\n\n- [ ] Bob's task #option1\n",
            **{"Assigned to": f"[@Bob](household-member:{bob})"},
        ),
        "/projects/move-other/outside": note("# Outside\n\n- [ ] Wrong path #option1\n"),
        "/contacts/plumber": note("# Niki Plumber\n", type="contact"),
        "/": note("# Workspace Home\n\nRoot folder readme-token overview.\n"),
        f"/{prefix}": note("# Move Overview\n\nFolder readme-token overview.\n"),
        "/views/move-overview": note(
            '# Move Overview View\n\n'
            '```spiti-view\n{"viewAs":"notes","where":["path","under","/projects/move"]}\n```\n',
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
    }
    run([cli, "apply", "-", *rpc_flags], data=json.dumps(patches))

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
        return json.loads(run([cli, "search", *args, *rpc_flags], data=query).stdout)

    bounded_result = search(["--view", "/views/bounded-depth"])
    assert bounded_result["matchingNotePaths"] == ["/depth-check/child"], bounded_result
    excluded_result = search(["--view", "-"], json.dumps(
        {"viewAs": "notes", "where": ["path", "not in", bounded]}
    ))
    excluded_paths = set(excluded_result["matchingNotePaths"])
    assert "/depth-check/child" not in excluded_paths, excluded_result
    assert "/depth-check/child/deep" in excluded_paths, excluded_result

    query = {
        "viewAs": "todos",
        "sort": "-due",
        "where": {"all": [
            ["status", "not in", ["done"]],
            ["assigned", "in", ["me", "unassigned"]],
            ["path", "under", "/" + prefix],
            {"any": [
                {"all": [
                    ["created_at", ">=", [3, "days", "ago"]],
                    ["tags", "in", ["#option1"]],
                ]},
                {"all": [
                    ["tags", "in", ["#option2"]],
                    ["due", ">=", [0, "days", "in the future"]],
                    ["due", "<=", [11, "days", "in the future"]],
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

    cutoff = {"viewAs": "todos", "where": ["due", "<=", [11, "days", "in the future"]]}
    before_cutoff = search(["--view", "-", "--time-zone", zone], json.dumps(cutoff))
    assert {page["path"] for page in before_cutoff["todoGroups"]} == {
        f"/{prefix}/overdue", f"/{prefix}/utilities"
    }, before_cutoff

    for invalid, message in [
        (view, "Unknown query field 'filter'"),
        ({"viewAs": "todos", "wher": {"all": []}}, "Unknown query field"),
        ({"where": ["due", "=", "next7Days"]}, "Expected a date"),
        ({"where": ["due", ">=", [7, "days", "forwards"]]}, "for a relative date"),
        ({"where": ["due", ">=", [7, "fortnights", "ago"]]}, "for a relative date"),
        ({"where": ["tags", "contains", "option1"]}, "Operator contains does not apply"),
        ({"where": ["path", "in", {"paths": ["/depth-check"], "maxDepth": 0}]}, "positive maxDepth"),
        ({"where": ["assigned", "in", []]}, "Expected a non-empty list"),
    ]:
        rejected = run([cli, "search", "--view", "-", *rpc_flags], data=json.dumps(invalid), check=False)
        assert rejected.returncode != 0 and not rejected.stdout and message in rejected.stderr, (invalid, rejected)

    contacts = search(["--view", "-", "--text", "Niki"], json.dumps(
        {"id": "contacts", "title": "Contacts", "viewAs": "contacts"}
    ))
    assert [entry["path"] for entry in contacts["entries"]] == ["/contacts/plumber"], contacts

    matching_calendar = search(["--view", "-", "--text", "Utilities", "--time-zone", zone],
                               json.dumps({"id": "calendar", "title": "Calendar", "viewAs": "calendar"}))
    assert matching_calendar["calendarItems"][0]["startMs"] == int(
        dt.datetime.combine(upcoming, dt.time(), ZoneInfo(zone)).timestamp() * 1000
    ), matching_calendar
    assert search(["--text", "unmatchable fixture string"])["matchingCount"] == 0
    readme_hits = search(["--text", "readme-token"])
    assert readme_hits["matchingNotePaths"] == ["/", f"/{prefix}"], readme_hits
    assert sorted(entry["path"] for entry in readme_hits["entries"]) == ["/", f"/{prefix}"], readme_hits
    assert "readme.md" not in json.dumps(readme_hits).lower(), readme_hits
    folder_view_hits = search(["--view", "/views/move-overview"])
    assert f"/{prefix}" in folder_view_hits["matchingNotePaths"], folder_view_hits
    assert "readme.md" not in json.dumps(folder_view_hits).lower(), folder_view_hits
    wrong_group = run([cli, "search", "--text", "Utilities", "--socket", socket,
                       "--group", "95f1e05a-c2ec-4d4e-9df5-6d3b8f5a25e5"], check=False)
    assert wrong_group.returncode != 0 and not wrong_group.stdout, wrong_group
    print("Spiti search passed nested rules, member and time zone overrides, contacts, empty results, and group isolation")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("spiti", type=lambda p: Path(p).resolve())
    parser.add_argument("engine", type=lambda p: Path(p).resolve())
    options = parser.parse_args()
    exercise(options.spiti, options.engine)
