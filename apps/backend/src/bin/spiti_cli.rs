use std::{ffi::OsString, fmt::Write as _, io::Write as _, path::PathBuf};

use clap::{
    ArgAction, ArgGroup, Args, Command as ClapCommand, CommandFactory, FromArgMatches, Parser,
    Subcommand,
    builder::{
        StyledStr,
        styling::{AnsiColor, Effects, Style, Styles},
    },
    error::{ContextKind, ErrorKind},
};
use clap_complete::Shell;
use spiti::{config::HookEvent, force::ForceOption};
use uuid::Uuid;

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
    long_about = "Spiti+ notes, sync daemon, and group management CLI.\n\nRead, edit, search, and organize synced Spiti+ notes, manage household groups and paired devices, and operate the background sync daemon.",
    styles = cli_styles(),
    propagate_version = false,
    disable_help_subcommand = false,
    infer_long_args = false,
    after_help = "Run 'spiti --help' for examples, or 'spiti <command> --help' for subcommand options.",
    after_long_help = root_after_long_help(),
)]
pub(crate) struct Cli {
    #[command(flatten)]
    pub(crate) global: GlobalArgs,

    #[command(subcommand)]
    pub(crate) command: Option<Command>,
}

#[derive(Debug, Clone, Args)]
pub(crate) struct GlobalArgs {
    /// Target group name, slug, or UUID
    #[arg(
        short = 'g',
        long = "group",
        value_name = "GROUP",
        env = "SPITI_GROUP",
        global = true,
        help_heading = "Global Options",
        display_order = 1
    )]
    pub(crate) group: Option<String>,

    /// Unix socket path for daemon RPC [default: ~/.spiti/daemon/spiti.sock]
    #[arg(
        long = "socket",
        value_name = "PATH",
        env = "SPITI_PEER_SOCKET",
        global = true,
        help_heading = "Global Options",
        display_order = 2
    )]
    pub(crate) socket: Option<PathBuf>,

    /// Directory for synced groups and daemon state [default: ~/spiti]
    #[arg(
        long = "state-dir",
        value_name = "PATH",
        env = "SPITI_STATE_DIR",
        global = true,
        help_heading = "Global Options",
        display_order = 3
    )]
    pub(crate) state_dir: Option<PathBuf>,

    /// Daemon config file path [default: ~/.spiti/daemon/config.json]
    #[arg(
        long = "config",
        value_name = "PATH",
        env = "SPITI_DAEMON_CONFIG",
        global = true,
        help_heading = "Global Options",
        display_order = 4
    )]
    pub(crate) config: Option<PathBuf>,

    /// List all valid --force safety override options and exit
    #[arg(
        long = "force-help",
        action = ArgAction::SetTrue,
        global = true,
        help_heading = "Global Options",
        display_order = 5
    )]
    pub(crate) force_help: bool,
}

impl GlobalArgs {
    pub(crate) fn normalized_group(&self) -> Option<String> {
        self.group
            .as_deref()
            .map(str::trim)
            .filter(|v| !v.is_empty())
            .map(str::to_owned)
    }

    pub(crate) fn normalized_config(&self) -> Option<&std::path::Path> {
        self.config.as_deref().filter(|p| !p.as_os_str().is_empty())
    }

    pub(crate) fn normalized_state_dir(&self) -> Option<&std::path::Path> {
        self.state_dir
            .as_deref()
            .filter(|p| !p.as_os_str().is_empty())
    }

    pub(crate) fn normalized_socket(&self) -> Option<&std::path::Path> {
        self.socket.as_deref().filter(|p| !p.as_os_str().is_empty())
    }
}

