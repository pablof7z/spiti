//! Workspace URI recognition, canonical `spiti://` deep-link codec, and opening validation.

use std::path::PathBuf;

use crate::placement_vocabulary::{
    DISPOSITION_PARAM_ID, OpenDisposition, SPLIT_SIZE_PARAM_ID, SplitPaneSize,
};
use crate::property_schema::MEMBER_REFERENCE_SCHEME;

pub const LOCAL_WORKSPACE_HOST: &str = "local";
const SYNCED_GROUP_HOST_PREFIX: &str = "g-";
const RESERVED_HOSTS: &[&str] = &["invite", "pair", "folder", "note"];

/// Canonical opaque workspace host address encoded in `spiti://<host>/<logical-path>`.
/// Synced groups derive a roster-independent opaque host (`g-<32-lowercase-hex>`) from their
/// immutable UUID; `"local"` is reserved strictly for the default unnamed local workspace.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum FfiWorkspaceAddress {
    Opaque { host: String },
    DefaultLocal,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiSpitiNoteDeepLink {
    pub workspace_address: FfiWorkspaceAddress,
    pub path: String,
    pub item_id: Option<String>,
    pub disposition: Option<String>,
    pub split_size: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiSpitiFolderDeepLink {
    pub folder_path: String,
    pub relative_path: Option<String>,
    pub create_if_missing: bool,
    pub disposition: Option<String>,
    pub split_size: Option<String>,
}

/// Derives the stable, roster-independent opaque workspace host address for an immutable synced group UUID.
#[uniffi::export]
pub fn workspace_address_for_group_id(group_id: String) -> Option<String> {
    let parsed = uuid::Uuid::parse_str(group_id.trim()).ok()?;
    Some(format!("{SYNCED_GROUP_HOST_PREFIX}{}", parsed.simple()))
}

/// Resolves an opaque workspace host address back to its canonical hyphenated lowercase UUID
/// (strictly behind the workspace-owner boundary).
#[uniffi::export]
pub fn group_id_for_workspace_address(host: String) -> Option<String> {
    let trimmed = host.trim().to_ascii_lowercase();
    let hex = trimmed.strip_prefix(SYNCED_GROUP_HOST_PREFIX)?;
    if hex.len() != 32 || !hex.bytes().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    let parsed = uuid::Uuid::parse_str(hex).ok()?;
    Some(parsed.hyphenated().to_string())
}

/// Normalizes a canonical logical path for `spiti://` URLs (without `.md` stripping; leading `/`).
fn normalize_deep_link_path(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.bytes().any(|b| b < 0x20 || b == 0x7f || b == b'\\') {
        return None;
    }
    let inner = trimmed.trim_matches('/');
    if inner.is_empty() {
        return Some("/".to_owned());
    }
    for segment in inner.split('/') {
        if segment.is_empty() || segment == "." || segment == ".." {
            return None;
        }
    }
    Some(format!("/{inner}"))
}

fn parse_placement_query_params(url: &url::Url) -> Option<(Option<String>, Option<String>)> {
    let mut disposition: Option<OpenDisposition> = None;
    let mut split_size: Option<SplitPaneSize> = None;

    for (key, value) in url.query_pairs() {
        if key == DISPOSITION_PARAM_ID {
            let trimmed = value.trim();
            if !trimmed.is_empty() {
                disposition = Some(OpenDisposition::parse_wire(trimmed)?);
            }
        } else if key == SPLIT_SIZE_PARAM_ID {
            let trimmed = value.trim();
            if !trimmed.is_empty() {
                split_size = Some(SplitPaneSize::parse(trimmed)?);
            }
        }
    }

    let wire_disposition = disposition.map(|d| d.wire_value().to_owned());
    let wire_split_size = match (disposition, split_size) {
        (Some(d), Some(s)) if d.is_split() => Some(s.wire_value()),
        (None, Some(s)) => Some(s.wire_value()),
        _ => None,
    };
    Some((wire_disposition, wire_split_size))
}

/// Parses a canonical `spiti://<opaque-workspace-host>/<logical-path>` URL.
/// Rejects reserved hosts, invalid dispositions, and invalid split sizes.
#[uniffi::export]
pub fn parse_spiti_note_url(raw: String) -> Option<FfiSpitiNoteDeepLink> {
    let trimmed = raw.trim();
    if !has_valid_uri_spelling(trimmed) {
        return None;
    }
    // Reject dot-segment traversal (`..` / `.`) before `url::Url::parse` normalizes it away.
    if let Some(after_scheme) = trimmed
        .strip_prefix("spiti://")
        .or_else(|| trimmed.strip_prefix("SPITI://"))
    {
        let authority_and_path = after_scheme.split(['?', '#']).next().unwrap_or("");
        if let Some((_, raw_path)) = authority_and_path.split_once('/') {
            let decoded_raw = percent_decode_path(raw_path)?;
            if decoded_raw.split('/').any(|seg| seg == ".." || seg == ".") {
                return None;
            }
        }
    }
    let url = url::Url::parse(trimmed).ok()?;
    if url.scheme() != "spiti" {
        return None;
    }
    let host = url.host_str()?.trim().to_ascii_lowercase();
    if host.is_empty() || RESERVED_HOSTS.contains(&host.as_str()) {
        return None;
    }
    let workspace_address = if host == LOCAL_WORKSPACE_HOST {
        FfiWorkspaceAddress::DefaultLocal
    } else if group_id_for_workspace_address(host.clone()).is_some() {
        FfiWorkspaceAddress::Opaque { host }
    } else {
        return None;
    };

    let decoded_path = percent_decode_path(url.path())?;
    let path = normalize_deep_link_path(&decoded_path)?;
    let (disposition, split_size) = parse_placement_query_params(&url)?;
    let item_id = url
        .query_pairs()
        .find(|(k, _)| k == "item")
        .map(|(_, v)| v.trim().to_owned())
        .filter(|v| !v.is_empty());

    Some(FfiSpitiNoteDeepLink {
        workspace_address,
        path,
        item_id,
        disposition,
        split_size,
    })
}

/// Formats a canonical `spiti://<opaque-workspace-host>/<logical-path>[?item=...][&disposition=...][&split-size=...]`.
#[uniffi::export]
pub fn format_spiti_note_url(link: FfiSpitiNoteDeepLink) -> Option<String> {
    let host = match &link.workspace_address {
        FfiWorkspaceAddress::DefaultLocal => LOCAL_WORKSPACE_HOST.to_owned(),
        FfiWorkspaceAddress::Opaque { host } => {
            let lowered = host.trim().to_ascii_lowercase();
            group_id_for_workspace_address(lowered.clone())?;
            lowered
        }
    };
    let path = normalize_deep_link_path(&link.path)?;
    let parsed_disposition = match link.disposition.as_deref() {
        Some(raw) if !raw.trim().is_empty() => Some(OpenDisposition::parse_wire(raw)?),
        _ => None,
    };
    let parsed_split_size = match link.split_size.as_deref() {
        Some(raw) if !raw.trim().is_empty() => Some(SplitPaneSize::parse(raw)?),
        _ => None,
    };

    let mut url = url::Url::parse(&format!("spiti://{host}/")).ok()?;
    if path != "/" {
        let mut segments = url.path_segments_mut().ok()?;
        segments.clear();
        for seg in path.trim_start_matches('/').split('/') {
            segments.push(seg);
        }
    }
    {
        let mut query = url.query_pairs_mut();
        query.clear();
        if let Some(item_id) = link
            .item_id
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            query.append_pair("item", item_id);
        }
        if let Some(d) = parsed_disposition {
            query.append_pair(DISPOSITION_PARAM_ID, d.wire_value());
            if d.is_split()
                && let Some(size) = parsed_split_size
            {
                query.append_pair(SPLIT_SIZE_PARAM_ID, &size.wire_value());
            }
        }
    }
    if url.query().is_some_and(str::is_empty) {
        url.set_query(None);
    }
    Some(url.to_string())
}

