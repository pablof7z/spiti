use std::{
    env, fs,
    os::unix::fs::{DirBuilderExt, PermissionsExt},
    path::{Path, PathBuf},
    process::Command,
};

use anyhow::{Context, Result, bail, ensure};
use notes_peer::{LocalNotes, group::label, is_valid_pairing_token, pair_with_device};
use spiti::{config::ResolvedConfig, control_socket::ControlRequest};
use uuid::Uuid;

use crate::{
    lock_group_changes, read_stdin_string, refresh_disk_symlinks, rpc_call, scan_disk_groups,
};

pub(super) const USAGE: &str = "Usage: spiti pair [--name NAME] [LINK|-]

Link this daemon to the groups of an existing Spiti+ device. Open Settings →
Devices → Add a Device on that device and keep it open while pairing.
Read the pairing link from stdin when LINK is omitted or is -. --name sets
the label shown in Devices and defaults to this machine's hostname.
Groups already on this daemon keep their existing enrollment.";

pub(super) async fn run(cfg: &ResolvedConfig, args: &[String]) -> Result<()> {
    let (name, args) = if args.first().is_some_and(|arg| arg == "--name") {
        let name = args.get(1).context("--name requires a device name")?;
        (label(name)?.to_owned(), &args[2..])
    } else {
        (hostname(), args)
    };
    let link = match args {
        [] => read_stdin_string()?,
        [arg] if arg == "-" => read_stdin_string()?,
        [arg] if !arg.starts_with('-') => arg.clone(),
        _ => bail!("{USAGE}"),
    };
    let token = link
        .trim()
        .strip_prefix("https://notes.f7z.io/pair#pair.")
        .or_else(|| link.trim().strip_prefix("spiti://pair#pair."))
        .filter(|token| is_valid_pairing_token((*token).to_owned()))
        .context("expected a pairing link from Spiti+ Settings → Devices → Add a Device")?;

    let _lock = lock_group_changes(&cfg.groups_dir)?;
    let staging = Staging::new(&cfg.groups_dir)?;
    let device_id = device_id(&cfg.state_dir, &staging.0)?.to_string();
    let existing = scan_disk_groups(&cfg.groups_dir)?
        .into_iter()
        .map(|(id, _)| id.to_string())
        .collect();
    let local_fixture = env::var("SPITI_ALLOW_LOOPBACK").is_ok_and(|value| value == "1");
    let device_class = Some("daemon".to_owned());
    let transfer = pair_with_device(
        token.to_owned(),
        device_id.clone(),
        name.clone(),
        device_class.clone(),
        existing,
        local_fixture,
    )
    .await
    .context("could not pair; keep Add a Device open and try a fresh pairing link")?;

    let mut enrolled = Vec::new();
    for group in transfer.groups {
        let id = Uuid::parse_str(&group.group_id)?.to_string();
        ensure!(
            !cfg.groups_dir.join(&id).try_exists()?,
            "group directory already exists for '{name}'",
            name = group.group_name,
        );
        let dir = staging.0.join(&id);
        fs::create_dir(&dir)?;
        let database = dir.join("workspace.sqlite");
        let peer = LocalNotes::open(database.to_string_lossy().into_owned())?;
        fs::set_permissions(&database, fs::Permissions::from_mode(0o600))?;
        peer.enroll_paired(
            group.secret_key,
            group.people_snapshot,
            device_id.clone(),
            name.clone(),
            device_class.clone(),
            local_fixture,
        )
        .with_context(|| format!("save device enrollment for '{}'", group.group_name))?;
        ensure!(
            peer.group_id()?.as_deref() == Some(id.as_str()),
            "paired group ID mismatch"
        );
        enrolled.push((id, group.group_name));
    }

    for (id, group_name) in &enrolled {
        fs::rename(staging.0.join(id), cfg.groups_dir.join(id)).with_context(|| {
            format!("publish '{group_name}'; previously listed groups are enrolled")
        })?;
        println!("Paired '{group_name}' [{id}]");
    }
    if !enrolled.is_empty() {
        refresh_disk_symlinks(&cfg.groups_dir).context("groups enrolled; refresh group aliases")?;
    }
    if cfg.socket_path.exists() {
        let mut failed = Vec::new();
        for id in enrolled
            .iter()
            .map(|(id, _)| id)
            .chain(&transfer.skipped_group_ids)
        {
            if rpc_call(
                &cfg.socket_path,
                &ControlRequest::ReloadGroup {
                    group_id: id.clone(),
                },
            )
            .await
            .is_err()
            {
                failed.push(id.as_str());
            }
        }
        ensure!(
            failed.is_empty(),
            "restart the daemon to load enrolled groups: {}",
            failed.join(", ")
        );
    } else if !enrolled.is_empty() {
        println!("Start `spiti daemon` to sync.");
    }
    if !transfer.skipped_group_ids.is_empty() {
        println!(
            "Kept {} existing group enrollment(s).",
            transfer.skipped_group_ids.len()
        );
    } else if enrolled.is_empty() {
        bail!("the other device offered no groups to pair");
    }
    Ok(())
}

fn hostname() -> String {
    Command::new("hostname")
        .output()
        .ok()
        .filter(|output| output.status.success())
        .and_then(|output| String::from_utf8(output.stdout).ok())
        .and_then(|host| {
            label(host.trim().trim_end_matches(".local"))
                .ok()
                .map(str::to_owned)
        })
        .unwrap_or_else(|| "Spiti daemon".into())
}

fn device_id(state_dir: &Path, staging: &Path) -> Result<Uuid> {
    let path = state_dir.join("device-id");
    match fs::read_to_string(&path) {
        Ok(raw) => Uuid::parse_str(raw.trim()).context("invalid daemon device ID"),
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => {
            let id = Uuid::new_v4();
            let pending = staging.join("device-id");
            fs::write(&pending, format!("{id}\n"))?;
            fs::rename(pending, path)?;
            Ok(id)
        }
        Err(err) => Err(err).context("read daemon device ID"),
    }
}

struct Staging(PathBuf);

impl Staging {
    fn new(groups_dir: &Path) -> Result<Self> {
        let path = groups_dir.join(format!(".pair-{}", Uuid::new_v4()));
        fs::DirBuilder::new().mode(0o700).create(&path)?;
        Ok(Self(path))
    }
}

impl Drop for Staging {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}