#[derive(Debug, Subcommand)]
pub(crate) enum Command {
    /// List note paths in a group
    #[command(
        display_order = 101,
        after_long_help = styled_examples(&[
            "spiti list --group personal",
            "spiti list projects/ --group personal --json",
        ])
    )]
    List(ListArgs),

    /// Read a note's Markdown or structured outline
    #[command(
        display_order = 102,
        after_long_help = styled_examples(&[
            "spiti read /projects/spiti --group personal",
            "spiti read /projects/spiti --json --depth 2 --group personal",
        ])
    )]
    Read(ReadArgs),

    /// Edit notes via flags, JSON patches, or a guarded manifest
    #[command(
        display_order = 103,
        long_about = "Edit notes in a Spiti+ group using one of three modes:\n  1. Flag shorthand on a single TREE_PATH (--add, --check, --prop, --replace, ...)\n  2. Path-keyed JSON patch map on stdin (--json)\n  3. Guarded batch manifest file (--manifest FILE)\n\nExits with code 3 when a safety guard blocks one or more edits (for example, stale read baseline or concurrent disk conflict).",
        after_long_help = styled_examples(&[
            "spiti edit /inbox/todo --add \"Buy milk\" --group personal",
            "spiti edit /projects/plan --prop status=done --group personal",
            "spiti edit --json --group personal < patches.json",
            "spiti edit --manifest edits.json --dry-run --group personal",
        ])
    )]
    Edit(EditArgs),

    /// Move or rename a note and rewrite backlinks
    #[command(
        display_order = 104,
        long_about = "Losslessly move or rename a note (and its child subtree) while rewriting Markdown and wiki backlinks across the group.\n\nOptionally add a link to the moved note in target notes (--add-to) or remove references from source notes (--remove-from). Exits with code 3 if blocked.",
        after_long_help = styled_examples(&[
            "spiti mv /inbox/draft /projects/spiti/spec --group personal",
            "spiti mv /work/item /ideas/item --remove-from /work --add-to /ideas --dry-run --group personal",
        ])
    )]
    Mv(MoveArgs),

    /// Inspect or update note frontmatter properties
    #[command(
        display_order = 105,
        long_about = "Inspect or perform optimistic-concurrency updates on note YAML frontmatter properties.\n\nRequires --group (or SPITI_GROUP). Exits with code 3 when --base-sha256 does not match the current note.",
        after_long_help = styled_examples(&[
            "spiti properties list /projects/spiti --group personal",
            "spiti properties get /projects/spiti status --group personal",
            "spiti properties update /projects/spiti status --value done --base-sha256 <HEX> --group personal",
        ])
    )]
    Properties {
        #[command(subcommand)]
        action: PropertiesCommand,
    },

    /// Search notes or evaluate a Saved View query
    #[command(
        display_order = 106,
        long_about = "Search notes by free text, evaluate a Saved View JSON query (from a file or '-' stdin), or evaluate a Saved View note path in the workspace.\n\nRequires --group (or SPITI_GROUP).",
        after_long_help = search_after_long_help()
    )]
    Search(SearchArgs),

    /// List joined groups
    #[command(
        display_order = 201,
        after_long_help = styled_examples(&[
            "spiti groups",
            "spiti groups --json",
        ])
    )]
    Groups(GroupsArgs),

    /// Create a group or issue an invite
    #[command(
        display_order = 202,
        after_long_help = styled_examples(&[
            "spiti group create \"Household\" --display-name \"Pablo\"",
            "spiti group invite household --name \"Kind2\"",
        ])
    )]
    Group {
        #[command(subcommand)]
        action: GroupCommand,
    },

    /// Join a group from an invite token or link
    #[command(
        display_order = 203,
        long_about = "Join an existing Spiti+ group using an invite token or invite link.\n\nReads the invite from stdin when INVITE is omitted or is '-'. Automatically marks this daemon peer as hidden and hot-reloads a running daemon.",
        after_long_help = styled_examples(&[
            "spiti join \"https://notes.f7z.io/invite#peer.<TOKEN>\"",
            "pbpaste | spiti join -",
        ])
    )]
    Join(JoinArgs),

    /// Pair this daemon with an existing Spiti+ device
    #[command(
        display_order = 204,
        long_about = "Link this daemon to the groups of an existing Spiti+ device.\n\nOpen Settings → Devices → Add a Device on that device and keep it open while pairing. Reads the pairing link from stdin when LINK is omitted or is '-'. Groups already on this daemon keep their existing enrollment.",
        after_long_help = styled_examples(&[
            "spiti pair --name \"Mac Studio\" \"https://notes.f7z.io/pair#pair.<TOKEN>\"",
            "pbpaste | spiti pair -",
        ])
    )]
    Pair(PairArgs),

    /// Leave a group and remove its local data
    #[command(
        display_order = 205,
        long_about = "Stop syncing a group in any running daemon and delete its local SQLite database and Markdown mirror directory.",
        after_long_help = styled_examples(&[
            "spiti leave household",
        ])
    )]
    Leave(LeaveArgs),

    /// Run the background sync and control-socket daemon
    #[command(
        display_order = 301,
        long_about = "Start the multi-group Spiti+ sync daemon, reconcile Markdown mirrors, run configured hooks, and serve the Unix control socket."
    )]
    Daemon,

    /// Inspect, test, and view logs for automation hooks
    #[command(
        display_order = 302,
        after_long_help = styled_examples(&[
            "spiti hooks list",
            "spiti hooks test my-hook --group personal --path /projects/spiti --dry-run",
            "spiti hooks log --limit 50",
        ])
    )]
    Hooks {
        #[command(subcommand)]
        action: HooksCommand,
    },

    /// Generate shell completion scripts
    #[command(
        display_order = 401,
        long_about = "Generate shell completion scripts for zsh, bash, fish, elvish, or powershell directly from the CLI schema.",
        after_long_help = styled_examples(&[
            "spiti completions zsh > \"${fpath[1]}/_spiti\"",
            "spiti completions bash > ~/.local/share/bash-completion/completions/spiti",
            "spiti completions fish > ~/.config/fish/completions/spiti.fish",
        ])
    )]
    Completions(CompletionsArgs),
}

