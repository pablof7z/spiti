use std::{
    env, fs,
    os::unix::fs::{DirBuilderExt, PermissionsExt},
    path::{Path, PathBuf},
    process::Command,
};

use anyhow::{Context, Result, bail, ensure};
use notes_peer::{
    LocalNotes, group::label, is_valid_pairing_token, linked_devices_at_state_path,
    pair_with_device, remove_device_at_state_path,
};
use spiti_host::{config::ResolvedConfig, control_socket::ControlRequest};
use uuid::Uuid;

use crate::{
    lock_group_changes, read_stdin_string, refresh_disk_symlinks, resolve_disk_group_id, rpc_call,
    scan_disk_groups,
    spiti_cli::{DeviceListArgs, DevicePairArgs, DeviceRemoveArgs},
};

pub(super) async fn run_pair(cfg: &ResolvedConfig, args: DevicePairArgs) -> Result<()> {
    let name = match args.name {
        Some(raw) => label(&raw)?.to_owned(),
        None => hostname(),
    };
    let link = match args.link.as_deref() {
        None | Some("-") => read_stdin_string()?,
        Some(raw) => raw.to_owned(),
    };
    let token = match notes_peer::workspace_url::parse_spiti_url(link.trim().to_owned()) {
        notes_peer::workspace_url::FfiSpitiUrlParseResult::Valid {
            url:
                notes_peer::workspace_url::FfiSpitiUrl::Capability {
                    link: notes_peer::workspace_url::FfiSpitiCapabilityLink::DevicePairing { token },
                },
        } if is_valid_pairing_token(token.clone()) => token,
        _ => bail!("expected a pairing link from Spiti+ Settings → Devices → Add a Device"),
    };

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

pub(super) fn run_list(cfg: &ResolvedConfig, args: DeviceListArgs) -> Result<()> {
    let target_groups: Vec<(Uuid, Option<String>)> = match args.group.resolved() {
        Some(sel) => {
            let id = resolve_disk_group_id(&cfg.groups_dir, &sel)?;
            let name = scan_disk_groups(&cfg.groups_dir)?
                .into_iter()
                .find(|(gid, _)| *gid == id)
                .and_then(|(_, n)| n);
            vec![(id, name)]
        }
        None => scan_disk_groups(&cfg.groups_dir)?,
    };

    let all_groups = scan_disk_groups(&cfg.groups_dir)?;
    let slugs = spiti_host::config::compute_group_slugs(&all_groups);
    let mut rows = Vec::new();
    for (group_id, group_name) in target_groups {
        let group_label = slugs
            .get(&group_id)
            .cloned()
            .flatten()
            .or_else(|| group_name.clone())
            .unwrap_or_else(|| group_id.to_string());
        let db_path = cfg
            .groups_dir
            .join(group_id.to_string())
            .join("workspace.sqlite");
        let devices = linked_devices_at_state_path(db_path.to_string_lossy().into_owned())
            .with_context(|| format!("read linked devices for group {group_label}"))?;
        for dev in devices {
            rows.push(serde_json::json!({
                "group": group_label,
                "group_name": group_name,
                "device_id": dev.device_id,
                "device_name": dev.device_name,
                "device_class": dev.device_class,
                "endpoint": dev.endpoint,
                "is_current_endpoint": dev.is_current_endpoint,
            }));
        }
    }

    if args.json {
        println!(
            "{}",
            serde_json::to_string_pretty(&serde_json::json!({
                "ok": true,
                "devices": rows,
            }))?
        );
        return Ok(());
    }

    if rows.is_empty() {
        println!("No linked devices found.");
        return Ok(());
    }
    for row in rows {
        let group = row["group_name"]
            .as_str()
            .unwrap_or_else(|| row["group"].as_str().unwrap_or("-"));
        let id = row["device_id"].as_str().unwrap_or("-");
        let name = row["device_name"].as_str().unwrap_or("(unnamed)");
        let class = row["device_class"].as_str().unwrap_or("-");
        let ep = row["endpoint"].as_str().unwrap_or("-");
        let marker = if row["is_current_endpoint"].as_bool() == Some(true) {
            " (this)"
        } else {
            ""
        };
        println!("{group}\t{id}\t{name}{marker}\t{class}\t{ep}");
    }
    Ok(())
}

pub(super) async fn run_remove(cfg: &ResolvedConfig, args: DeviceRemoveArgs) -> Result<()> {
    let target = args.device.trim();
    ensure!(
        !target.is_empty(),
        "device UUID or endpoint ID must not be empty"
    );
    let (device_id, endpoint) = if Uuid::parse_str(target).is_ok() {
        (Some(target.to_owned()), None)
    } else {
        (None, Some(target.to_owned()))
    };

    let target_groups: Vec<Uuid> = match args.group.resolved() {
        Some(sel) => vec![resolve_disk_group_id(&cfg.groups_dir, &sel)?],
        None => scan_disk_groups(&cfg.groups_dir)?
            .into_iter()
            .map(|(id, _)| id)
            .collect(),
    };
    ensure!(
        !target_groups.is_empty(),
        "no groups are joined yet; run 'spiti group join <invite>' first"
    );

    let all_groups = scan_disk_groups(&cfg.groups_dir)?;
    let slugs = spiti_host::config::compute_group_slugs(&all_groups);
    let mut removed_groups = Vec::new();
    for group_id in target_groups {
        let group_label = slugs
            .get(&group_id)
            .cloned()
            .flatten()
            .unwrap_or_else(|| group_id.to_string());
        let db_path = cfg
            .groups_dir
            .join(group_id.to_string())
            .join("workspace.sqlite");
        let removed = remove_device_at_state_path(
            db_path.to_string_lossy().into_owned(),
            device_id.clone(),
            endpoint.clone(),
        )
        .with_context(|| format!("remove device '{target}' from group {group_label}"))?;
        if removed {
            removed_groups.push(group_label);
            if cfg.socket_path.exists() {
                let _ = rpc_call(
                    &cfg.socket_path,
                    &ControlRequest::ReloadGroup {
                        group_id: group_id.to_string(),
                    },
                )
                .await;
            }
        }
    }

    if args.json {
        println!(
            "{}",
            serde_json::to_string_pretty(&serde_json::json!({
                "ok": !removed_groups.is_empty(),
                "device": target,
                "removed_groups": removed_groups,
            }))?
        );
    }

    ensure!(
        !removed_groups.is_empty(),
        "device '{target}' not found in the targeted group(s)"
    );

    if !args.json {
        println!(
            "Removed device '{target}' from {} group(s): {}",
            removed_groups.len(),
            removed_groups.join(", ")
        );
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
