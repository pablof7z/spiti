use std::{env, ffi::OsString, fmt::Write as _, path::PathBuf};

use anyhow::Result;
use clap::{
    ArgAction, ArgGroup, Args, Command as ClapCommand, CommandFactory, FromArgMatches, Parser,
    Subcommand, ValueEnum,
    builder::{
        StyledStr,
        styling::{AnsiColor, Effects, Styles},
    },
    error::ErrorKind,
};
use clap_complete::Shell;
use serde_json::Value;
use spiti_host::{
    config::{HookEvent, ResolvedConfig},
    force::ForceOption,
};

const ROOT_GROUP_NOTES: usize = 1;
const ROOT_GROUP_GROUPS: usize = 2;
const ROOT_GROUP_DAEMON: usize = 3;
const ROOT_GROUP_SHELL: usize = 4;

const ROOT_GROUPS: &[(usize, &str)] = &[
    (ROOT_GROUP_NOTES, "Notes"),
    (ROOT_GROUP_GROUPS, "Groups & Devices"),
    (ROOT_GROUP_DAEMON, "Daemon & Hooks"),
    (ROOT_GROUP_SHELL, "Shell"),
];

pub(crate) fn cli_styles() -> Styles {
    Styles::styled()
        .header(AnsiColor::Green.on_default() | Effects::BOLD)
        .usage(AnsiColor::Green.on_default() | Effects::BOLD)
        .literal(AnsiColor::Cyan.on_default() | Effects::BOLD)
        .placeholder(AnsiColor::Cyan.on_default())
        .valid(AnsiColor::Green.on_default() | Effects::BOLD)
        .invalid(AnsiColor::Yellow.on_default() | Effects::BOLD)
        .error(AnsiColor::Red.on_default() | Effects::BOLD)
}

#[derive(Debug, Parser)]
#[command(
    name = "spiti",
    version,
    about = "Spiti+ notes, sync daemon, and group management CLI",
    long_about = "Spiti+ notes, sync daemon, and group management CLI.\n\nRead, edit, search, and organize synced Spiti+ notes, manage household groups and linked devices, and operate the background sync daemon.",
    styles = cli_styles(),
    propagate_version = false,
    disable_help_subcommand = true,
    infer_long_args = false,
    after_help = "Run 'spiti --help' for examples, or 'spiti <command> --help' for command options.",
    after_long_help = root_after_long_help(),
)]
pub(crate) struct Cli {
    #[command(subcommand)]
    pub(crate) command: Option<Command>,
}

/// Workspace selector scoped strictly to workspace-aware commands.
#[derive(Debug, Clone, Args, Default)]
pub(crate) struct GroupArgs {
    /// Target workspace name or slug [env: SPITI_WORKSPACE, SPITI_GROUP]
    #[arg(
        short = 'w',
        long = "workspace",
        visible_short_alias = 'g',
        visible_alias = "group",
        value_name = "WORKSPACE"
    )]
    pub(crate) group: Option<String>,
}

impl GroupArgs {
    /// Returns the workspace selector explicitly passed on the command line (`-w`/`-g`),
    /// ignoring ambient environment variables.
    pub(crate) fn explicit_flag(&self) -> Option<String> {
        self.group
            .as_deref()
            .map(str::trim)
            .filter(|v| !v.is_empty())
            .map(str::to_owned)
    }

    /// Returns the workspace selector from ambient environment (`SPITI_WORKSPACE` or `SPITI_GROUP`).
    pub(crate) fn env_selector(&self) -> Option<String> {
        env::var("SPITI_WORKSPACE")
            .ok()
            .map(|v| v.trim().to_owned())
            .filter(|v| !v.is_empty())
            .or_else(|| {
                env::var("SPITI_GROUP")
                    .ok()
                    .map(|v| v.trim().to_owned())
                    .filter(|v| !v.is_empty())
            })
    }

    pub(crate) fn resolved(&self) -> Option<String> {
        self.explicit_flag().or_else(|| self.env_selector())
    }
}

/// Socket override scoped strictly to daemon RPC commands.
#[derive(Debug, Clone, Args, Default)]
pub(crate) struct SocketArgs {
    /// Unix socket path for daemon RPC [env: SPITI_PEER_SOCKET] [default: ~/.spiti/daemon/spiti.sock]
    #[arg(long = "socket", value_name = "PATH")]
    pub(crate) socket: Option<PathBuf>,
}

impl SocketArgs {
    pub(crate) fn resolve_socket_path(&self) -> Result<PathBuf> {
        if let Some(p) = self.socket.as_deref().filter(|p| !p.as_os_str().is_empty()) {
            spiti_host::config::expand_tilde(&p.to_string_lossy())
        } else if let Some(env_sock) = env::var_os("SPITI_PEER_SOCKET").filter(|v| !v.is_empty()) {
            spiti_host::config::expand_tilde(&env_sock.to_string_lossy())
        } else {
            Ok(ResolvedConfig::load(None, None, None)?.socket_path)
        }
    }
}

/// Daemon/local-state overrides scoped strictly to daemon, group, device, and hook commands.
#[derive(Debug, Clone, Args, Default)]
pub(crate) struct DaemonArgs {
    /// Daemon config file path [env: SPITI_DAEMON_CONFIG] [default: ~/.spiti/daemon/config.json]
    #[arg(long = "config", value_name = "PATH")]
    pub(crate) config: Option<PathBuf>,

    /// Directory for synced groups and daemon state [env: SPITI_STATE_DIR] [default: ~/spiti]
    #[arg(long = "state-dir", value_name = "PATH")]
    pub(crate) state_dir: Option<PathBuf>,

    /// Unix socket path for daemon RPC [env: SPITI_PEER_SOCKET] [default: ~/.spiti/daemon/spiti.sock]
    #[arg(long = "socket", value_name = "PATH")]
    pub(crate) socket: Option<PathBuf>,
}

impl DaemonArgs {
    pub(crate) fn load_config(&self) -> Result<ResolvedConfig> {
        ResolvedConfig::load(
            self.config.as_deref().filter(|p| !p.as_os_str().is_empty()),
            self.state_dir
                .as_deref()
                .filter(|p| !p.as_os_str().is_empty()),
            self.socket.as_deref().filter(|p| !p.as_os_str().is_empty()),
        )
    }
}

/// Scoped safety overrides for `edit` and `apply`.
#[derive(Clone, Copy, Debug, Eq, PartialEq, ValueEnum)]
#[value(rename_all = "kebab-case")]
pub(crate) enum EditForce {
    /// Allow creating a note whose logical path ends in `.md`
    AcceptMdExtension,
    /// Allow whole-note overwrite or delete without a prior `spiti read` in this session
    SkipReadCheck,
    /// Allow writing internal links whose targets do not exist in the workspace
    AllowBrokenLinks,
}

impl From<EditForce> for ForceOption {
    fn from(value: EditForce) -> Self {
        match value {
            EditForce::AcceptMdExtension => Self::AcceptMdExtension,
            EditForce::SkipReadCheck => Self::SkipReadCheck,
            EditForce::AllowBrokenLinks => Self::AllowBrokenLinks,
        }
    }
}

/// Scoped safety overrides for `mv`.
#[derive(Clone, Copy, Debug, Eq, PartialEq, ValueEnum)]
#[value(rename_all = "kebab-case")]
pub(crate) enum MoveForce {
    /// Allow moving to a logical path ending in `.md`
    AcceptMdExtension,
    /// Allow moving without a prior `spiti read` in this session
    SkipReadCheck,
}

impl From<MoveForce> for ForceOption {
    fn from(value: MoveForce) -> Self {
        match value {
            MoveForce::AcceptMdExtension => Self::AcceptMdExtension,
            MoveForce::SkipReadCheck => Self::SkipReadCheck,
        }
    }
}

/// Scoped safety overrides for `hook test`.
#[derive(Clone, Copy, Debug, Eq, PartialEq, ValueEnum)]
#[value(rename_all = "kebab-case")]
pub(crate) enum HookForce {
    /// Execute the hook even when its group, path, or search filter does not match
    IgnoreHookFilter,
}

impl From<HookForce> for ForceOption {
    fn from(value: HookForce) -> Self {
        match value {
            HookForce::IgnoreHookFilter => Self::IgnoreHookFilter,
        }
    }
}