#[derive(Debug, Args)]
pub(crate) struct ListArgs {
    /// Only list notes under this logical path prefix
    #[arg(value_name = "PREFIX")]
    pub(crate) prefix: Option<String>,

    /// Output machine-readable JSON
    #[arg(long)]
    pub(crate) json: bool,
}

#[derive(Debug, Args)]
pub(crate) struct ReadArgs {
    /// Logical note path (for example, /projects/spiti)
    #[arg(value_name = "PATH")]
    pub(crate) path: String,

    /// Output structured outline JSON instead of raw Markdown
    #[arg(long)]
    pub(crate) json: bool,

    /// Maximum outline depth to include (used with --json)
    #[arg(long, value_name = "N")]
    pub(crate) depth: Option<u32>,
}

#[derive(Debug, Args)]
#[command(group(
    ArgGroup::new("edit_mode")
        .args(["json", "manifest", "tree_path"])
        .required(true)
        .multiple(false)
))]
#[command(group(
    ArgGroup::new("tree_op")
        .args([
            "check",
            "uncheck",
            "delete",
            "add",
            "title",
            "prop",
            "unset_prop",
            "replace",
            "content_file",
        ])
        .multiple(true)
))]
pub(crate) struct EditArgs {
    /// Target note or outline tree path (for flag-based single-target edits)
    #[arg(value_name = "TREE_PATH", requires = "tree_op")]
    pub(crate) tree_path: Option<String>,

