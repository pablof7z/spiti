use std::process::{Command, Output};

fn spiti(args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_spiti"))
        .args(args)
        .env_remove("CLICOLOR_FORCE")
        .env_remove("NO_COLOR")
        .env_remove("SPITI_GROUP")
        .env_remove("SPITI_PEER_SOCKET")
        .env_remove("SPITI_STATE_DIR")
        .env_remove("SPITI_DAEMON_CONFIG")
        .output()
        .expect("run spiti binary")
}

fn stdout_str(out: &Output) -> String {
    String::from_utf8(out.stdout.clone()).expect("stdout utf-8")
}

fn stderr_str(out: &Output) -> String {
    String::from_utf8(out.stderr.clone()).expect("stderr utf-8")
}

#[test]
fn root_help_is_grouped_complete_and_progressive() {
    let long_out = spiti(&["--help"]);
    assert_eq!(long_out.status.code(), Some(0));
    assert!(stderr_str(&long_out).is_empty());
    let long_text = stdout_str(&long_out);

    for heading in [
        "Notes:",
        "Groups & Devices:",
        "Daemon & Hooks:",
        "Shell:",
        "Global Options:",
        "Examples:",
    ] {
        assert!(
            long_text.contains(heading),
            "missing heading {heading:?} in --help:\n{long_text}"
        );
    }
    assert!(
        !long_text.contains("\nCommands:\n"),
        "root --help should not duplicate grouped subcommands in a flat Commands section:\n{long_text}"
    );

    for subcommand in [
        "list",
        "read",
        "edit",
        "mv",
        "properties",
        "search",
        "groups",
        "group",
        "join",
        "pair",
        "leave",
        "daemon",
        "hooks",
        "completions",
    ] {
        assert!(
            long_text.contains(subcommand),
            "missing subcommand {subcommand:?} in --help:\n{long_text}"
        );
    }

    for env_var in [
        "SPITI_GROUP",
        "SPITI_PEER_SOCKET",
        "SPITI_STATE_DIR",
        "SPITI_DAEMON_CONFIG",
    ] {
        assert!(
            long_text.contains(env_var),
            "missing env var {env_var:?} in --help:\n{long_text}"
        );
    }

    let short_out = spiti(&["-h"]);
    assert_eq!(short_out.status.code(), Some(0));
    let short_text = stdout_str(&short_out);
    assert!(short_text.contains("Notes:"));
    assert!(
        !short_text.contains("Examples:"),
        "-h should stay concise and omit long Examples section:\n{short_text}"
    );
    assert!(short_text.len() < long_text.len());

    let bare_out = spiti(&[]);
    assert_eq!(bare_out.status.code(), Some(0));
    assert!(stdout_str(&bare_out).contains("Notes:"));
}

#[test]
fn every_subcommand_has_dedicated_help() {
    let cases: &[(&[&str], &[&str])] = &[
        (
            &["edit", "--help"],
            &[
                "Batch Modes:",
                "Tree Edit Actions:",
                "--manifest",
                "--content-file",
                "--replace",
                "accept-md-extension",
                "skip-read-check",
            ],
        ),
        (
            &["hooks", "test", "--help"],
            &[
                "note.created",
                "note.updated",
                "note.saved",
                "note.deleted",
                "--dry-run",
                "ignore-hook-filter",
            ],
        ),
        (
            &["properties", "--help"],
            &["list", "get", "create", "update", "delete"],
        ),
        (
            &["properties", "create", "--help"],
            &["--value", "--value-json", "--base-sha256"],
        ),
        (
            &["search", "--help"],
            &["--view", "--text", "--as-member", "--time-zone", "viewAs"],
        ),
        (&["pair", "--help"], &["Add a Device", "--name"]),
        (
            &["mv", "--help"],
            &["--add-to", "--remove-from", "--dry-run", "--force"],
        ),
        (
            &["group", "create", "--help"],
            &["--display-name", "<NAME>"],
        ),
        (&["group", "invite", "--help"], &["--name", "<GROUP>"]),
        (&["help", "read"], &["--depth", "--json"]),
    ];

    for (args, expected) in cases {
        let out = spiti(args);
        assert_eq!(
            out.status.code(),
            Some(0),
            "expected exit 0 for {args:?}, stderr: {}",
            stderr_str(&out)
        );
        let text = stdout_str(&out);
        for needle in *expected {
            assert!(
                text.contains(needle),
                "expected {needle:?} in output of {args:?}:\n{text}"
            );
        }
    }
}

#[test]
fn version_flag_succeeds() {
    let out = spiti(&["--version"]);
    assert_eq!(out.status.code(), Some(0));
    assert_eq!(stdout_str(&out).trim(), "spiti 0.1.0");
}

#[test]
fn help_and_force_help_respect_color_and_pipe_detection() {
    let piped = spiti(&["--help"]);
    assert_eq!(piped.status.code(), Some(0));
    assert!(
        !stdout_str(&piped).contains('\x1b'),
        "piped --help must not emit ANSI escapes"
    );

    let forced = Command::new(env!("CARGO_BIN_EXE_spiti"))
        .args(["--help"])
        .env("CLICOLOR_FORCE", "1")
        .env_remove("NO_COLOR")
        .output()
        .expect("run spiti --help with CLICOLOR_FORCE");
    assert_eq!(forced.status.code(), Some(0));
    assert!(
        stdout_str(&forced).contains('\x1b'),
        "CLICOLOR_FORCE=1 --help should emit semantic ANSI styling"
    );

    let force_help_forced = Command::new(env!("CARGO_BIN_EXE_spiti"))
        .args(["--force-help"])
        .env("CLICOLOR_FORCE", "1")
        .env_remove("NO_COLOR")
        .output()
        .expect("run spiti --force-help with CLICOLOR_FORCE");
    assert_eq!(force_help_forced.status.code(), Some(0));
    assert!(stdout_str(&force_help_forced).contains('\x1b'));

    let no_color = Command::new(env!("CARGO_BIN_EXE_spiti"))
        .args(["--help"])
        .env("NO_COLOR", "1")
        .env_remove("CLICOLOR_FORCE")
        .output()
        .expect("run spiti --help with NO_COLOR");
    assert_eq!(no_color.status.code(), Some(0));
    assert!(!stdout_str(&no_color).contains('\x1b'));
}