#[derive(Debug, Subcommand)]
pub(crate) enum Command {
    /// List note paths in a group
    #[command(
        display_order = 101,
        after_long_help = styled_examples(&[
            "spiti ls -g personal",
            "spiti ls projects/ -g personal --json",
        ])
    )]
    Ls(ListArgs),

    /// Read a note's Markdown or structured outline
    #[command(
        display_order = 102,
        after_long_help = styled_examples(&[
            "spiti read spiti://g-<workspace-id>/projects/spiti",
            "spiti read /projects/spiti -g personal",
            "spiti read /projects/spiti --json --depth 2 -g personal",
        ])
    )]
    Read(ReadArgs),

    /// Edit a note or outline node via flags
    #[command(
        display_order = 103,
        long_about = "Edit a single note or outline node via flags (--add, --add-to, --check, --prop, --prop-json, --replace, --content-file, ...).\n\nFor multi-note or structured JSON patch maps, use `spiti apply`. Exits with code 3 when a safety guard blocks the edit.",
        after_long_help = styled_examples(&[
            "spiti edit /inbox/todo --add \"Buy milk\" -g personal",
            "spiti edit /projects/plan --prop status=done --prop-json priority=1 -g personal",
            "spiti edit /projects/spiti/work/feature/spec --content-file spec.md --add-to /projects/spiti/work/feature -g personal",
            "spiti edit /notes/draft --content-file draft.md -g personal",
        ])
    )]
    Edit(EditArgs),

    /// Apply a path-keyed JSON patch map from a file or stdin
    #[command(
        display_order = 104,
        long_about = "Atomically apply a path-keyed JSON patch map to one or more notes.\n\nReads the JSON patch map from stdin when FILE is omitted or '-'. Exits with code 3 when a safety guard blocks any patch.",
        after_long_help = styled_examples(&[
            "spiti apply -g personal < patches.json",
            "spiti apply patches.json --dry-run -g personal",
            "spiti apply -g personal <<< '{\"/projects/spiti/work/feature\": {\"content\": [\"# Feature\", {\"bullets\": \"Docs\", \"items\": [{\"title\": \"Spec\", \"content\": \"# Spec\"}]}]}}'",
            "spiti apply -g personal <<< '{\"/projects/spiti/work/feature/plan\": {\"content\": \"# Plan\", \"add_to\": [\"/projects/spiti/work/feature\"]}}'",
        ])
    )]
    Apply(ApplyArgs),

    /// Attach an image to an existing note or the linked note for a checklist item
    #[command(
        display_order = 105,
        after_long_help = styled_examples(&[
            "spiti attach /home/groceries/evaporated-milk-2 photo.jpg --alt \"Product label\" -g spitimas",
        ])
    )]
    Attach(AttachArgs),

    /// Inspect or materialize attachments referenced by a note
    #[command(
        display_order = 105,
        after_long_help = styled_examples(&[
            "spiti attachments /inbox/voice-note -g personal",
            "spiti attachments /inbox/voice-note --kind audio --materialize --json -g personal",
        ])
    )]
    Attachments(AttachmentsArgs),

    /// Move or rename a note and rewrite backlinks
    #[command(
        display_order = 105,
        long_about = "Losslessly move or rename a note (and its child subtree) while rewriting Markdown and wiki backlinks across the group.\n\nUse `spiti edit` to add or remove parent list links. Exits with code 3 if blocked.",
        after_long_help = styled_examples(&[
            "spiti mv /inbox/draft /projects/spiti/spec -g personal",
            "spiti mv /work/item /ideas/item --dry-run -g personal",
        ])
    )]
    Mv(MoveArgs),

    /// Search notes or evaluate a View query
    #[command(
        display_order = 106,
        long_about = "Search notes by free text (--text), evaluate a View query (--view), or combine both to filter a View with extra text.",
        after_long_help = search_after_long_help()
    )]
    Search(SearchArgs),

    /// Inspect or update note frontmatter properties
    #[command(
        display_order = 107,
        disable_help_subcommand = true,
        long_about = "Inspect or perform optimistic-concurrency updates on note YAML frontmatter properties.\n\nExits with code 3 on --base-sha256 conflict or when a note/property is not found.",
        after_long_help = styled_examples(&[
            "spiti prop list /projects/spiti -g personal",
            "spiti prop get /projects/spiti status -g personal",
            "spiti prop set /projects/spiti status --value done --base-sha256 <HEX> -g personal",
            "spiti prop rm /projects/spiti status --base-sha256 <HEX> -g personal",
        ])
    )]
    Prop {
        #[command(subcommand)]
        action: PropCommand,
    },

    /// Open a path or URI in the Spiti+ Mac app
    #[command(
        display_order = 108,
        long_about = "Open any logical Spiti+ path, local file/folder, or URI (`spiti://`, `file://`, `https://`, plugin URIs, or OS-handled URIs like `mailto:`) in the Spiti+ Mac app.\n\nDefaults to revealing an already-open tab or pane for workspace paths. Opening a path that does not exist yet opens an empty draft buffer that is created only when you write to it.",
        after_long_help = styled_examples(&[
            "spiti open /projects/spiti -g personal",
            "spiti open spiti://g-<workspace-id>/projects/spiti --new-tab",
            "spiti open https://example.com --split=right",
            "spiti open /views/todos --new-tab -g personal",
        ])
    )]
    Open(OpenArgs),

    /// Discover or run a Spiti+ command (core, plugin, or Mac app)
    #[command(
        display_order = 109,
        long_about = "List or execute Spiti+ commands across the local daemon (compiled plugin actions) and the running Spiti+ Mac app.\n\nUse `--list` (or `--list --json`) to inspect available commands, scopes, execution modes, input schemas, and live availability without launching the Mac app.\n\nCommands that produce output (such as `plugin.pad.list` or `app.add-device`) print their result to stdout.",
        after_long_help = styled_examples(&[
            "spiti run --list",
            "spiti run --list --json",
            "spiti run plugin.pad.list --path /projects/spiti/work/plugins/pad-plugin -g personal",
            "spiti run plugin.pad.reply thread_id=t1 'body=Looks good' --path /projects/spiti/work/plugins/pad-plugin -g personal",
            "spiti run app.add-device --background",
            "spiti run workspace.new-note",
        ])
    )]
    Run(RunArgs),

    /// Wait for the next change to a note or any of its descendants
    #[command(
        display_order = 110,
        long_about = "Block against the live Spiti daemon until PATH or any descendant (`PATH/*`) changes, then print the event and exit.\n\nBy default (`--ignore-agent-edits`), edits attributed to agent sessions are ignored so a watching agent wakes on human or peer edits without reacting to its own writes. Pass `--ignore-agent-edits=false` to wake on agent edits too.\n\nExits with code 0 when a matching change occurs, or code 124 if `--timeout` elapses first.",
        after_long_help = styled_examples(&[
            "spiti watch /projects/spiti/work/feature -g personal",
            "spiti watch /projects/spiti/work/feature --json --timeout 300 -g personal",
            "spiti watch / --ignore-agent-edits=false --json -g personal",
        ])
    )]
    Watch(WatchArgs),

    /// Check workspace integrity and optionally repair broken attachments or blobs
    #[command(
        display_order = 111,
        long_about = "Inspect a group for broken attachment references, missing local blobs, and orphaned asset catalog entries.\n\nPass `--fix` to apply safe, non-destructive repairs (relocating unambiguous orphaned assets, importing local disk files, rewriting stale relative attachment paths, and restoring missing blobs from matching disk files). Pass `--fix --prune-orphans` to also tombstone unreferenced assets.\n\nExits with code 0 when no errors remain, or code 1 when errors are present.",
        after_long_help = styled_examples(&[
            "spiti doctor -g personal",
            "spiti doctor --fix -g personal",
            "spiti doctor --fix --prune-orphans -g personal",
            "spiti doctor --json -g personal",
        ])
    )]
    Doctor(DoctorArgs),

    /// Manage groups (list, create, invite, join, leave)
    #[command(
        display_order = 201,
        disable_help_subcommand = true,
        after_long_help = styled_examples(&[
            "spiti group list",
            "spiti group create \"Household\" --display-name \"Pablo\"",
            "spiti group invite household --name \"Kind2\"",
            "pbpaste | spiti group join -",
            "spiti group leave household",
        ])
    )]
    Group {
        #[command(subcommand)]
        action: GroupCommand,
    },

    /// Manage linked devices (pair, ls, rm)
    #[command(
        display_order = 202,
        disable_help_subcommand = true,
        after_long_help = styled_examples(&[
            "spiti device ls -g personal",
            "spiti device pair --name \"Mac Studio\" \"https://notes.f7z.io/pair#pair.<TOKEN>\"",
            "spiti device rm <DEVICE_ID_OR_ENDPOINT> -g personal",
        ])
    )]
    Device {
        #[command(subcommand)]
        action: DeviceCommand,
    },

    /// Run the headless Spiti+ sync node and Unix control socket server (alias: `daemon`)
    #[command(
        display_order = 301,
        alias = "daemon",
        long_about = "Run the headless Spiti+ sync node and Unix control socket server (for Linux/server environments).\n\nLoads all enrolled groups under the state directory, reconciles Markdown mirrors, executes configured hooks, and serves CLI RPCs.",
        after_long_help = styled_examples(&[
            "spiti headless",
            "spiti headless --config ~/.spiti/daemon/config.json",
        ])
    )]
    Headless(DaemonCommandArgs),

    /// Inspect, test, and view logs for automation hooks
    #[command(
        display_order = 302,
        disable_help_subcommand = true,
        after_long_help = styled_examples(&[
            "spiti hook list",
            "spiti hook test my-hook -g personal --path /projects/spiti --dry-run",
            "spiti hook log --limit 50",
        ])
    )]
    Hook {
        #[command(subcommand)]
        action: HookCommand,
    },

    /// Publish, clear, or list delegated group presence on notes
    #[command(
        display_order = 303,
        disable_help_subcommand = true,
        after_long_help = styled_examples(&[
            "spiti presence ls -g personal",
            "spiti presence set /projects/spiti/work/hello -g personal --system mosaico --id gale-agy --name gale-agy --working --ttl 15",
            "spiti presence clear /projects/spiti/work/hello -g personal --system mosaico --id gale-agy",
        ])
    )]
    Presence {
        #[command(subcommand)]
        action: PresenceCommand,
    },

    /// Generate shell completion scripts
    #[command(
        display_order = 401,
        long_about = "Generate shell completion scripts for zsh, bash, fish, elvish, or powershell and write them to stdout.",
        after_long_help = styled_examples(&[
            "spiti completions zsh > ~/.zfunc/_spiti",
            "spiti completions bash > /usr/local/etc/bash_completion.d/spiti",
            "spiti completions fish > ~/.config/fish/completions/spiti.fish",
        ])
    )]
    Completions(CompletionsArgs),
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, ValueEnum)]
#[value(rename_all = "kebab-case")]
pub(crate) enum OpenSplitDirection {
    Right,
    Left,
    Down,
    Up,
}