    /// Read a path-keyed JSON patch map from stdin
    #[arg(
        long,
        help_heading = "Batch Modes",
        conflicts_with_all = ["manifest", "tree_path", "tree_op"]
    )]
    pub(crate) json: bool,

    /// Apply a guarded batch edit manifest JSON file
    #[arg(
        long,
        value_name = "FILE",
        help_heading = "Batch Modes",
        conflicts_with_all = ["json", "tree_path", "tree_op"]
    )]
    pub(crate) manifest: Option<PathBuf>,

    /// Mark a checkbox item as checked
    #[arg(
        long,
        help_heading = "Tree Edit Actions",
        requires = "tree_path",
        conflicts_with = "uncheck"
    )]
    pub(crate) check: bool,

    /// Mark a checkbox item as unchecked
    #[arg(
        long,
        help_heading = "Tree Edit Actions",
        requires = "tree_path",
        conflicts_with = "check"
    )]
    pub(crate) uncheck: bool,

    /// Delete the target note or outline node
    #[arg(long, help_heading = "Tree Edit Actions", requires = "tree_path")]
    pub(crate) delete: bool,

    /// Append a list or checkbox item (repeatable)
    #[arg(
        long,
        value_name = "TEXT",
        allow_hyphen_values = true,
        help_heading = "Tree Edit Actions",
        requires = "tree_path"
    )]
    pub(crate) add: Vec<String>,

    /// Set the note or section title
    #[arg(
        long,
        value_name = "TEXT",
        allow_hyphen_values = true,
        help_heading = "Tree Edit Actions",
        requires = "tree_path"
    )]
    pub(crate) title: Option<String>,

    /// Set a frontmatter property as KEY=VALUE (repeatable)
    #[arg(
        long = "prop",
        value_name = "KEY=VALUE",
        value_parser = parse_prop_assignment,
        allow_hyphen_values = true,
        help_heading = "Tree Edit Actions",
        requires = "tree_path"
    )]
    pub(crate) prop: Vec<(String, String)>,

    /// Remove a frontmatter property key (repeatable)
    #[arg(
        long = "unset-prop",
        value_name = "KEY",
        help_heading = "Tree Edit Actions",
        requires = "tree_path"
    )]
    pub(crate) unset_prop: Vec<String>,

    /// Replace OLD text with NEW text in the target node
    #[arg(
        long,
        num_args = 2,
        value_names = ["OLD", "NEW"],
        allow_hyphen_values = true,
        help_heading = "Tree Edit Actions",
        requires = "tree_path"
    )]
    pub(crate) replace: Option<Vec<String>>,

    /// Replace note content from FILE (or '-' to read Markdown from stdin)
    #[arg(
        long = "content-file",
        value_name = "FILE",
        help_heading = "Tree Edit Actions",
        requires = "tree_path"
    )]
    pub(crate) content_file: Option<String>,

    /// Preview changes without writing to the group
    #[arg(long, help_heading = "Safety & Preview")]
    pub(crate) dry_run: bool,

    /// Named safety override (repeatable or comma-separated; see --force-help)
    #[arg(
        long = "force",
        value_name = "OPTION",
        value_enum,
        value_delimiter = ',',
        ignore_case = true,
        help_heading = "Safety & Preview"
    )]
    pub(crate) force: Vec<ForceOption>,
}

#[derive(Debug, Args)]
pub(crate) struct MoveArgs {
    /// Source logical note path
    #[arg(value_name = "SRC")]
    pub(crate) from: String,

    /// Destination logical note path
    #[arg(value_name = "DST")]
    pub(crate) to: String,

    /// Add a link to the moved note in TARGET note or section (repeatable)
    #[arg(long = "add-to", value_name = "TARGET")]
    pub(crate) add_to: Vec<String>,

    /// Remove links to the moved note from SOURCE note or section (repeatable)
    #[arg(long = "remove-from", value_name = "SOURCE")]
    pub(crate) remove_from: Vec<String>,

    /// Preview the move and backlink rewrites without writing
    #[arg(long)]
    pub(crate) dry_run: bool,

    /// Named safety override (repeatable or comma-separated; see --force-help)
    #[arg(
        long = "force",
        value_name = "OPTION",
        value_enum,
        value_delimiter = ',',
        ignore_case = true
    )]
    pub(crate) force: Vec<ForceOption>,
}

#[derive(Debug, Subcommand)]
pub(crate) enum PropertiesCommand {
    /// List all frontmatter properties and the note's base SHA-256
    List {
        /// Logical note path
        #[arg(value_name = "PATH")]
        path: String,
    },
    /// Get a single frontmatter property value
    Get {
        /// Logical note path
        #[arg(value_name = "PATH")]
        path: String,
        /// Property key name
        #[arg(value_name = "KEY")]
        key: String,
    },
    /// Create a new frontmatter property (fails if key already exists)
    Create(PropertyWriteArgs),
    /// Update an existing frontmatter property
    Update(PropertyWriteArgs),
    /// Delete a frontmatter property
    Delete {
        /// Logical note path
        #[arg(value_name = "PATH")]
        path: String,
        /// Property key name
        #[arg(value_name = "KEY")]
        key: String,
        /// Expected note SHA-256 from `properties list PATH`
        #[arg(long = "base-sha256", value_name = "HEX")]
        base_sha256: String,
    },
}

#[derive(Debug, Args)]
#[command(group(
    ArgGroup::new("prop_value")
        .args(["value", "value_json"])
        .required(true)
        .multiple(false)
))]
pub(crate) struct PropertyWriteArgs {
    /// Logical note path
    #[arg(value_name = "PATH")]
    pub(crate) path: String,

    /// Property key name
    #[arg(value_name = "KEY")]
    pub(crate) key: String,

    /// Plain string property value
    #[arg(long = "value", value_name = "TEXT", allow_hyphen_values = true)]
    pub(crate) value: Option<String>,

