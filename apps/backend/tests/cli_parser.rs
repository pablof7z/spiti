use std::process::{Command, Output};

const SPITI: &str = env!("CARGO_BIN_EXE_spiti");

fn run_spiti(args: &[&str], envs: &[(&str, &str)]) -> Output {
    let mut cmd = Command::new(SPITI);
    cmd.env_remove("NO_COLOR")
        .env_remove("CLICOLOR")
        .env_remove("CLICOLOR_FORCE")
        .env_remove("SPITI_GROUP")
        .env_remove("SPITI_PEER_SOCKET")
        .env_remove("SPITI_STATE_DIR")
        .env_remove("SPITI_DAEMON_CONFIG")
        .args(args);
    for (k, v) in envs {
        cmd.env(k, v);
    }
    cmd.output().expect("spawn spiti")
}

#[test]
fn root_help_is_grouped_and_hides_no_commands() {
    let out = run_spiti(&["--help"], &[]);
    assert_eq!(out.status.code(), Some(0));
    let stdout = String::from_utf8_lossy(&out.stdout);

    for heading in [
        "Notes:",
        "Groups & Devices:",
        "Daemon & Hooks:",
        "Shell:",
        "Environment:",
        "Examples:",
    ] {
        assert!(
            stdout.contains(heading),
            "missing heading {heading}:\n{stdout}"
        );
    }
    for sub in [
        "ls",
        "read",
        "edit",
        "apply",
        "mv",
        "search",
        "prop",
        "watch",
        "group",
        "device",
        "daemon",
        "hook",
        "completions",
    ] {
        assert!(stdout.contains(sub), "missing command {sub}:\n{stdout}");
    }
    assert!(
        stdout.contains("SPITI_GROUP"),
        "missing SPITI_GROUP in root help:\n{stdout}"
    );
    assert!(
        !stdout.contains("\x1b["),
        "piped help must not emit ANSI escapes"
    );
}

#[test]
fn clicolor_force_enables_ansi_and_no_color_disables_it() {
    let colored = run_spiti(&["--help"], &[("CLICOLOR_FORCE", "1")]);
    assert_eq!(colored.status.code(), Some(0));
    assert!(
        String::from_utf8_lossy(&colored.stdout).contains("\x1b["),
        "CLICOLOR_FORCE=1 should emit ANSI color codes"
    );

    let no_color = run_spiti(&["--help"], &[("NO_COLOR", "1")]);
    assert_eq!(no_color.status.code(), Some(0));
    assert!(
        !String::from_utf8_lossy(&no_color.stdout).contains("\x1b["),
        "NO_COLOR=1 must strip ANSI color codes"
    );
}

#[test]
fn empty_env_vars_do_not_break_commands() {
    for env_key in [
        "SPITI_GROUP",
        "SPITI_PEER_SOCKET",
        "SPITI_STATE_DIR",
        "SPITI_DAEMON_CONFIG",
    ] {
        let bare = run_spiti(&[], &[(env_key, "")]);
        assert_eq!(
            bare.status.code(),
            Some(0),
            "empty {env_key} broke bare spiti: {}",
            String::from_utf8_lossy(&bare.stderr)
        );
        let comp = run_spiti(&["completions", "zsh"], &[(env_key, "")]);
        assert_eq!(
            comp.status.code(),
            Some(0),
            "empty {env_key} broke completions: {}",
            String::from_utf8_lossy(&comp.stderr)
        );
    }
}

#[test]
fn flags_are_strictly_scoped_and_never_leak() {
    // `completions` rejects runtime flags.
    for bad in [
        &["completions", "zsh", "--group", "personal"][..],
        &["completions", "zsh", "--socket", "/tmp/a.sock"][..],
        &["completions", "zsh", "--config", "/tmp/c.json"][..],
        &["completions", "zsh", "--state-dir", "/tmp/s"][..],
    ] {
        let out = run_spiti(bad, &[]);
        assert_eq!(out.status.code(), Some(2), "expected exit 2 for {bad:?}");
    }

    // Bare flags without subcommand fail with exit 2 (never exit 0).
    let bare_flag = run_spiti(&["--group", "personal"], &[]);
    assert_eq!(bare_flag.status.code(), Some(2));

    // Socket-only note commands reject daemon-only flags (`--config`, `--state-dir`).
    let bad_ls = run_spiti(&["ls", "--state-dir", "/tmp/s"], &[]);
    assert_eq!(bad_ls.status.code(), Some(2));

    // `group leave` and `group list` reject `--group`.
    let bad_leave = run_spiti(&["group", "leave", "--group", "personal"], &[]);
    assert_eq!(bad_leave.status.code(), Some(2));
    let bad_list = run_spiti(&["group", "list", "--group", "personal"], &[]);
    assert_eq!(bad_list.status.code(), Some(2));

    // `daemon` rejects `--group`.
    let bad_daemon = run_spiti(&["daemon", "--group", "personal"], &[]);
    assert_eq!(bad_daemon.status.code(), Some(2));
}