/// Parses a canonical `spiti://folder?path=<abs-path>[&file=<rel-path>][&create=1][&disposition=...][&split-size=...]`.
#[uniffi::export]
pub fn parse_spiti_folder_url(raw: String) -> Option<FfiSpitiFolderDeepLink> {
    let trimmed = raw.trim();
    if !has_valid_uri_spelling(trimmed) {
        return None;
    }
    let url = url::Url::parse(trimmed).ok()?;
    if url.scheme() != "spiti" || url.host_str()?.to_ascii_lowercase() != "folder" {
        return None;
    }
    let folder_path = url
        .query_pairs()
        .find(|(k, _)| k == "path")
        .map(|(_, v)| v.trim().to_owned())
        .filter(|v| !v.is_empty())?;
    let relative_path = url
        .query_pairs()
        .find(|(k, _)| k == "file")
        .map(|(_, v)| v.trim().to_owned())
        .filter(|v| !v.is_empty());
    let create_if_missing = url
        .query_pairs()
        .find(|(k, _)| k == "create")
        .is_some_and(|(_, v)| v == "1");
    let (disposition, split_size) = parse_placement_query_params(&url)?;

    Some(FfiSpitiFolderDeepLink {
        folder_path,
        relative_path,
        create_if_missing,
        disposition,
        split_size,
    })
}