    /// Structured JSON property value (boolean, number, array, object, string, null)
    #[arg(long = "value-json", value_name = "JSON", allow_hyphen_values = true)]
    pub(crate) value_json: Option<String>,

    /// Expected note SHA-256 from `properties list PATH`
    #[arg(long = "base-sha256", value_name = "HEX")]
    pub(crate) base_sha256: String,
}

#[derive(Debug, Args)]
#[command(group(
    ArgGroup::new("search_query")
        .args(["view", "text"])
        .required(true)
        .multiple(true)
))]
pub(crate) struct SearchArgs {
    /// Query JSON file, '-' for stdin, or workspace Saved View note path
    #[arg(long = "view", value_name = "FILE_OR_PATH")]
    pub(crate) view: Option<String>,

    /// Free-text search query
    #[arg(long = "text", value_name = "TEXT", allow_hyphen_values = true)]
    pub(crate) text: Option<String>,

    /// Evaluate member-scoped rules (such as "me") as this member UUID
    #[arg(long = "as-member", value_name = "UUID")]
    pub(crate) as_member: Option<Uuid>,

    /// IANA time zone for relative date filters (for example, Europe/Athens)
    #[arg(long = "time-zone", value_name = "IANA_ZONE")]
    pub(crate) time_zone: Option<String>,
}

#[derive(Debug, Args)]
pub(crate) struct GroupsArgs {
    /// Output machine-readable JSON
    #[arg(long)]
    pub(crate) json: bool,
}

#[derive(Debug, Subcommand)]
pub(crate) enum GroupCommand {
    /// Create a new local Spiti+ group
    Create {
        /// Display name of the new group
        #[arg(value_name = "NAME")]
        name: String,

        /// Creator's display name inside the group
        #[arg(long = "display-name", value_name = "CREATOR")]
        display_name: String,
    },
    /// Issue an invite token for a joined group
    Invite {
        /// Target group name, slug, or UUID
        #[arg(value_name = "GROUP")]
        target: String,

        /// Recipient display name (omit to create a folder/daemon invite)
        #[arg(long = "name", value_name = "RECIPIENT")]
        name: Option<String>,
    },
}

#[derive(Debug, Args)]
pub(crate) struct JoinArgs {
    /// Invite token, invite link, or '-' to read from stdin [default: stdin]
    #[arg(value_name = "INVITE")]
    pub(crate) invite: Option<String>,
}

#[derive(Debug, Args)]
pub(crate) struct PairArgs {
    /// Device label shown in Settings → Devices [default: this machine's hostname]
    #[arg(long = "name", value_name = "NAME")]
    pub(crate) name: Option<String>,

    /// Pairing link from Settings → Devices → Add a Device, or '-' for stdin [default: stdin]
    #[arg(value_name = "LINK")]
    pub(crate) link: Option<String>,
}

#[derive(Debug, Args)]
pub(crate) struct LeaveArgs {
    /// Group name, slug, or UUID to leave
    #[arg(value_name = "GROUP")]
    pub(crate) target: String,
}

#[derive(Debug, Subcommand)]
pub(crate) enum HooksCommand {
    /// List configured daemon hooks and global hook state
    List {
        /// Output machine-readable JSON
        #[arg(long)]
        json: bool,
    },
    /// Evaluate (and optionally execute) a hook against a note
    #[command(
        long_about = "Evaluate a configured hook against a note in the target group and print the payload and match decision.\n\nRequires --group (or SPITI_GROUP) and --path. Pass --dry-run to inspect without running the hook command.",
        after_long_help = styled_examples(&[
            "spiti hooks test my-hook --group personal --path /projects/spiti --dry-run",
            "spiti hooks test my-hook --group personal --path /projects/spiti --event note.created --force ignore-hook-filter",
        ])
    )]
    Test(HooksTestArgs),
    /// Show recent hook execution log entries
    Log(HooksLogArgs),
}

#[derive(Debug, Args)]
pub(crate) struct HooksTestArgs {
    /// Configured hook identifier
    #[arg(value_name = "HOOK_ID")]
    pub(crate) hook_id: String,

    /// Logical path of the note to test against
    #[arg(long = "path", value_name = "PATH")]
    pub(crate) path: String,

    /// Event kind to simulate
    #[arg(long = "event", value_name = "EVENT", value_enum, default_value_t = HookEvent::NoteUpdated)]
    pub(crate) event: HookEvent,