impl OpenSplitDirection {
    pub(crate) fn disposition(self) -> notes_peer::placement_vocabulary::OpenDisposition {
        use notes_peer::placement_vocabulary::OpenDisposition;
        match self {
            Self::Right => OpenDisposition::SplitRight,
            Self::Left => OpenDisposition::SplitLeft,
            Self::Down => OpenDisposition::SplitDown,
            Self::Up => OpenDisposition::SplitUp,
        }
    }
}

fn parse_split_size_arg(raw: &str) -> Result<String, String> {
    notes_peer::placement_vocabulary::SplitPaneSize::parse(raw)
        .map(|size| size.wire_value())
        .ok_or_else(|| {
            format!(
                "invalid split size '{raw}': expected a percentage (e.g. 33%), fraction (e.g. 0.4), or pixel width (e.g. 420px)"
            )
        })
}

#[derive(Debug, Args)]
#[command(group(
    ArgGroup::new("disposition")
        .args(["new_window", "new_tab", "background_tab", "split"])
        .multiple(false)
))]
pub(crate) struct OpenArgs {
    /// Logical Spiti+ path (e.g. `/`, `/projects/spiti`), local path (e.g. `.`, `~/src`, `file.md`), or URI (`spiti://`, `file://`, `https://`, plugin URIs, etc.)
    #[arg(value_name = "PATH")]
    pub(crate) path: String,

    /// Open in a new Spiti+ window
    #[arg(long)]
    pub(crate) new_window: bool,

    /// Open in a new foreground tab
    #[arg(long)]
    pub(crate) new_tab: bool,

    /// Open in a new background tab
    #[arg(long)]
    pub(crate) background_tab: bool,

    /// Open in a split pane (defaults to `right`; pass `--split=down|up|left|right` for direction)
    #[arg(
        long,
        value_name = "DIR",
        value_enum,
        num_args = 0..=1,
        require_equals = true,
        default_missing_value = "right"
    )]
    pub(crate) split: Option<OpenSplitDirection>,

    /// Explicit split pane size (e.g. `33%`, `0.4`, `420px`); valid with `--split`
    #[arg(long, value_name = "SIZE", value_parser = parse_split_size_arg)]
    pub(crate) split_size: Option<String>,

    /// Open without bringing Spiti+ to the foreground
    #[arg(long)]
    pub(crate) background: bool,

    /// Print the canonical `spiti://` URL instead of launching the app
    #[arg(long)]
    pub(crate) print_url: bool,

    #[command(flatten)]
    pub(crate) group: GroupArgs,

    #[command(flatten)]
    pub(crate) socket: SocketArgs,
}

#[derive(Debug, Args)]
pub(crate) struct RunArgs {
    /// Canonical command ID (e.g. `plugin.pad.list`, `app.add-device`, `workspace.new-note`)
    #[arg(value_name = "COMMAND_ID", required_unless_present_any = ["list", "complete"])]
    pub(crate) command: Option<String>,

    /// Typed command arguments as `key=value` (string) or `key:=<json>` (typed JSON value)
    #[arg(value_name = "KEY=VALUE|KEY:=JSON")]
    pub(crate) args: Vec<String>,

    /// List available commands from live daemon and Mac app registries without launching the Mac app
    #[arg(long)]
    pub(crate) list: bool,

    /// Emit machine-readable JSON output
    #[arg(long)]
    pub(crate) json: bool,

    /// Internal dynamic shell completion mode (prints matching command IDs without launching the Mac app)
    #[arg(long, hide = true)]
    pub(crate) complete: bool,

    /// Run without bringing Spiti+ to the foreground (fails fast if a window-scoped UI command has no open window)
    #[arg(long)]
    pub(crate) background: bool,

    /// Target logical note path for path-scoped commands (e.g. `plugin.pad.list`)
    #[arg(long, value_name = "PATH")]
    pub(crate) path: Option<String>,

    /// Optional author identity for plugin actions (defaults to SPITI_SESSION_ID or "agent")
    #[arg(long, value_name = "AUTHOR")]
    pub(crate) author: Option<String>,

    /// Optional author role for plugin actions ("human" or "agent"; defaults to "agent")
    #[arg(long, value_name = "ROLE")]
    pub(crate) role: Option<String>,

    #[command(flatten)]
    pub(crate) group: GroupArgs,

    #[command(flatten)]
    pub(crate) socket: SocketArgs,
}

#[derive(Debug, Args)]
pub(crate) struct WatchArgs {
    /// Logical note or subtree path to watch (e.g. `/projects/spiti`, `/`)
    #[arg(value_name = "PATH")]
    pub(crate) path: String,

    /// Maximum seconds to wait before exiting with code 124
    #[arg(long, value_name = "SECS", value_parser = clap::value_parser!(u64).range(1..))]
    pub(crate) timeout: Option<u64>,

    /// Ignore edits attributed to agent sessions (default: true; pass `--ignore-agent-edits=false` to include agent edits)
    #[arg(
        long,
        value_name = "BOOL",
        num_args = 0..=1,
        require_equals = true,
        default_missing_value = "true",
        default_value_t = true,
        action = ArgAction::Set
    )]
    pub(crate) ignore_agent_edits: bool,

    /// Emit machine-readable JSON instead of `<event> <path>`
    #[arg(long)]
    pub(crate) json: bool,

    #[command(flatten)]
    pub(crate) group: GroupArgs,

    #[command(flatten)]
    pub(crate) socket: SocketArgs,
}

#[derive(Debug, Args, Default)]
pub(crate) struct NoteQueryArgs {
    /// Match the creator by member name, ID, or 'me'
    #[arg(long, value_name = "MEMBER")]
    pub(crate) created_by: Option<String>,