#[test]
fn parse_errors_exit_2_with_suggestions_and_force_help_tips() {
    let typo = spiti(&["lis"]);
    assert_eq!(typo.status.code(), Some(2));
    assert!(stdout_str(&typo).is_empty());
    let typo_err = stderr_str(&typo);
    assert!(
        typo_err.contains("list"),
        "expected fuzzy suggestion for 'lis':\n{typo_err}"
    );

    let bad_flag = spiti(&["read", "/note", "--nonexistent"]);
    assert_eq!(bad_flag.status.code(), Some(2));
    assert!(stdout_str(&bad_flag).is_empty());

    let conflict = spiti(&["edit", "/note", "--check", "--uncheck"]);
    assert_eq!(conflict.status.code(), Some(2));

    let bad_prop = spiti(&["edit", "/note", "--prop", "missing-equals"]);
    assert_eq!(bad_prop.status.code(), Some(2));
    assert!(stderr_str(&bad_prop).contains("KEY=VALUE"));

    let bare_edit = spiti(&["edit", "/note"]);
    assert_eq!(bare_edit.status.code(), Some(2));

    let bare_force = spiti(&["edit", "--json", "--force"]);
    assert_eq!(bare_force.status.code(), Some(2));
    assert!(
        stderr_str(&bare_force).contains("--force-help"),
        "bare --force should point to --force-help:\n{}",
        stderr_str(&bare_force)
    );

    let invalid_force = spiti(&["edit", "--json", "--force", "not-a-real-option"]);
    assert_eq!(invalid_force.status.code(), Some(2));
    assert!(
        stderr_str(&invalid_force).contains("--force-help"),
        "invalid --force should point to --force-help:\n{}",
        stderr_str(&invalid_force)
    );
}

#[test]
fn force_help_works_globally_and_on_subcommands() {
    for args in [
        &["--force-help"][..],
        &["edit", "--force-help"][..],
        &["hooks", "test", "--force-help"][..],
        &["mv", "--force-help"][..],
    ] {
        let out = spiti(args);
        assert_eq!(
            out.status.code(),
            Some(0),
            "expected exit 0 for {args:?}, stderr: {}",
            stderr_str(&out)
        );
        let text = stdout_str(&out);
        assert!(text.contains("accept-md-extension"), "{args:?}:\n{text}");
        assert!(text.contains("skip-read-check"), "{args:?}:\n{text}");
        assert!(text.contains("ignore-hook-filter"), "{args:?}:\n{text}");
    }
}

#[test]
fn empty_env_vars_do_not_break_parsing() {
    let out = Command::new(env!("CARGO_BIN_EXE_spiti"))
        .args(["groups", "--help"])
        .env("SPITI_GROUP", "")
        .env("SPITI_PEER_SOCKET", "")
        .env("SPITI_STATE_DIR", "")
        .env("SPITI_DAEMON_CONFIG", "")
        .output()
        .expect("run with empty SPITI_* env vars");
    assert_eq!(out.status.code(), Some(0));
}

#[test]
fn shell_completions_generate_for_zsh_bash_and_fish() {
    for shell in ["zsh", "bash", "fish"] {
        let out = spiti(&["completions", shell]);
        assert_eq!(
            out.status.code(),
            Some(0),
            "completions {shell} failed: {}",
            stderr_str(&out)
        );
        assert!(stderr_str(&out).is_empty());
        let script = stdout_str(&out);
        assert!(script.contains("spiti"), "{shell} completions empty");
        assert!(
            script.contains("properties") && script.contains("skip-read-check"),
            "{shell} completions missing commands or ValueEnum values"
        );
    }
}

#[test]
fn global_options_work_after_subcommands_end_to_end() {
    let dir = tempfile::Builder::new()
        .prefix("spiti-cli-global-")
        .tempdir_in("/tmp")
        .expect("tempdir");
    let state_dir = dir.path().join("state");
    let socket = dir.path().join("spiti.sock");

    let created = Command::new(env!("CARGO_BIN_EXE_spiti"))
        .args([
            "group",
            "create",
            "CliTest",
            "--display-name",
            "Tester",
            "--state-dir",
            state_dir.to_str().unwrap(),
            "--socket",
            socket.to_str().unwrap(),
        ])
        .output()
        .expect("run group create with trailing global options");
    assert_eq!(
        created.status.code(),
        Some(0),
        "stderr: {}",
        stderr_str(&created)
    );
    let group_id = stdout_str(&created).trim().to_owned();
    assert!(!group_id.is_empty());

    let listed = Command::new(env!("CARGO_BIN_EXE_spiti"))
        .args([
            "groups",
            "--json",
            "--state-dir",
            state_dir.to_str().unwrap(),
            "--socket",
            socket.to_str().unwrap(),
        ])
        .output()
        .expect("run groups --json with trailing global options");
    assert_eq!(
        listed.status.code(),
        Some(0),
        "stderr: {}",
        stderr_str(&listed)
    );
    let parsed: serde_json::Value = serde_json::from_str(&stdout_str(&listed)).expect("valid json");
    assert_eq!(parsed["ok"], true);
    assert_eq!(parsed["groups"][0]["id"], group_id);
}