    /// Evaluate filters and print payload without executing the hook command
    #[arg(long)]
    pub(crate) dry_run: bool,

    /// Named safety override (repeatable or comma-separated; see --force-help)
    #[arg(
        long = "force",
        value_name = "OPTION",
        value_enum,
        value_delimiter = ',',
        ignore_case = true
    )]
    pub(crate) force: Vec<ForceOption>,

    /// Output machine-readable JSON
    #[arg(long)]
    pub(crate) json: bool,
}

#[derive(Debug, Args)]
pub(crate) struct HooksLogArgs {
    /// Maximum number of recent log entries to show
    #[arg(long, value_name = "N", default_value_t = 20)]
    pub(crate) limit: usize,

    /// Output machine-readable JSON
    #[arg(long)]
    pub(crate) json: bool,
}

#[derive(Debug, Args)]
pub(crate) struct CompletionsArgs {
    /// Target shell to generate completions for
    #[arg(value_enum, value_name = "SHELL")]
    pub(crate) shell: Shell,
}

fn parse_prop_assignment(raw: &str) -> Result<(String, String), String> {
    let Some((k, v)) = raw.split_once('=') else {
        return Err(format!("expected KEY=VALUE format (got {raw:?})"));
    };
    let key = k.trim();
    if key.is_empty() {
        return Err(format!("property key must not be empty (got {raw:?})"));
    }
    Ok((key.to_owned(), v.to_owned()))
}

fn styled_examples(lines: &[&str]) -> StyledStr {
    let header = cli_styles().get_header().to_owned();
    let mut out = StyledStr::new();
    let _ = writeln!(out, "{header}Examples:{header:#}");
    for (idx, line) in lines.iter().enumerate() {
        if idx + 1 < lines.len() {
            let _ = writeln!(out, "  {line}");
        } else {
            let _ = write!(out, "  {line}");
        }
    }
    out
}

fn search_after_long_help() -> StyledStr {
    let header = cli_styles().get_header().to_owned();
    let mut out = StyledStr::new();
    let _ = writeln!(out, "{header}Query JSON:{header:#}");
    let _ = writeln!(
        out,
        "  Supports viewAs, sort, and where (using all/any to combine rules):"
    );
    let _ = writeln!(
        out,
        "  {{\"viewAs\":\"todos\",\"sort\":\"due\",\"where\":{{\"all\":[[\"status\",\"!=\",\"done\"],[\"due\",\"<=\",[7,\"days\",\"in the future\"]]]}}}}\n"
    );
    let _ = writeln!(out, "{header}Examples:{header:#}");
    let _ = writeln!(out, "  spiti search --group personal --text \"roadmap\"");
    let _ = writeln!(
        out,
        "  spiti search --group personal --view /views/open-todos"
    );
    let _ = write!(
        out,
        "  echo '{{\"viewAs\":\"todos\"}}' | spiti search --group personal --view - --time-zone Europe/Athens"
    );
    out
}