    /// Sort clause in priority order, e.g. --sort=-createdAt --sort=title
    #[arg(long, value_name = "KEY")]
    pub(crate) sort: Vec<String>,

    /// Return at most this many matches after filtering and sorting
    #[arg(long, value_parser = clap::value_parser!(u32).range(1..))]
    pub(crate) limit: Option<u32>,

    /// Add a View rule, e.g. '["property:status","=","open"]'
    #[arg(long = "where", value_name = "RULE_JSON", hide_short_help = true)]
    pub(crate) rules: Vec<String>,

    /// Load a Notes View by workspace path
    #[arg(
        long,
        value_name = "VIEW_PATH",
        hide_short_help = true,
        conflicts_with = "query_file"
    )]
    pub(crate) view: Option<String>,

    /// Read a Notes View from a JSON file or '-' for stdin
    #[arg(long = "query", value_name = "FILE", hide_short_help = true)]
    pub(crate) query_file: Option<String>,

    /// Bind relative member filters to a specific group member
    #[arg(long, value_name = "MEMBER_ID", hide_short_help = true)]
    pub(crate) as_member: Option<String>,

    /// IANA time zone for relative dates
    #[arg(long, value_name = "IANA_ZONE", hide_short_help = true)]
    pub(crate) time_zone: Option<String>,
}

impl NoteQueryArgs {
    pub(crate) fn is_empty(&self) -> bool {
        self.created_by.is_none()
            && self.sort.is_empty()
            && self.limit.is_none()
            && self.rules.is_empty()
            && self.view.is_none()
            && self.query_file.is_none()
            && self.time_zone.is_none()
            && self.as_member.is_none()
    }
}

#[derive(Debug, Args)]
pub(crate) struct ListArgs {
    /// Optional logical path prefix filter (e.g. `projects/`)
    #[arg(value_name = "PREFIX")]
    pub(crate) prefix: Option<String>,

    /// Emit machine-readable JSON instead of one path per line
    #[arg(long)]
    pub(crate) json: bool,

    #[command(flatten)]
    pub(crate) query: NoteQueryArgs,

    #[command(flatten)]
    pub(crate) group: GroupArgs,

    #[command(flatten)]
    pub(crate) socket: SocketArgs,
}

#[derive(Debug, Args)]
pub(crate) struct ReadArgs {
    /// Logical note path or spiti://workspace/path URL, or supply query options to select exactly one note
    #[arg(value_name = "PATH")]
    pub(crate) path: Option<String>,

    /// Emit structured JSON outline and metadata instead of raw Markdown
    #[arg(long)]
    pub(crate) json: bool,

    /// Maximum outline depth to expand (requires `--json`)
    #[arg(long, value_name = "N", requires = "json")]
    pub(crate) depth: Option<u32>,

    #[command(flatten)]
    pub(crate) query: NoteQueryArgs,

    #[command(flatten)]
    pub(crate) group: GroupArgs,

    #[command(flatten)]
    pub(crate) socket: SocketArgs,
}

#[derive(Debug, Clone)]
pub(crate) struct KeyValue {
    pub(crate) key: String,
    pub(crate) value: String,
}

#[derive(Debug, Clone)]
pub(crate) struct KeyJsonValue {
    pub(crate) key: String,
    pub(crate) value: Value,
}

fn parse_non_empty_key(raw: &str) -> Result<String, String> {
    let key = raw.trim();
    if key.is_empty() {
        return Err("property key must not be empty".to_owned());
    }
    Ok(key.to_owned())
}

fn parse_non_empty_text(raw: &str) -> Result<String, String> {
    if raw.trim().is_empty() {
        return Err("search text must not be empty".to_owned());
    }
    Ok(raw.to_owned())
}

fn parse_key_value_string(raw: &str) -> Result<KeyValue, String> {
    let Some((k, v)) = raw.split_once('=') else {
        return Err("expected KEY=VALUE format".to_owned());
    };
    let key = parse_non_empty_key(k)?;
    Ok(KeyValue {
        key,
        value: v.to_owned(),
    })
}

fn parse_json_property_value(raw: &str) -> Result<Value, String> {
    let value: Value =
        serde_json::from_str(raw).map_err(|err| format!("invalid JSON property value: {err}"))?;
    if value.is_null() {
        return Err("use the property removal option to unset a value".to_owned());
    }
    Ok(value)
}

fn parse_key_value_json(raw: &str) -> Result<KeyJsonValue, String> {
    let Some((k, v)) = raw.split_once('=') else {
        return Err("expected KEY=JSON format".to_owned());
    };
    let key = parse_non_empty_key(k)?;
    let value = parse_json_property_value(v)?;
    notes_peer::markdown::validate_property_argument(&key, &value)
        .map_err(|error| error.to_string())?;
    Ok(KeyJsonValue { key, value })
}

#[derive(Debug, Args)]
#[command(group(
    ArgGroup::new("edit_action")
        .required(true)
        .multiple(true)
        .args([
            "check",
            "uncheck",
            "delete",
            "add",
            "add_to",
            "prop",
            "prop_json",
            "unset_prop",
            "replace",
            "content_file",
        ])
))]
pub(crate) struct EditArgs {
    /// Target note or outline node path (e.g. `/inbox/todo`)
    #[arg(value_name = "TREE_PATH")]
    pub(crate) tree_path: String,

    /// Mark a checklist item as checked
    #[arg(long, conflicts_with = "uncheck")]
    pub(crate) check: bool,

    /// Mark a checklist item as unchecked
    #[arg(long, conflicts_with = "check")]
    pub(crate) uncheck: bool,

    /// Delete the targeted note or outline node
    #[arg(
        long,
        conflicts_with_all = [
            "check",
            "uncheck",
            "add",
            "add_to",
            "prop",
            "prop_json",
            "unset_prop",
            "replace",
            "content_file",
        ]
    )]
    pub(crate) delete: bool,

    /// Append a list/checklist item under TREE_PATH (repeatable)
    #[arg(
        long,
        value_name = "TEXT",
        action = ArgAction::Append,
        allow_hyphen_values = true
    )]
    pub(crate) add: Vec<String>,

    /// Add a canonical link to this note in TARGET note or section (repeatable)
    #[arg(long = "add-to", value_name = "TARGET", action = ArgAction::Append)]
    pub(crate) add_to: Vec<String>,

    /// Set a string frontmatter property as KEY=VALUE (repeatable)
    #[arg(
        long,
        value_name = "KEY=VALUE",
        action = ArgAction::Append,
        value_parser = parse_key_value_string,
        allow_hyphen_values = true
    )]
    pub(crate) prop: Vec<KeyValue>,

    /// Set a property as KEY=JSON (scalar, or a list for template vars; repeatable)
    #[arg(
        long = "prop-json",
        value_name = "KEY=JSON",
        action = ArgAction::Append,
        value_parser = parse_key_value_json,
        allow_hyphen_values = true
    )]
    pub(crate) prop_json: Vec<KeyJsonValue>,

    /// Remove a frontmatter property by key (repeatable)
    #[arg(
        long = "unset-prop",
        value_name = "KEY",
        action = ArgAction::Append,
        value_parser = parse_non_empty_key
    )]
    pub(crate) unset_prop: Vec<String>,

    /// Replace exact text OLD with NEW. Repeat for ordered changes to distinct passages.
    #[arg(
        long,
        action = ArgAction::Append,
        num_args = 2,
        value_names = ["OLD", "NEW"],
        allow_hyphen_values = true
    )]
    pub(crate) replace: Vec<String>,

    /// Replace note body from FILE (or `-` for stdin; body only — pass properties via `--prop` / `--prop-json`)
    #[arg(long = "content-file", value_name = "FILE")]
    pub(crate) content_file: Option<String>,

    /// Preview changes without writing to the workspace
    #[arg(long = "dry-run")]
    pub(crate) dry_run: bool,

    /// Override a specific safety guard (repeatable or comma-separated)
    #[arg(
        long,
        value_name = "OPTION",
        value_enum,
        value_delimiter = ',',
        action = ArgAction::Append
    )]
    pub(crate) force: Vec<EditForce>,

    /// Output JSON receipt (always JSON; accepted for consistency)
    #[arg(long)]
    pub(crate) json: bool,

    #[command(flatten)]
    pub(crate) group: GroupArgs,

    #[command(flatten)]
    pub(crate) socket: SocketArgs,
}