#[test]
fn force_options_are_scoped_per_command() {
    let edit_help =
        String::from_utf8_lossy(&run_spiti(&["edit", "--help"], &[]).stdout).into_owned();
    assert!(edit_help.contains("accept-md-extension"), "{edit_help}");
    assert!(edit_help.contains("skip-read-check"), "{edit_help}");
    assert!(edit_help.contains("allow-broken-links"), "{edit_help}");
    assert!(!edit_help.contains("ignore-hook-filter"), "{edit_help}");

    let hook_help =
        String::from_utf8_lossy(&run_spiti(&["hook", "test", "--help"], &[]).stdout).into_owned();
    assert!(hook_help.contains("ignore-hook-filter"), "{hook_help}");
    assert!(!hook_help.contains("skip-read-check"), "{hook_help}");

    let bad_edit = run_spiti(
        &["edit", "/n", "--add", "x", "--force", "ignore-hook-filter"],
        &[],
    );
    assert_eq!(bad_edit.status.code(), Some(2));

    let bad_mv = run_spiti(&["mv", "/a", "/b", "--force", "ignore-hook-filter"], &[]);
    assert_eq!(bad_mv.status.code(), Some(2));

    // `spiti mv` does not accept list-editing flags (`--add-to` / `--remove-from`).
    let mv_add_to = run_spiti(&["mv", "/a", "/b", "--add-to", "/c"], &[]);
    assert_eq!(mv_add_to.status.code(), Some(2));
    let mv_remove_from = run_spiti(&["mv", "/a", "/b", "--remove-from", "/c"], &[]);
    assert_eq!(mv_remove_from.status.code(), Some(2));

    let bad_hook = run_spiti(
        &[
            "hook",
            "test",
            "h1",
            "--path",
            "/n",
            "--force",
            "skip-read-check",
        ],
        &[],
    );
    assert_eq!(bad_hook.status.code(), Some(2));
}

#[test]
fn edit_read_search_and_prop_validation_rules() {
    // `read --depth` requires `--json`.
    assert_eq!(
        run_spiti(&["read", "/note", "--depth", "2"], &[])
            .status
            .code(),
        Some(2)
    );

    // `edit --delete` conflicts with additive flags.
    assert_eq!(
        run_spiti(&["edit", "/note", "--delete", "--add", "x"], &[])
            .status
            .code(),
        Some(2)
    );
    assert_eq!(
        run_spiti(&["edit", "/note", "--delete", "--add-to", "/parent"], &[])
            .status
            .code(),
        Some(2)
    );

    // `edit --replace` cannot be repeated.
    assert_eq!(
        run_spiti(
            &[
                "edit",
                "/note",
                "--replace",
                "a",
                "b",
                "--replace",
                "c",
                "d"
            ],
            &[]
        )
        .status
        .code(),
        Some(2)
    );

    // `edit --unset-prop ""` / `"   "` rejected at parse time.
    assert_eq!(
        run_spiti(&["edit", "/note", "--unset-prop", "   "], &[])
            .status
            .code(),
        Some(2)
    );

    // `edit --prop-json` rejects non-scalars.
    assert_eq!(
        run_spiti(&["edit", "/note", "--prop-json", "k=[1,2]"], &[])
            .status
            .code(),
        Some(2)
    );

    // `prop set --value-json` rejects non-scalars and `--help` does not claim arrays/objects.
    assert_eq!(
        run_spiti(
            &[
                "prop",
                "set",
                "/note",
                "k",
                "--value-json",
                "{}",
                "--base-sha256",
                "0"
            ],
            &[]
        )
        .status
        .code(),
        Some(2)
    );
    let prop_set_help =
        String::from_utf8_lossy(&run_spiti(&["prop", "set", "--help"], &[]).stdout).into_owned();
    assert!(!prop_set_help.contains("array"), "{prop_set_help}");

    // `search --text "   "` rejected at parse time with exit 2.
    assert_eq!(
        run_spiti(&["search", "--text", "   "], &[]).status.code(),
        Some(2)
    );
}

#[test]
fn subcommands_have_dedicated_help_and_version_works() {
    for args in [
        &["ls", "--help"][..],
        &["read", "--help"][..],
        &["edit", "--help"][..],
        &["apply", "--help"][..],
        &["mv", "--help"][..],
        &["search", "--help"][..],
        &["prop", "--help"][..],
        &["prop", "set", "--help"][..],
        &["watch", "--help"][..],
        &["group", "--help"][..],
        &["group", "create", "--help"][..],
        &["device", "--help"][..],
        &["device", "pair", "--help"][..],
        &["device", "ls", "--help"][..],
        &["device", "rm", "--help"][..],
        &["hook", "--help"][..],
        &["hook", "test", "--help"][..],
        &["daemon", "--help"][..],
        &["completions", "--help"][..],
    ] {
        let out = run_spiti(args, &[]);
        assert_eq!(out.status.code(), Some(0), "failed for {args:?}");
    }

    let ver = run_spiti(&["--version"], &[]);
    assert_eq!(ver.status.code(), Some(0));
    assert!(String::from_utf8_lossy(&ver.stdout).starts_with("spiti "));
}

#[test]
fn watch_cli_parser_validation() {
    let help = String::from_utf8_lossy(&run_spiti(&["watch", "--help"], &[]).stdout).into_owned();
    assert!(help.contains("--timeout"), "{help}");
    assert!(help.contains("--ignore-agent-edits"), "{help}");
    assert!(help.contains("--json"), "{help}");
    assert!(help.contains("--group"), "{help}");
    assert!(help.contains("--socket"), "{help}");
    assert!(help.contains("124"), "{help}");

    // Missing required PATH fails with usage exit code 2.
    assert_eq!(run_spiti(&["watch"], &[]).status.code(), Some(2));

    // `--timeout 0` is rejected at parse time with exit code 2.
    assert_eq!(
        run_spiti(&["watch", "/projects/spiti", "--timeout", "0"], &[])
            .status
            .code(),
        Some(2)
    );

    // Daemon-only `--state-dir` is rejected on socket-only `watch`.
    assert_eq!(
        run_spiti(&["watch", "/projects/spiti", "--state-dir", "/tmp/s"], &[])
            .status
            .code(),
        Some(2)
    );

    // Invalid boolean value for `--ignore-agent-edits=...` fails with exit code 2.
    assert_eq!(
        run_spiti(
            &["watch", "/projects/spiti", "--ignore-agent-edits=maybe"],
            &[]
        )
        .status
        .code(),
        Some(2)
    );
}