fn root_after_long_help() -> StyledStr {
    let styles = cli_styles();
    let header = styles.get_header();
    let literal = styles.get_literal();
    let placeholder = styles.get_placeholder();
    let mut out = StyledStr::new();
    let _ = writeln!(out, "{header}Examples:{header:#}");
    let _ = writeln!(
        out,
        "  {literal}spiti list{literal:#} {literal}--group{literal:#} {placeholder}personal{placeholder:#} projects/"
    );
    let _ = writeln!(
        out,
        "  {literal}spiti read{literal:#} /projects/spiti {literal}--group{literal:#} {placeholder}personal{placeholder:#}"
    );
    let _ = writeln!(
        out,
        "  {literal}spiti edit{literal:#} /inbox/todo {literal}--add{literal:#} \"Buy milk\" {literal}--group{literal:#} {placeholder}personal{placeholder:#}"
    );
    let _ = writeln!(
        out,
        "  {literal}spiti search{literal:#} {literal}--group{literal:#} {placeholder}personal{placeholder:#} {literal}--text{literal:#} \"roadmap\""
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
/// derived directly from the subcommand schema (preventing any USAGE drift).
pub(crate) fn build_cli_command() -> ClapCommand {
    let cmd = Cli::command();
    let header = cli_styles().get_header().to_owned();
    let mut template = StyledStr::new();
    template.push_str("{before-help}{about-with-newline}\n{usage-heading} {usage}\n\n");
    write_grouped_root_commands(&cmd, &mut template);
    let _ = writeln!(template, "\n{header}Global Options:{header:#}");
    template.push_str("{options}{after-help}");
    cmd.help_template(template)
}

pub(crate) enum ParseOutcome {
    Run(Box<Cli>),
    ForceHelp,
    RootHelp,
    DisplayAndExitZero(clap::Error),
    UsageError {
        err: clap::Error,
        mention_force_help: bool,
    },
}

fn has_force_help_flag(args: &[OsString]) -> bool {
    Cli::command()
        .ignore_errors(true)
        .try_get_matches_from(args)
        .ok()
        .is_some_and(|matches| matches.get_flag("force_help"))
}

fn error_mentions_force(err: &clap::Error) -> bool {
    for (kind, val) in err.context() {
        if matches!(
            kind,
            ContextKind::InvalidArg | ContextKind::InvalidValue | ContextKind::Usage
        ) && val.to_string().contains("--force")
        {
            return true;
        }
    }
    false
}

pub(crate) fn parse_cli_from<I, T>(itr: I) -> ParseOutcome
where
    I: IntoIterator<Item = T>,
    T: Into<OsString>,
{
    let raw_args: Vec<OsString> = itr.into_iter().map(Into::into).collect();
    let cmd = build_cli_command();
    match cmd.try_get_matches_from(&raw_args) {
        Ok(matches) => match Cli::from_arg_matches(&matches) {
            Ok(cli) => {
                if cli.global.force_help {
                    ParseOutcome::ForceHelp
                } else if cli.command.is_none() {
                    ParseOutcome::RootHelp
                } else {
                    ParseOutcome::Run(Box::new(cli))
                }
            }
            Err(err) => ParseOutcome::UsageError {
                mention_force_help: error_mentions_force(&err),
                err,
            },
        },
        Err(err) => match err.kind() {
            ErrorKind::DisplayHelp | ErrorKind::DisplayVersion => {
                ParseOutcome::DisplayAndExitZero(err)
            }
            ErrorKind::MissingRequiredArgument if has_force_help_flag(&raw_args) => {
                ParseOutcome::ForceHelp
            }
            _ => ParseOutcome::UsageError {
                mention_force_help: error_mentions_force(&err),
                err,
            },
        },
    }
}

pub(crate) fn print_force_help() -> std::io::Result<()> {
    let styles = cli_styles();
    let header = styles.get_header();
    let literal = styles.get_literal();
    let placeholder = styles.get_placeholder();
    let mut out = anstream::stdout().lock();
    writeln!(
        out,
        "{header}Available --force options:{header:#} (pass as {literal}--force{literal:#} {placeholder}<OPTION>{placeholder:#}, repeatable or comma-separated, or JSON \"force\": [\"<option>\"])\n"
    )?;
    for opt in ForceOption::ALL {
        let name = opt.as_str();
        let pad = " ".repeat(22usize.saturating_sub(name.len()));
        writeln!(
            out,
            "  {literal}{name}{literal:#}{pad}{}",
            opt.description()
        )?;
    }
    Ok(())
}

pub(crate) fn print_force_help_tip() {
    let tip_style = Style::new().fg_color(Some(AnsiColor::Green.into())).bold();
    let literal = cli_styles().get_literal().to_owned();
    let mut err = anstream::stderr().lock();
    let _ = writeln!(
        err,
        "\n  {tip_style}tip:{tip_style:#} run '{literal}spiti --force-help{literal:#}' to list all valid --force options and their effects"
    );
}

pub(crate) fn generate_completions(shell: Shell) {
    let mut cmd = Cli::command();
    clap_complete::generate(shell, &mut cmd, "spiti", &mut std::io::stdout());
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn clap_schema_passes_debug_assert() {
        build_cli_command().debug_assert();
    }

    #[test]
    fn every_visible_subcommand_belongs_to_a_help_group() {
        let cmd = Cli::command();
        let valid_groups: Vec<usize> = ROOT_GROUPS.iter().map(|(id, _)| *id).collect();
        let mut grouped = StyledStr::new();
        write_grouped_root_commands(&cmd, &mut grouped);
        let grouped_text = grouped.to_string();

        for sub in cmd
            .get_subcommands()
            .filter(|sub| !sub.is_hide_set() && sub.get_name() != "help")
        {
            let group_id = sub.get_display_order() / 100;
            assert!(
                valid_groups.contains(&group_id),
                "subcommand '{}' has display_order {} outside known ROOT_GROUPS",
                sub.get_name(),
                sub.get_display_order()
            );
            assert!(
                grouped_text.contains(sub.get_name()),
                "subcommand '{}' missing from grouped root help:\n{grouped_text}",
                sub.get_name()
            );
        }
    }

    #[test]
    fn global_group_accepted_before_and_after_subcommand() {
        let ParseOutcome::Run(before) = parse_cli_from(["spiti", "--group", "personal", "list"])
        else {
            panic!("expected Run for pre-subcommand --group");
        };
        assert_eq!(
            before.global.normalized_group().as_deref(),
            Some("personal")
        );

        let ParseOutcome::Run(after) = parse_cli_from(["spiti", "list", "--group", "personal"])
        else {
            panic!("expected Run for post-subcommand --group");
        };
        assert_eq!(after.global.normalized_group().as_deref(), Some("personal"));

        let ParseOutcome::Run(short) = parse_cli_from(["spiti", "read", "/note", "-g", "personal"])
        else {
            panic!("expected Run for short -g");
        };
        assert_eq!(short.global.normalized_group().as_deref(), Some("personal"));
    }

    #[test]
    fn force_help_works_globally_and_on_subcommands_missing_required_args() {
        assert!(matches!(
            parse_cli_from(["spiti", "--force-help"]),
            ParseOutcome::ForceHelp
        ));
        assert!(matches!(
            parse_cli_from(["spiti", "edit", "--force-help"]),
            ParseOutcome::ForceHelp
        ));
        assert!(matches!(
            parse_cli_from(["spiti", "hooks", "test", "--force-help"]),
            ParseOutcome::ForceHelp
        ));
    }

    #[test]
    fn bare_force_is_rejected_and_mentions_force_help() {
        let ParseOutcome::UsageError {
            err,
            mention_force_help,
        } = parse_cli_from(["spiti", "edit", "--json", "--force"])
        else {
            panic!("expected UsageError for bare --force");
        };
        assert_eq!(err.exit_code(), 2);
        assert!(mention_force_help, "expected --force-help tip: {err}");
    }

    #[test]
    fn hyphen_value_in_add_is_not_hijacked_by_global_group() {
        let ParseOutcome::Run(cli) =
            parse_cli_from(["spiti", "edit", "list/items", "--add", "--group"])
        else {
            panic!("expected Run");
        };
        assert_eq!(cli.global.normalized_group(), None);
        let Some(Command::Edit(edit)) = cli.command else {
            panic!("expected Edit");
        };
        assert_eq!(edit.add, vec!["--group"]);
    }

    #[test]
    fn comma_separated_and_repeated_force_options_parse() {
        let ParseOutcome::Run(cli) = parse_cli_from([
            "spiti",
            "edit",
            "--json",
            "--force",
            "skip-read-check,accept-md-extension",
            "--force=ignore-hook-filter",
        ]) else {
            panic!("expected Run");
        };
        let Some(Command::Edit(edit)) = cli.command else {
            panic!("expected Edit");
        };
        assert_eq!(
            edit.force,
            vec![
                ForceOption::SkipReadCheck,
                ForceOption::AcceptMdExtension,
                ForceOption::IgnoreHookFilter,
            ]
        );
    }

    #[test]
    fn join_and_pair_accept_dash_for_stdin() {
        let ParseOutcome::Run(join) = parse_cli_from(["spiti", "join", "-"]) else {
            panic!("expected Run for join -");
        };
        assert!(matches!(
            join.command,
            Some(Command::Join(JoinArgs { invite: Some(ref s) })) if s == "-"
        ));

        let ParseOutcome::Run(pair) = parse_cli_from(["spiti", "pair", "--name", "Mac", "-"])
        else {
            panic!("expected Run for pair -");
        };
        assert!(matches!(
            pair.command,
            Some(Command::Pair(PairArgs { name: Some(ref n), link: Some(ref l) })) if n == "Mac" && l == "-"
        ));
    }
}