#[derive(Debug, Args)]
pub(crate) struct AttachArgs {
    /// Logical path to an existing note or checklist item
    pub(crate) path: String,
    /// JPEG, PNG, WebP or HEIC file, or "-" for stdin (up to 3 MiB)
    pub(crate) file: PathBuf,
    /// Describe the important details of the photo
    #[arg(long)]
    pub(crate) alt: String,
    #[command(flatten)]
    pub(crate) group: GroupArgs,
    #[command(flatten)]
    pub(crate) socket: SocketArgs,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, ValueEnum)]
#[value(rename_all = "snake_case")]
pub(crate) enum AttachmentKindArg {
    Image,
    Audio,
    File,
}

impl From<AttachmentKindArg> for notes_peer::workspace_path::AttachmentKind {
    fn from(value: AttachmentKindArg) -> Self {
        match value {
            AttachmentKindArg::Image => Self::Image,
            AttachmentKindArg::Audio => Self::Audio,
            AttachmentKindArg::File => Self::File,
        }
    }
}

#[derive(Debug, Args)]
pub(crate) struct AttachmentsArgs {
    /// Logical path to an existing note
    #[arg(value_name = "PATH")]
    pub(crate) path: String,

    /// Filter attachments by kind
    #[arg(long, value_enum, value_name = "KIND")]
    pub(crate) kind: Option<AttachmentKindArg>,

    /// Materialize locally available blobs under the attachments directory
    #[arg(long)]
    pub(crate) materialize: bool,

    /// Emit machine-readable JSON output
    #[arg(long)]
    pub(crate) json: bool,

    #[command(flatten)]
    pub(crate) group: GroupArgs,

    #[command(flatten)]
    pub(crate) socket: SocketArgs,
}

#[derive(Debug, Args)]
pub(crate) struct DoctorArgs {
    /// Apply safe, non-destructive repairs for unambiguous issues
    #[arg(long)]
    pub(crate) fix: bool,

    /// Also tombstone unreferenced asset catalog entries (requires --fix)
    #[arg(long, requires = "fix")]
    pub(crate) prune_orphans: bool,

    /// Emit machine-readable JSON output
    #[arg(long)]
    pub(crate) json: bool,

    #[command(flatten)]
    pub(crate) group: GroupArgs,

    #[command(flatten)]
    pub(crate) socket: SocketArgs,
}

#[derive(Debug, Args)]
pub(crate) struct ApplyArgs {
    /// Path to a JSON patch map file (reads stdin when omitted or `-`)
    #[arg(value_name = "FILE")]
    pub(crate) file: Option<String>,

    /// Preview changes without writing to the workspace
    #[arg(long = "dry-run")]
    pub(crate) dry_run: bool,

    /// Override a specific safety guard (repeatable or comma-separated)
    #[arg(
        long,
        value_name = "OPTION",
        value_enum,
        value_delimiter = ',',
        action = ArgAction::Append
    )]
    pub(crate) force: Vec<EditForce>,

    /// Output JSON receipt (always JSON; accepted for consistency)
    #[arg(long)]
    pub(crate) json: bool,

    #[command(flatten)]
    pub(crate) group: GroupArgs,

    #[command(flatten)]
    pub(crate) socket: SocketArgs,
}

#[derive(Debug, Args)]
pub(crate) struct MoveArgs {
    /// Existing logical note path to move
    #[arg(value_name = "SRC")]
    pub(crate) src: String,

    /// Destination logical note path
    #[arg(value_name = "DST")]
    pub(crate) dst: String,

    /// Preview the move and backlink rewrites without committing
    #[arg(long = "dry-run")]
    pub(crate) dry_run: bool,

    /// Override a specific safety guard (repeatable or comma-separated)
    #[arg(
        long,
        value_name = "OPTION",
        value_enum,
        value_delimiter = ',',
        action = ArgAction::Append
    )]
    pub(crate) force: Vec<MoveForce>,

    /// Output JSON receipt (always JSON; accepted for consistency)
    #[arg(long)]
    pub(crate) json: bool,

    #[command(flatten)]
    pub(crate) group: GroupArgs,

    #[command(flatten)]
    pub(crate) socket: SocketArgs,
}

#[derive(Debug, Subcommand)]
pub(crate) enum PropCommand {
    /// List all frontmatter properties on a note
    List(PropListArgs),
    /// Read a single frontmatter property by key
    Get(PropGetArgs),
    /// Set (create or update) a frontmatter property with `--base-sha256` CAS
    Set(PropSetArgs),
    /// Remove a frontmatter property with `--base-sha256` CAS
    Rm(PropRmArgs),
}

#[derive(Debug, Args)]
pub(crate) struct PropListArgs {
    /// Logical note path
    #[arg(value_name = "PATH")]
    pub(crate) path: String,

    /// Output JSON receipt (always JSON; accepted for consistency)
    #[arg(long)]
    pub(crate) json: bool,

    #[command(flatten)]
    pub(crate) group: GroupArgs,

    #[command(flatten)]
    pub(crate) socket: SocketArgs,
}

#[derive(Debug, Args)]
pub(crate) struct PropGetArgs {
    /// Logical note path
    #[arg(value_name = "PATH")]
    pub(crate) path: String,

    /// Frontmatter property key
    #[arg(value_name = "KEY", value_parser = parse_non_empty_key)]
    pub(crate) key: String,

    /// Output JSON receipt (always JSON; accepted for consistency)
    #[arg(long)]
    pub(crate) json: bool,

    #[command(flatten)]
    pub(crate) group: GroupArgs,

    #[command(flatten)]
    pub(crate) socket: SocketArgs,
}

#[derive(Debug, Args)]
#[command(group(
    ArgGroup::new("prop_value")
        .required(true)
        .args(["value", "value_json"])
))]
pub(crate) struct PropSetArgs {
    /// Logical note path
    #[arg(value_name = "PATH")]
    pub(crate) path: String,

    /// Frontmatter property key
    #[arg(value_name = "KEY", value_parser = parse_non_empty_key)]
    pub(crate) key: String,

    /// Property value as a plain string
    #[arg(long, value_name = "TEXT", allow_hyphen_values = true)]
    pub(crate) value: Option<String>,

    /// Property value as a JSON scalar, or a free-text variable list for template vars
    #[arg(
        long = "value-json",
        value_name = "JSON",
        value_parser = parse_json_property_value,
        allow_hyphen_values = true
    )]
    pub(crate) value_json: Option<Value>,

    /// Expected SHA-256 of the note for optimistic concurrency (from `prop list`)
    #[arg(long = "base-sha256", value_name = "HEX")]
    pub(crate) base_sha256: String,

    /// Output JSON receipt (always JSON; accepted for consistency)
    #[arg(long)]
    pub(crate) json: bool,

    #[command(flatten)]
    pub(crate) group: GroupArgs,

    #[command(flatten)]
    pub(crate) socket: SocketArgs,
}

#[derive(Debug, Args)]
pub(crate) struct PropRmArgs {
    /// Logical note path
    #[arg(value_name = "PATH")]
    pub(crate) path: String,

    /// Frontmatter property key to remove
    #[arg(value_name = "KEY", value_parser = parse_non_empty_key)]
    pub(crate) key: String,

    /// Expected SHA-256 of the note for optimistic concurrency (from `prop list`)
    #[arg(long = "base-sha256", value_name = "HEX")]
    pub(crate) base_sha256: String,

    /// Output JSON receipt (always JSON; accepted for consistency)
    #[arg(long)]
    pub(crate) json: bool,

    #[command(flatten)]
    pub(crate) group: GroupArgs,

    #[command(flatten)]
    pub(crate) socket: SocketArgs,
}