/// Formats a canonical `spiti://folder?path=...[&file=...][&create=1][&disposition=...][&split-size=...]`.
#[uniffi::export]
pub fn format_spiti_folder_url(link: FfiSpitiFolderDeepLink) -> Option<String> {
    let folder_path = link.folder_path.trim();
    if folder_path.is_empty() {
        return None;
    }
    let parsed_disposition = match link.disposition.as_deref() {
        Some(raw) if !raw.trim().is_empty() => Some(OpenDisposition::parse_wire(raw)?),
        _ => None,
    };
    let parsed_split_size = match link.split_size.as_deref() {
        Some(raw) if !raw.trim().is_empty() => Some(SplitPaneSize::parse(raw)?),
        _ => None,
    };

    let mut url = url::Url::parse("spiti://folder").ok()?;
    {
        let mut query = url.query_pairs_mut();
        query.clear();
        query.append_pair("path", folder_path);
        if let Some(rel) = link
            .relative_path
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            query.append_pair("file", rel);
        }
        if link.create_if_missing {
            query.append_pair("create", "1");
        }
        if let Some(d) = parsed_disposition {
            query.append_pair(DISPOSITION_PARAM_ID, d.wire_value());
            if d.is_split()
                && let Some(size) = parsed_split_size
            {
                query.append_pair(SPLIT_SIZE_PARAM_ID, &size.wire_value());
            }
        }
    }
    Some(url.to_string())
}

fn percent_decode_path(raw: &str) -> Option<String> {
    let bytes = raw.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' {
            let hi = (bytes.get(i + 1).copied()? as char).to_digit(16)?;
            let lo = (bytes.get(i + 2).copied()? as char).to_digit(16)?;
            out.push(((hi << 4) | lo) as u8);
            i += 3;
        } else {
            out.push(bytes[i]);
            i += 1;
        }
    }
    String::from_utf8(out).ok()
}

/// Parses an absolute file URI into a local filesystem path.
pub fn file_uri_to_path(target: &str) -> Option<PathBuf> {
    let target = target.trim();
    let (scheme, path) = target.split_once(':')?;
    if !scheme.eq_ignore_ascii_case("file")
        || !path.starts_with('/')
        || !has_valid_uri_spelling(target)
    {
        return None;
    }
    url::Url::parse(target).ok()?.to_file_path().ok()
}

/// Applies or replaces `disposition` (and optional `split-size`) query parameters on `spiti://` URIs
/// that accept them, leaving `spiti://invite`, `spiti://pair`, and non-`spiti://` URIs unchanged.
pub fn apply_spiti_uri_placement(
    uri: &str,
    disposition: OpenDisposition,
    split_size: Option<SplitPaneSize>,
) -> String {
    let Ok(mut url) = url::Url::parse(uri) else {
        return uri.to_owned();
    };
    if url.scheme() != "spiti" {
        return uri.to_owned();
    }
    if let Some(host) = url.host_str()
        && (host.eq_ignore_ascii_case("invite") || host.eq_ignore_ascii_case("pair"))
    {
        return uri.to_owned();
    }
    let existing_pairs: Vec<(String, String)> = url
        .query_pairs()
        .filter(|(k, _)| k != DISPOSITION_PARAM_ID && k != SPLIT_SIZE_PARAM_ID)
        .map(|(k, v)| (k.into_owned(), v.into_owned()))
        .collect();
    {
        let mut query = url.query_pairs_mut();
        query.clear();
        for (k, v) in existing_pairs {
            query.append_pair(&k, &v);
        }
        query.append_pair(DISPOSITION_PARAM_ID, disposition.wire_value());
        if disposition.is_split()
            && let Some(size) = split_size
        {
            query.append_pair(SPLIT_SIZE_PARAM_ID, &size.wire_value());
        }
    }
    url.to_string()
}

/// Document-local URI schemes belong to workspace or document handling.
#[uniffi::export]
pub fn workspace_link_has_document_local_scheme(target: String) -> bool {
    uri_scheme(target.trim())
        .is_some_and(|scheme| is_document_local_scheme(&scheme.to_ascii_lowercase()))
}

