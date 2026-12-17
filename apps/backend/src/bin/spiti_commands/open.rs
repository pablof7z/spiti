use std::{
    env,
    fmt::Write as _,
    io::{Write, stdout},
    path::{Path, PathBuf},
};

use anyhow::{Context, Result, bail};
use notes_peer::logical_path::LogicalPath;
use uuid::Uuid;

use super::resolve_group;
use crate::spiti_cli::OpenArgs;

const MAC_APP_BUNDLE_ID: &str = "app.pfer.spiti";

pub(crate) async fn open(socket: &Path, selector: Option<&str>, args: OpenArgs) -> Result<()> {
    let logical_path = LogicalPath::parse(&args.path)
        .with_context(|| format!("invalid Spiti+ path {:?}", args.path))?;
    let (group_id, _) = resolve_group(socket, selector).await?;
    let disposition = disposition_query_value(&args);
    let url = build_open_url(group_id, logical_path.as_str(), disposition);

    if args.print_url {
        writeln!(stdout().lock(), "{url}")?;
        return Ok(());
    }

    dispatch_open_url(&url, args.background)
}

fn disposition_query_value(args: &OpenArgs) -> Option<&'static str> {
    if args.new_window {
        Some("new-window")
    } else if args.new_tab {
        Some("new-tab")
    } else if args.background_tab {
        Some("background-tab")
    } else {
        args.split.map(|dir| dir.query_value())
    }
}

pub(crate) fn build_open_url(
    group_id: Uuid,
    logical_path: &str,
    disposition: Option<&str>,
) -> String {
    let mut url = format!(
        "spiti://note?group={}&path={}",
        group_id.hyphenated(),
        percent_encode_query_value(logical_path)
    );
    if let Some(disposition) = disposition {
        let _ = write!(url, "&disposition={disposition}");
    }
    url
}

fn percent_encode_query_value(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    for byte in raw.bytes() {
        let is_unreserved =
            byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'.' | b'_' | b'~' | b'/');
        if is_unreserved {
            out.push(byte as char);
        } else {
            let _ = write!(out, "%{byte:02X}");
        }
    }
    out
}

#[cfg(target_os = "macos")]
fn resolve_mac_app_path() -> Option<PathBuf> {
    if let Some(raw) = env::var_os("SPITI_APP_PATH").filter(|v| !v.is_empty()) {
        let path = PathBuf::from(raw);
        if path.exists() {
            return Some(path);
        }
    }
    let mut candidates = Vec::new();
    if let Some(home) = env::var_os("HOME").filter(|v| !v.is_empty()) {
        let home_apps = PathBuf::from(home).join("Applications");
        candidates.push(home_apps.join("Spiti+.app"));
        candidates.push(home_apps.join("Spiti.app"));
    }
    candidates.push(PathBuf::from("/Applications/Spiti+.app"));
    candidates.push(PathBuf::from("/Applications/Spiti.app"));
    candidates.into_iter().find(|p| p.exists())
}

#[cfg(target_os = "macos")]
fn dispatch_open_url(url: &str, background: bool) -> Result<()> {
    let mut cmd = std::process::Command::new("/usr/bin/open");
    let target_label = if let Some(app_path) = resolve_mac_app_path() {
        cmd.arg("-a").arg(&app_path);
        app_path.display().to_string()
    } else {
        cmd.args(["-b", MAC_APP_BUNDLE_ID]);
        MAC_APP_BUNDLE_ID.to_owned()
    };
    if background {
        cmd.arg("-g");
    }
    cmd.arg(url);
    let output = cmd
        .output()
        .context("failed to invoke macOS /usr/bin/open")?;
    if !output.status.success() {
        let stderr = String::from_utf8_lossy(&output.stderr).trim().to_owned();
        if stderr.is_empty() {
            bail!(
                "macOS open exited with status {} for {target_label}",
                output.status
            );
        }
        bail!("failed to open Spiti+ ({target_label}): {stderr}");
    }
    Ok(())
}

#[cfg(not(target_os = "macos"))]
fn dispatch_open_url(_url: &str, _background: bool) -> Result<()> {
    bail!("`spiti open` requires macOS (pass --print-url to print the deep link)");
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn builds_canonical_logical_path_url() {
        let id = Uuid::parse_str("11111111-2222-3333-4444-555555555555").unwrap();
        assert_eq!(
            build_open_url(id, "/projects/spiti", None),
            "spiti://note?group=11111111-2222-3333-4444-555555555555&path=/projects/spiti"
        );
        assert_eq!(
            build_open_url(id, "/", Some("new-window")),
            "spiti://note?group=11111111-2222-3333-4444-555555555555&path=/&disposition=new-window"
        );
        assert_eq!(
            build_open_url(id, "/notes/my doc & more", Some("split-right")),
            "spiti://note?group=11111111-2222-3333-4444-555555555555&path=/notes/my%20doc%20%26%20more&disposition=split-right"
        );
    }
}