#[derive(Debug, Args)]
#[command(group(
    ArgGroup::new("search_query")
        .required(true)
        .multiple(true)
        .args(["view", "text"])
))]
pub(crate) struct SearchArgs {
    /// Free-text search query (can be combined with `--view`)
    #[arg(
        long,
        value_name = "TEXT",
        value_parser = parse_non_empty_text,
        allow_hyphen_values = true
    )]
    pub(crate) text: Option<String>,

    /// View JSON file, `-` for stdin, or a workspace View note path
    #[arg(long, value_name = "FILE_OR_PATH")]
    pub(crate) view: Option<String>,

    /// Evaluate member-relative filters (e.g. `me`) as this member npub or UUID
    #[arg(long = "as-member", value_name = "MEMBER_ID")]
    pub(crate) as_member: Option<String>,

    /// IANA time zone for date filters (e.g. `Europe/Madrid`)
    #[arg(long = "time-zone", value_name = "IANA_ZONE")]
    pub(crate) time_zone: Option<String>,

    /// Output JSON results (always JSON; accepted for consistency)
    #[arg(long)]
    pub(crate) json: bool,

    #[command(flatten)]
    pub(crate) group: GroupArgs,

    #[command(flatten)]
    pub(crate) socket: SocketArgs,
}

#[derive(Debug, Subcommand)]
pub(crate) enum GroupCommand {
    /// List joined groups
    List(GroupListArgs),
    /// Create a new local group and print its slug
    Create(GroupCreateArgs),
    /// Issue an invite token for a group
    Invite(GroupInviteArgs),
    /// Join a group from an invite token or link
    #[command(
        long_about = "Join an existing Spiti+ group using an invite token or invite link.\n\nReads the invite from stdin when INVITE is omitted or is '-'. Pass --headless on Linux/server peers to hide the headless peer from the member list."
    )]
    Join(GroupJoinArgs),
    /// Leave a group and remove its local data
    Leave(GroupLeaveArgs),
}

#[derive(Debug, Args)]
pub(crate) struct GroupListArgs {
    /// Emit machine-readable JSON instead of tab-separated columns
    #[arg(long)]
    pub(crate) json: bool,

    #[command(flatten)]
    pub(crate) daemon: DaemonArgs,
}

#[derive(Debug, Args)]
pub(crate) struct GroupCreateArgs {
    /// Display name for the new group
    #[arg(value_name = "NAME")]
    pub(crate) name: String,

    /// Creator display name recorded in group membership
    #[arg(long = "display-name", value_name = "CREATOR")]
    pub(crate) display_name: String,

    #[command(flatten)]
    pub(crate) daemon: DaemonArgs,
}

#[derive(Debug, Args)]
pub(crate) struct GroupInviteArgs {
    /// Target group name or slug
    #[arg(value_name = "GROUP")]
    pub(crate) group: String,

    /// Optional recipient name (omit to issue a reusable folder invite)
    #[arg(long, value_name = "RECIPIENT")]
    pub(crate) name: Option<String>,

    #[command(flatten)]
    pub(crate) daemon: DaemonArgs,
}

#[derive(Debug, Args)]
pub(crate) struct GroupJoinArgs {
    /// Invite token or URL (reads stdin when omitted or `-`)
    #[arg(value_name = "INVITE")]
    pub(crate) invite: Option<String>,

    /// Mark this joined peer as hidden (for headless Linux/server nodes; preserves visibility by default on Mac)
    #[arg(long)]
    pub(crate) headless: bool,

    #[command(flatten)]
    pub(crate) daemon: DaemonArgs,
}

#[derive(Debug, Args)]
pub(crate) struct GroupLeaveArgs {
    /// Group name or slug to leave
    #[arg(value_name = "GROUP")]
    pub(crate) group: String,

    #[command(flatten)]
    pub(crate) daemon: DaemonArgs,
}

#[derive(Debug, Subcommand)]
pub(crate) enum PresenceCommand {
    /// Publish or renew a TTL-leased external presence entry on a note
    Set(PresenceSetArgs),
    /// Clear an active external presence entry on a note
    Clear(PresenceClearArgs),
    /// List active and recent group-level presence across notes
    Ls(PresenceListArgs),
}

#[derive(Debug, Args)]
pub(crate) struct PresenceSetArgs {
    /// Logical path of the note
    #[arg(value_name = "PATH")]
    pub(crate) path: String,

    /// External system slug (e.g. mosaico)
    #[arg(long, value_name = "SYSTEM")]
    pub(crate) system: String,

    /// Stable actor identifier within the external system
    #[arg(long, value_name = "ID")]
    pub(crate) id: String,

    /// Display name for the external actor
    #[arg(long, value_name = "NAME")]
    pub(crate) name: String,

    /// Mark the actor as actively working (default when --status is passed)
    #[arg(long)]
    pub(crate) working: bool,

    /// Mark the actor as editing
    #[arg(long)]
    pub(crate) editing: bool,

    /// Optional short status text when working (e.g. "Starting...")
    #[arg(long, value_name = "TEXT")]
    pub(crate) status: Option<String>,

    /// Lease duration in seconds before notes-peer expires the entry (1-300)
    #[arg(long, default_value_t = 15, value_name = "SECS")]
    pub(crate) ttl: u64,

    /// Emit machine-readable JSON output
    #[arg(long)]
    pub(crate) json: bool,

    #[command(flatten)]
    pub(crate) group: GroupArgs,

    #[command(flatten)]
    pub(crate) socket: SocketArgs,
}

#[derive(Debug, Args)]
pub(crate) struct PresenceClearArgs {
    /// Logical path of the note
    #[arg(value_name = "PATH")]
    pub(crate) path: String,

    /// External system slug (e.g. mosaico)
    #[arg(long, value_name = "SYSTEM")]
    pub(crate) system: String,

    /// Stable actor identifier within the external system
    #[arg(long, value_name = "ID")]
    pub(crate) id: String,

    /// Emit machine-readable JSON output
    #[arg(long)]
    pub(crate) json: bool,

    #[command(flatten)]
    pub(crate) group: GroupArgs,

    #[command(flatten)]
    pub(crate) socket: SocketArgs,
}

#[derive(Debug, Args)]
pub(crate) struct PresenceListArgs {
    /// Emit machine-readable JSON output
    #[arg(long)]
    pub(crate) json: bool,

    #[command(flatten)]
    pub(crate) group: GroupArgs,

    #[command(flatten)]
    pub(crate) socket: SocketArgs,
}

#[derive(Debug, Subcommand)]
pub(crate) enum DeviceCommand {
    /// Pair this daemon with an existing Spiti+ device
    #[command(
        long_about = "Link this daemon to the groups of an existing Spiti+ device.\n\nOpen Settings → Devices → Add a Device on that device and keep it open while pairing. Reads the pairing link from stdin when LINK is omitted or is '-'. Groups already on this daemon keep their existing enrollment."
    )]
    Pair(DevicePairArgs),
    /// List linked devices across a group (or all joined groups)
    Ls(DeviceListArgs),
    /// Revoke and remove a linked device by device UUID or endpoint ID
    Rm(DeviceRemoveArgs),
}

#[derive(Debug, Args)]
pub(crate) struct DevicePairArgs {
    /// Label shown in Spiti+ Devices [default: machine hostname]
    #[arg(long, value_name = "NAME")]
    pub(crate) name: Option<String>,

    /// Pairing link from Settings → Devices → Add a Device (reads stdin when omitted or `-`)
    #[arg(value_name = "LINK")]
    pub(crate) link: Option<String>,

    #[command(flatten)]
    pub(crate) daemon: DaemonArgs,
}

#[derive(Debug, Args)]
pub(crate) struct DeviceListArgs {
    /// Emit machine-readable JSON instead of tab-separated columns
    #[arg(long)]
    pub(crate) json: bool,

    #[command(flatten)]
    pub(crate) group: GroupArgs,

    #[command(flatten)]
    pub(crate) daemon: DaemonArgs,
}

#[derive(Debug, Args)]
pub(crate) struct DeviceRemoveArgs {
    /// Device UUID or endpoint ID to remove (from `spiti device ls`)
    #[arg(value_name = "DEVICE")]
    pub(crate) device: String,

    /// Emit machine-readable JSON
    #[arg(long)]
    pub(crate) json: bool,

    #[command(flatten)]
    pub(crate) group: GroupArgs,

    #[command(flatten)]
    pub(crate) daemon: DaemonArgs,
}

#[derive(Debug, Args)]
pub(crate) struct DaemonCommandArgs {
    #[command(flatten)]
    pub(crate) daemon: DaemonArgs,
}

#[derive(Debug, Subcommand)]
pub(crate) enum HookCommand {
    /// List configured hooks and their status
    List(HookListArgs),
    /// Evaluate (and optionally execute) a hook against a specific note
    Test(HookTestArgs),
    /// Show recent hook execution log entries
    Log(HookLogArgs),
}

