#!/usr/bin/env python3
"""Exercise the CLI and Swift evaluator together, using only disposable note data."""

import argparse
import json
import os
from pathlib import Path
import shlex
import subprocess
import tempfile
import time


def verify(cli: Path, engine: Path, root: Path) -> None:
    env = {key: value for key, value in os.environ.items() if not key.startswith("SPITI_")}
    socket_path = root / "peer.sock"
    config_path = root / "daemon.json"
    config_path.write_text('{"hooks_enabled":false}\n')
    env.update(
        SPITI_STATE_DIR=str(root / "state"),
        SPITI_DAEMON_CONFIG=str(config_path),
        SPITI_PEER_SOCKET=str(socket_path),
        SPITI_APP_SOCKET=str(root / "unused-app.sock"),
        SPITI_SEARCH_ENGINE=str(engine),
    )

    def spiti(*args, body=None, in_group=True, evaluator=engine, expect_error=None):
        command = [str(cli), *args]
        if in_group:
            command.extend(("-g", "query-probe"))
        run = subprocess.run(
            command,
            env={**env, "SPITI_SEARCH_ENGINE": str(evaluator)},
            input=body,
            text=True,
            capture_output=True,
            timeout=20,
        )
        if expect_error:
            assert run.returncode != 0 and expect_error in run.stderr, (args, run)
        else:
            assert run.returncode == 0, (args, run.stderr, run.stdout)
        return run.stdout.rstrip()

    spiti("group", "create", "query-probe", "--display-name", "Probe", in_group=False)
    log = root / "daemon.log"
    with log.open("w") as output:
        daemon = subprocess.Popen([str(cli), "headless"], env=env, stdout=output, stderr=output)
    try:
        until = time.monotonic() + 10
        while not socket_path.is_socket():
            assert daemon.poll() is None and time.monotonic() < until, log.read_text()
            time.sleep(0.05)
        spiti("edit", "/original", "--content-file", "-", "--prop", "created_by=Spoof", body="# Original\n", expect_error="computed and cannot be set")
        spiti("edit", "/original", "--content-file", "-", body="# Original\n")
        original = json.loads(spiti("read", "--json", "/original"))
        original_body = spiti("read", "/original")
        creator = json.loads(spiti("prop", "get", "/original", "created_by"))
        assert creator["properties"][0]["value"] == "Probe"
        assert original["created_by"] == creator["properties"][0]["value"]
        created = json.loads(spiti("prop", "get", "/original", "created_at"))
        assert created["properties"][0]["value"].endswith("Z")

        spiti("edit", "/archive", "--content-file", "-", "--prop-json", "archived=true", body="# Archive\n")
        spiti("edit", "/archive/child", "--content-file", "-", body="# Child\n")
        base = '``` spiti-view\n{"viewAs":"notes","where":["path","under","../original"],"sort":{"by":"-createdAt","limit":1}}\n```\n'
        inherited = '```spiti-view\n{"extends":"archive/base"}\n```\n'
        spiti("edit", "/archive/base", "--content-file", "-", "--prop", "type=view", body=base)
        spiti("edit", "/archive/derived", "--content-file", "-", "--prop", "type=view", body=inherited)

        assert spiti("ls") == "/original"
        assert spiti("ls", "/archive") == ""
        assert spiti("read", "/archive/child") == "# Child"
        assert spiti("read", "--created-by", "me", "--sort=-createdAt", "--limit", "1") == original_body
        assert spiti("ls", "--view", "/archive/derived") == "/original"
        spiti("search", "--view", "-", body='{"archived":"include"}', expect_error="Unknown View option")
        spiti("edit", "/archive/only", "--content-file", "-", "--prop", "type=view",
              body='```spiti-view\n{"archived":"only"}\n```\n')
        spiti("ls", "--view", "/archive/only", expect_error="unsupported archived mode")

        spiti("edit", "/tasks", "--content-file", "-", body="# Tasks\n\n- [ ] [Child](archive/child.md)\n")
        todos = json.loads(spiti("search", "--view", "-", body='{"viewAs":"todos"}'))
        assert todos["todoGroups"][0]["items"][0].get("linkTarget") is None

        spiti("edit", "/archive/broken", "--content-file", "-", "--prop", "type=view", body="```spiti-view\n{\n```\n")
        spiti("ls", "--view", "/archive/broken", expect_error="evaluator failed")
        spiti("read", "--created-by", "Nobody", expect_error="no notes match")

        # Change the workspace after the CLI captures the snapshot, before the actual evaluator runs.
        swap = root / "swap-and-evaluate"
        command = shlex.quote(str(cli))
        swap.write_text(
            "#!/bin/sh\nset -eu\n"
            f"cat > {shlex.quote(str(root / 'snapshot.json'))}\n"
            f"{command} mv /original /renamed -g query-probe >/dev/null\n"
            f"{command} edit /original --content-file - -g query-probe >/dev/null <<'MARKDOWN'\n"
            "# Replacement\nMARKDOWN\n"
            f"exec {shlex.quote(str(engine))} < {shlex.quote(str(root / 'snapshot.json'))}\n"
        )
        swap.chmod(0o700)
        selected = json.loads(spiti(
            "read", "--json", "--where", '["path","under","/original"]', evaluator=swap,
        ))
        replacement = json.loads(spiti("read", "--json", "/original"))
        assert "note_id" not in selected
        assert selected["title"] != replacement["title"]
        assert selected["title"] == original["title"]
        assert selected["content"] == original["content"]

        spiti("edit", "/views/base", "--content-file", "-", "--prop", "type=view",
              body='```spiti-view\n{"where":["type","=","view"]}\n```\n')
        spiti("edit", "/views/derived", "--content-file", "-", "--prop", "type=view",
              body='```spiti-view\n{"extends":"./base","sort":"-createdAt","limit":1}\n```\n')
        spiti("edit", "/views/visible", "--content-file", "-", "--prop", "type=view",
              body='```spiti-view\n{}\n```\n')
        assert spiti("ls", "--view", "/views/derived") == "/views/visible"
        assert set(spiti("ls").splitlines()) == set(spiti("ls", "--sort=title").splitlines())

        spiti("edit", "/archive.md", "--content-file", "-", body="# Active second suffix\n")
        spiti("edit", "/collision-host", "--content-file", "-", body="# Host\n\n- [Literal](archive.md)\n")
        exact = json.loads(spiti("read", "--json", "/collision-host"))
        selected = json.loads(spiti("read", "--json", "--where", '["path","=","/collision-host"]'))
        assert selected["content"] == exact["content"], (selected, exact)
        assert "Active second suffix" not in json.dumps(selected), selected
        spiti("edit", "/Straße", "--content-file", "-", body="# Street\n")
        assert spiti("ls", "/STRASSE", "--limit", "1") == spiti("ls", "/STRASSE") == "/Straße"
        query = '{"sort":"-createdAt","limit":1}'
        assert len(spiti("ls", "--query", "-", body=query).splitlines()) == 1
        spiti("ls", "--query", "-", body='{"extends":"/missing"}', expect_error="cannot extend")
        spiti("edit", "/plus-checklist", "--content-file", "-", body="# Todo\n\n+ [ ] Item\n")
        plus = json.loads(spiti("search", "--view", "-", body='{"viewAs":"notes","where":["type","=","todo"]}'))
        assert "/plus-checklist" in plus["matchingNotePaths"], plus
        spiti("edit", "/offline", "--content-file", "-", body="---\npresence: quiet\n---\n# Offline\n")
        offline = json.loads(spiti("search", "--view", "-", body='{"where":["presence","empty"]}'))
        assert "/offline" in offline["matchingNotePaths"], offline

    finally:
        if daemon.poll() is None:
            daemon.terminate()
            try:
                daemon.wait(timeout=5)
            except subprocess.TimeoutExpired:
                daemon.kill()
                daemon.wait(timeout=5)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("spiti", type=Path)
    parser.add_argument("search_engine", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="spiti-query-", dir="/tmp") as directory:
        verify(args.spiti.resolve(strict=True), args.search_engine.resolve(strict=True), Path(directory))
    print("Spiti note query verification passed.")


if __name__ == "__main__":
    main()