/// Returns the original URI spelling after validation for platform navigation.
#[uniffi::export]
pub fn workspace_link_openable_uri(target: String) -> Option<String> {
    let trimmed = target.trim();
    if !has_valid_uri_spelling(trimmed) {
        return None;
    }
    let invalid_syntax = std::cell::Cell::new(false);
    let record_violation = |violation| {
        if violation != url::SyntaxViolation::EmbeddedCredentials {
            invalid_syntax.set(true);
        }
    };
    let url = url::Url::options()
        .syntax_violation_callback(Some(&record_violation))
        .parse(trimmed)
        .ok()?;
    (!invalid_syntax.get() && !is_document_local_scheme(url.scheme())).then(|| trimmed.to_owned())
}

fn has_valid_uri_spelling(trimmed: &str) -> bool {
    if trimmed
        .chars()
        .any(|c| c.is_whitespace() || c.is_control() || c == '\\')
    {
        return false;
    }
    let bytes = trimmed.as_bytes();
    for (index, byte) in bytes.iter().enumerate() {
        if *byte == b'%'
            && !bytes
                .get(index + 1..index + 3)
                .is_some_and(|escape| escape.iter().all(u8::is_ascii_hexdigit))
        {
            return false;
        }
    }
    true
}

fn is_document_local_scheme(scheme: &str) -> bool {
    matches!(
        scheme,
        "about" | "blob" | "data" | "file" | MEMBER_REFERENCE_SCHEME | "javascript"
    )
}

pub(crate) fn uri_scheme(target: &str) -> Option<&str> {
    let (scheme, _) = target.split_once(':')?;
    let mut bytes = scheme.bytes();
    (bytes.next().is_some_and(|byte| byte.is_ascii_alphabetic())
        && bytes.all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'+' | b'-' | b'.')))
    .then_some(scheme)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn canonical_note_url_round_trips_opaque_workspace_host_and_placement() {
        let group_id = "11111111-2222-3333-4444-555555555555";
        let host = workspace_address_for_group_id(group_id.to_owned()).unwrap();
        assert_eq!(host, "g-11111111222233334444555555555555");
        assert_eq!(
            group_id_for_workspace_address(host.clone()).as_deref(),
            Some(group_id)
        );

        let link = FfiSpitiNoteDeepLink {
            workspace_address: FfiWorkspaceAddress::Opaque { host: host.clone() },
            path: "/projects/spiti/architecture".to_owned(),
            item_id: Some("item-42".to_owned()),
            disposition: Some("split-right".to_owned()),
            split_size: Some("33%".to_owned()),
        };
        let encoded = format_spiti_note_url(link.clone()).unwrap();
        assert_eq!(
            encoded,
            format!(
                "spiti://{host}/projects/spiti/architecture?item=item-42&disposition=split-right&split-size=33%25"
            )
        );
        assert_eq!(parse_spiti_note_url(encoded), Some(link));
    }

    #[test]
    fn canonical_note_url_rejects_legacy_note_query_and_display_name_hosts() {
        assert!(
            parse_spiti_note_url(
                "spiti://note?group=11111111-2222-3333-4444-555555555555&path=/inbox/a".to_owned()
            )
            .is_none()
        );
        assert!(parse_spiti_note_url("spiti://personal/inbox/a".to_owned()).is_none());
        assert!(
            parse_spiti_note_url("spiti://local/inbox/a?disposition=split_right".to_owned())
                .is_none()
        );
    }

    #[test]
    fn canonical_folder_url_distinguishes_two_local_folders_with_identical_logical_paths() {
        let link_a = FfiSpitiFolderDeepLink {
            folder_path: "/Users/pablo/Work/alpha".to_owned(),
            relative_path: Some("inbox/note".to_owned()),
            create_if_missing: false,
            disposition: Some("split-down".to_owned()),
            split_size: Some("240px".to_owned()),
        };
        let link_b = FfiSpitiFolderDeepLink {
            folder_path: "/Users/pablo/Work/beta".to_owned(),
            relative_path: Some("inbox/note".to_owned()),
            create_if_missing: false,
            disposition: Some("split-down".to_owned()),
            split_size: Some("240px".to_owned()),
        };
        let url_a = format_spiti_folder_url(link_a.clone()).unwrap();
        let url_b = format_spiti_folder_url(link_b.clone()).unwrap();
        assert_ne!(url_a, url_b);
        assert_eq!(parse_spiti_folder_url(url_a), Some(link_a));
        assert_eq!(parse_spiti_folder_url(url_b), Some(link_b));
    }

    #[test]
    fn file_uri_to_path_parses_local_file_uris_and_rejects_others() {
        assert_eq!(
            file_uri_to_path("file:///tmp/hello%20world.md"),
            Some(PathBuf::from("/tmp/hello world.md"))
        );
        assert!(file_uri_to_path("https://example.com/a").is_none());
    }
}