#[derive(Debug, Args)]
pub(crate) struct HookListArgs {
    /// Emit machine-readable JSON
    #[arg(long)]
    pub(crate) json: bool,

    #[command(flatten)]
    pub(crate) daemon: DaemonArgs,
}

#[derive(Debug, Args)]
pub(crate) struct HookTestArgs {
    /// Hook ID from daemon config.json
    #[arg(value_name = "HOOK_ID")]
    pub(crate) hook_id: String,

    /// Logical note path to evaluate against the hook
    #[arg(long, value_name = "PATH")]
    pub(crate) path: String,

    /// Simulated lifecycle event (note.created, note.updated, note.saved, note.deleted)
    #[arg(long, value_name = "EVENT", value_parser = HookEvent::parse, default_value = "note.updated")]
    pub(crate) event: HookEvent,

    /// Evaluate filters and print payload without executing the hook command
    #[arg(long = "dry-run")]
    pub(crate) dry_run: bool,

    /// Override a specific safety guard (repeatable or comma-separated)
    #[arg(
        long,
        value_name = "OPTION",
        value_enum,
        value_delimiter = ',',
        action = ArgAction::Append
    )]
    pub(crate) force: Vec<HookForce>,

    /// Emit machine-readable JSON
    #[arg(long)]
    pub(crate) json: bool,

    #[command(flatten)]
    pub(crate) group: GroupArgs,

    #[command(flatten)]
    pub(crate) daemon: DaemonArgs,
}

#[derive(Debug, Args)]
pub(crate) struct HookLogArgs {
    /// Maximum number of recent log entries to return
    #[arg(long, value_name = "N", default_value_t = 20)]
    pub(crate) limit: usize,

    /// Emit machine-readable JSON
    #[arg(long)]
    pub(crate) json: bool,

    #[command(flatten)]
    pub(crate) daemon: DaemonArgs,
}

#[derive(Debug, Args)]
pub(crate) struct CompletionsArgs {
    /// Target shell
    #[arg(value_enum, value_name = "SHELL")]
    pub(crate) shell: Shell,
}

fn styled_examples(lines: &[&str]) -> StyledStr {
    let styles = cli_styles();
    let header = styles.get_header();
    let mut out = StyledStr::new();
    let _ = writeln!(out, "{header}Examples:{header:#}");
    for line in lines {
        let _ = writeln!(out, "  {line}");
    }
    out
}

fn search_after_long_help() -> StyledStr {
    let styles = cli_styles();
    let header = styles.get_header();
    let mut out = StyledStr::new();
    let _ = writeln!(out, "{header}Query JSON:{header:#}");
    let _ = writeln!(
        out,
        "  Query JSON can use viewAs, sort, and where. Combine rules with all/any."
    );
    let _ = writeln!(
        out,
        "  {{\"viewAs\":\"todos\",\"sort\":\"due\",\"where\":{{\"all\":[[\"status\",\"!=\",\"done\"],[\"due\",\"<=\",[7,\"days\",\"in the future\"]]]}}}}"
    );
    let _ = writeln!(out, "\n{header}Examples:{header:#}");
    let _ = writeln!(out, "  spiti search --text \"roadmap\" -g personal");
    let _ = writeln!(out, "  spiti search --view /views/open-tasks -g personal");
    let _ = writeln!(
        out,
        "  spiti search --view query.json --text \"urgent\" --time-zone Europe/Madrid -g personal"
    );
    let _ = writeln!(
        out,
        "  echo '{{\"viewAs\":\"todos\"}}' | spiti search --view - -g personal"
    );
    out
}

fn root_after_long_help() -> StyledStr {
    let styles = cli_styles();
    let header = styles.get_header();
    let literal = styles.get_literal();
    let placeholder = styles.get_placeholder();
    let mut out = StyledStr::new();
    let _ = writeln!(out, "{header}Environment:{header:#}");
    let _ = writeln!(
        out,
        "  {literal}SPITI_GROUP{literal:#}          Default group name or slug (avoids repeating -g/--group)"
    );
    let _ = writeln!(
        out,
        "  {literal}SPITI_PEER_SOCKET{literal:#}    Daemon control socket path (default: ~/.spiti/daemon/spiti.sock)"
    );
    let _ = writeln!(
        out,
        "  {literal}SPITI_STATE_DIR{literal:#}      Synced groups & state directory (default: ~/spiti)"
    );
    let _ = writeln!(
        out,
        "  {literal}SPITI_DAEMON_CONFIG{literal:#}  Daemon config path (default: ~/.spiti/daemon/config.json)"
    );
    let _ = writeln!(out, "\n{header}Examples:{header:#}");
    let _ = writeln!(
        out,
        "  {literal}spiti ls{literal:#} {literal}-g{literal:#} {placeholder}personal{placeholder:#} projects/"
    );
    let _ = writeln!(
        out,
        "  {literal}spiti read{literal:#} /projects/spiti {literal}-g{literal:#} {placeholder}personal{placeholder:#}"
    );
    let _ = writeln!(
        out,
        "  {literal}spiti edit{literal:#} /inbox/todo {literal}--add{literal:#} \"Buy milk\" {literal}-g{literal:#} {placeholder}personal{placeholder:#}"
    );
    let _ = writeln!(
        out,
        "  {literal}spiti search{literal:#} {literal}--text{literal:#} \"roadmap\" {literal}-g{literal:#} {placeholder}personal{placeholder:#}"
    );
    let _ = write!(
        out,
        "\nRun '{literal}spiti <command> --help{literal:#}' for command options, defaults, and examples."
    );
    out
}

fn write_grouped_root_commands(cmd: &ClapCommand, out: &mut StyledStr) {
    let styles = cli_styles();
    let header = styles.get_header();
    let literal = styles.get_literal();

    let visible: Vec<&ClapCommand> = cmd
        .get_subcommands()
        .filter(|sub| !sub.is_hide_set() && sub.get_name() != "help")
        .collect();

    let name_width = visible
        .iter()
        .map(|sub| sub.get_name().len())
        .max()
        .unwrap_or(0)
        .max(11);

    let mut first_group = true;
    for &(group_id, title) in ROOT_GROUPS {
        let mut items: Vec<&ClapCommand> = visible
            .iter()
            .copied()
            .filter(|sub| sub.get_display_order() / 100 == group_id)
            .collect();
        if items.is_empty() {
            continue;
        }
        items.sort_by_key(|sub| (sub.get_display_order(), sub.get_name()));
        if !first_group {
            out.push_str("\n");
        }
        first_group = false;
        let _ = writeln!(out, "{header}{title}:{header:#}");
        for sub in items {
            let name = sub.get_name();
            let about = sub.get_about().map(|s| s.to_string()).unwrap_or_default();
            let pad = " ".repeat(name_width - name.len() + 2);
            let _ = writeln!(out, "  {literal}{name}{literal:#}{pad}{about}");
        }
    }
}

/// Builds the canonical `clap::Command` with dynamically grouped root commands
/// derived directly from the subcommand schema.
pub(crate) fn build_cli_command() -> ClapCommand {
    let cmd = Cli::command();
    let header = cli_styles().get_header().to_owned();
    let mut template = StyledStr::new();
    template.push_str("{before-help}{about-with-newline}\n{usage-heading} {usage}\n\n");
    write_grouped_root_commands(&cmd, &mut template);
    let _ = writeln!(template, "\n{header}Options:{header:#}");
    template.push_str("{options}{after-help}");
    cmd.help_template(template)
}

pub(crate) enum ParseOutcome {
    Run(Box<Cli>),
    RootHelp,
    DisplayAndExitZero(clap::Error),
    UsageError(clap::Error),
}

pub(crate) fn parse_cli_from<I, T>(itr: I) -> ParseOutcome
where
    I: IntoIterator<Item = T>,
    T: Into<OsString>,
{
    let raw_args: Vec<OsString> = itr.into_iter().map(Into::into).collect();
    if raw_args.len() <= 1 {
        return ParseOutcome::RootHelp;
    }
    let cmd = build_cli_command();
    match cmd.try_get_matches_from(&raw_args) {
        Ok(matches) => match Cli::from_arg_matches(&matches) {
            Ok(cli) => {
                if let Some(Command::Prop {
                    action: PropCommand::Set(args),
                }) = &cli.command
                    && let Some(value) = &args.value_json
                    && let Err(error) =
                        notes_peer::markdown::validate_property_argument(&args.key, value)
                {
                    return ParseOutcome::UsageError(clap::Error::raw(
                        ErrorKind::ValueValidation,
                        error.to_string(),
                    ));
                }
                if cli.command.is_none() {
                    ParseOutcome::RootHelp
                } else {
                    ParseOutcome::Run(Box::new(cli))
                }
            }
            Err(err) => ParseOutcome::UsageError(err),
        },
        Err(err) => match err.kind() {
            ErrorKind::DisplayHelp | ErrorKind::DisplayVersion => {
                ParseOutcome::DisplayAndExitZero(err)
            }
            _ => ParseOutcome::UsageError(err),
        },
    }
}

pub(crate) fn generate_completions(shell: Shell) {
    use std::io::Write as _;
    let mut cmd = Cli::command();
    let mut out = std::io::stdout().lock();
    clap_complete::generate(shell, &mut cmd, "spiti", &mut out);
    match shell {
        Shell::Zsh => {
            let _ = writeln!(
                out,
                "\n# Dynamic command ID completion for `spiti run`\n_spiti_run_command_ids() {{\n  local -a ids\n  ids=(${{(f)\"$(spiti run --complete \"$PREFIX\" 2>/dev/null)\"}})\n  _describe -t commands 'spiti command' ids\n}}"
            );
        }
        Shell::Fish => {
            let _ = writeln!(
                out,
                "\n# Dynamic command ID completion for `spiti run`\ncomplete -c spiti -n \"__fish_seen_subcommand_from run\" -f -a \"(spiti run --complete (commandline -ct) 2>/dev/null)\""
            );
        }
        _ => {}
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn clap_schema_is_valid() {
        build_cli_command().debug_assert();
    }

    #[test]
    fn every_root_subcommand_belongs_to_a_help_group() {
        let cmd = Cli::command();
        for sub in cmd.get_subcommands() {
            if sub.is_hide_set() {
                continue;
            }
            let group_id = sub.get_display_order() / 100;
            assert!(
                ROOT_GROUPS.iter().any(|&(id, _)| id == group_id),
                "subcommand '{}' has display_order {} which does not match any ROOT_GROUPS bucket",
                sub.get_name(),
                sub.get_display_order()
            );
        }
    }

    #[test]
    fn completions_rejects_irrelevant_flags() {
        let outcome = parse_cli_from(["spiti", "completions", "zsh", "--group", "personal"]);
        assert!(matches!(outcome, ParseOutcome::UsageError(_)));
    }

    #[test]
    fn bare_flags_without_subcommand_fail() {
        let outcome = parse_cli_from(["spiti", "--group", "personal"]);
        assert!(matches!(outcome, ParseOutcome::UsageError(_)));
    }

    #[test]
    fn read_depth_requires_json() {
        let outcome = parse_cli_from(["spiti", "read", "/a", "--depth", "2"]);
        assert!(matches!(outcome, ParseOutcome::UsageError(_)));
    }

    #[test]
    fn edit_accepts_ordered_replacements_and_rejects_delete_conflicts() {
        let repeated = parse_cli_from([
            "spiti",
            "edit",
            "/n",
            "--replace",
            "a",
            "b",
            "--replace",
            "c",
            "d",
        ]);
        let ParseOutcome::Run(cli) = repeated else {
            panic!("ordered replacements should parse");
        };
        let Some(Command::Edit(args)) = cli.command else {
            panic!("expected edit command");
        };
        assert_eq!(args.replace, ["a", "b", "c", "d"]);

        let delete_add = parse_cli_from(["spiti", "edit", "/n", "--delete", "--add", "x"]);
        assert!(matches!(delete_add, ParseOutcome::UsageError(_)));

        let empty_unset = parse_cli_from(["spiti", "edit", "/n", "--unset-prop", "   "]);
        assert!(matches!(empty_unset, ParseOutcome::UsageError(_)));
    }

    #[test]
    fn force_enums_are_scoped_per_command() {
        let bad_edit = parse_cli_from([
            "spiti",
            "edit",
            "/n",
            "--add",
            "x",
            "--force",
            "ignore-hook-filter",
        ]);
        assert!(matches!(bad_edit, ParseOutcome::UsageError(_)));

        let bad_hook = parse_cli_from([
            "spiti",
            "hook",
            "test",
            "h1",
            "--path",
            "/n",
            "--force",
            "skip-read-check",
        ]);
        assert!(matches!(bad_hook, ParseOutcome::UsageError(_)));
    }

    #[test]
    fn prop_json_rejects_non_scalars() {
        let arr = parse_cli_from(["spiti", "edit", "/n", "--prop-json", "tags=[1,2]"]);
        assert!(matches!(arr, ParseOutcome::UsageError(_)));

        let ok = parse_cli_from(["spiti", "edit", "/n", "--prop-json", "lock=true"]);
        assert!(matches!(ok, ParseOutcome::Run(_)));
    }

    #[test]
    fn open_disposition_flags_are_mutually_exclusive() {
        let conflict = parse_cli_from(["spiti", "open", "/a", "--new-window", "--new-tab"]);
        assert!(matches!(conflict, ParseOutcome::UsageError(_)));

        let split_conflict = parse_cli_from(["spiti", "open", "/a", "--split", "--background-tab"]);
        assert!(matches!(split_conflict, ParseOutcome::UsageError(_)));

        let split_default = parse_cli_from(["spiti", "open", "/a", "--split"]);
        match split_default {
            ParseOutcome::Run(cli) => match cli.command {
                Some(Command::Open(args)) => {
                    assert_eq!(args.split, Some(OpenSplitDirection::Right));
                }
                other => panic!("unexpected command: {other:?}"),
            },
            _ => panic!("expected Run"),
        }

        let split_before_path = parse_cli_from(["spiti", "open", "--split", "/a"]);
        match split_before_path {
            ParseOutcome::Run(cli) => match cli.command {
                Some(Command::Open(args)) => {
                    assert_eq!(args.path, "/a");
                    assert_eq!(args.split, Some(OpenSplitDirection::Right));
                }
                other => panic!("unexpected command: {other:?}"),
            },
            _ => panic!("expected Run"),
        }

        let split_down = parse_cli_from(["spiti", "open", "/a", "--split=down", "--background"]);
        match split_down {
            ParseOutcome::Run(cli) => match cli.command {
                Some(Command::Open(args)) => {
                    assert_eq!(args.split, Some(OpenSplitDirection::Down));
                    assert!(args.background);
                }
                other => panic!("unexpected command: {other:?}"),
            },
            _ => panic!("expected Run"),
        }
    }

    #[test]
    fn attachments_parses_kind_materialize_json_and_group() {
        let parsed = parse_cli_from([
            "spiti",
            "attachments",
            "/inbox/voice",
            "--kind",
            "audio",
            "--materialize",
            "--json",
            "-g",
            "personal",
        ]);
        let ParseOutcome::Run(cli) = parsed else {
            panic!("attachments command should parse");
        };
        let Some(Command::Attachments(args)) = cli.command else {
            panic!("expected attachments command");
        };
        assert_eq!(args.path, "/inbox/voice");
        assert_eq!(args.kind, Some(AttachmentKindArg::Audio));
        assert!(args.materialize);
        assert!(args.json);
        assert_eq!(args.group.resolved().as_deref(), Some("personal"));
    }

    #[test]
    fn doctor_parses_fix_prune_orphans_json_and_group() {
        let parsed = parse_cli_from([
            "spiti",
            "doctor",
            "--fix",
            "--prune-orphans",
            "--json",
            "-g",
            "personal",
        ]);
        let ParseOutcome::Run(cli) = parsed else {
            panic!("doctor command should parse");
        };
        let Some(Command::Doctor(args)) = cli.command else {
            panic!("expected doctor command");
        };
        assert!(args.fix);
        assert!(args.prune_orphans);
        assert!(args.json);
        assert_eq!(args.group.resolved().as_deref(), Some("personal"));
    }

    #[test]
    fn doctor_rejects_prune_orphans_without_fix() {
        let parsed = parse_cli_from(["spiti", "doctor", "--prune-orphans", "-g", "personal"]);
        assert!(
            matches!(parsed, ParseOutcome::UsageError(_)),
            "expected --prune-orphans without --fix to fail argument parsing"
        );
    }
}
