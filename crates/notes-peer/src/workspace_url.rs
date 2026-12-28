//! Workspace URI recognition, canonical `spiti://` and `https://notes.f7z.io/` deep-link codec,
//! and opening validation.

use std::fmt;
use std::path::PathBuf;

use crate::placement_vocabulary::{DISPOSITION_PARAM_ID, Disposition};
use crate::property_schema::MEMBER_REFERENCE_SCHEME;

pub const LOCAL_WORKSPACE_HOST: &str = "local";
const RESERVED_HOSTS: &[&str] = &["invite", "pair", "folder", "note"];

const CAPABILITY_HTTPS_HOST: &str = "notes.f7z.io";
const INVITE_HTTPS_PATH: &str = "/invite";
const PAIR_HTTPS_PATH: &str = "/pair";
const INVITE_FRAGMENT_PREFIX: &str = "peer.";
const PAIR_FRAGMENT_PREFIX: &str = "pair.";
const MAX_INVITE_TOKEN_BYTES: usize = 2048;
const MAX_PAIR_TOKEN_BYTES: usize = 512;

const CLIPBOARD_TRIM_PUNCTUATION: &[char] = &[
    '.', ',', ';', ':', '!', '?', '(', ')', '"', '\'', '<', '>', '[', ']', '{', '}',
];

/// Canonical workspace host address encoded in `spiti://<slug>/<logical-path>`.
/// Synced groups use their lowercased ASCII workspace slug (e.g., `"personal"`, `"spitimas"`);
/// `"local"` is reserved strictly for the default unnamed local workspace.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum FfiWorkspaceAddress {
    Slug { slug: String },
    DefaultLocal,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiSpitiNoteDeepLink {
    pub workspace_address: FfiWorkspaceAddress,
    pub path: String,
    pub item_id: Option<String>,
    pub disposition: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiSpitiFolderDeepLink {
    pub folder_path: String,
    pub relative_path: Option<String>,
    pub create_if_missing: bool,
    pub disposition: Option<String>,
}

/// Dual-transport capability URL (`https://notes.f7z.io/{invite,pair}#...` or `spiti://{invite,pair}#...`).
/// Custom `Debug` redacts bearer tokens so secrets never leak into logs or error traces.
#[derive(Clone, PartialEq, Eq, uniffi::Enum)]
pub enum FfiSpitiCapabilityLink {
    GroupInvite { token: String },
    DevicePairing { token: String },
}

impl fmt::Debug for FfiSpitiCapabilityLink {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::GroupInvite { .. } => f
                .debug_struct("GroupInvite")
                .field("token", &"[redacted]")
                .finish(),
            Self::DevicePairing { .. } => f
                .debug_struct("DevicePairing")
                .field("token", &"[redacted]")
                .finish(),
        }
    }
}

/// Closed union of all Spiti-owned URIs.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum FfiSpitiUrl {
    Note { link: FfiSpitiNoteDeepLink },
    Folder { link: FfiSpitiFolderDeepLink },
    Capability { link: FfiSpitiCapabilityLink },
}

/// Three-state parse outcome distinguishing non-Spiti inputs from malformed Spiti URIs.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum FfiSpitiUrlParseResult {
    Valid { url: FfiSpitiUrl },
    InvalidSpiti,
    NotSpiti,
}

/// Converts a workspace/group display name into a lowercased ASCII slug (e.g. `"Personal"` -> `"personal"`).
pub fn slugify_workspace_name(name: &str) -> String {
    let mut out = String::new();
    let mut prev_dash = false;
    for ch in name.chars() {
        if ch.is_ascii_alphanumeric() {
            out.push(ch.to_ascii_lowercase());
            prev_dash = false;
        } else if !out.is_empty() && !prev_dash {
            out.push('-');
            prev_dash = true;
        }
    }
    while out.ends_with('-') {
        out.pop();
    }
    out
}

fn is_rejected_uuid_or_opaque_host(host: &str) -> bool {
    if let Some(hex) = host.strip_prefix("g-")
        && hex.len() == 32
        && hex.bytes().all(|b| b.is_ascii_hexdigit())
    {
        return true;
    }
    uuid::Uuid::parse_str(host).is_ok()
}

fn is_valid_workspace_slug(raw: &str) -> bool {
    let bytes = raw.as_bytes();
    if bytes.is_empty() || bytes.len() > 128 {
        return false;
    }
    if !bytes.first().is_some_and(u8::is_ascii_alphanumeric)
        || !bytes.last().is_some_and(u8::is_ascii_alphanumeric)
    {
        return false;
    }
    if !bytes
        .iter()
        .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || *b == b'-')
    {
        return false;
    }
    if raw == LOCAL_WORKSPACE_HOST
        || RESERVED_HOSTS.contains(&raw)
        || is_rejected_uuid_or_opaque_host(raw)
    {
        return false;
    }
    true
}

/// Derives the canonical workspace URI slug from a workspace/group display name.
#[uniffi::export]
pub fn workspace_slug_for_name(name: String) -> Option<String> {
    let slug = slugify_workspace_name(&name);
    is_valid_workspace_slug(&slug).then_some(slug)
}

/// Parses a canonical workspace address wire host (`"local"` or a workspace slug like `"personal"`).
#[uniffi::export]
pub fn parse_workspace_address_wire_host(raw: String) -> Option<FfiWorkspaceAddress> {
    let trimmed = raw.trim().to_ascii_lowercase();
    if trimmed.is_empty() {
        return None;
    }
    if trimmed == LOCAL_WORKSPACE_HOST {
        return Some(FfiWorkspaceAddress::DefaultLocal);
    }
    if !is_valid_workspace_slug(&trimmed) {
        return None;
    }
    Some(FfiWorkspaceAddress::Slug { slug: trimmed })
}

/// Formats a canonical workspace address wire host (`"local"` or workspace slug).
#[uniffi::export]
pub fn format_workspace_address_wire_host(address: FfiWorkspaceAddress) -> String {
    match address {
        FfiWorkspaceAddress::DefaultLocal => LOCAL_WORKSPACE_HOST.to_owned(),
        FfiWorkspaceAddress::Slug { slug } => slug.trim().to_ascii_lowercase(),
    }
}

fn is_url_safe_token(token: &str, max_bytes: usize) -> bool {
    let bytes = token.as_bytes();
    !bytes.is_empty()
        && bytes.len() <= max_bytes
        && bytes
            .iter()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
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

fn parse_disposition_query_param(url: &url::Url) -> Option<Option<String>> {
    let mut disposition: Option<Disposition> = None;

    for (key, value) in url.query_pairs() {
        if key == DISPOSITION_PARAM_ID {
            let trimmed = value.trim();
            if !trimmed.is_empty() {
                disposition = Some(Disposition::parse_wire(trimmed)?);
            }
        }
    }

    Some(disposition.map(Disposition::wire_value))
}

fn parse_spiti_note_url_inner(trimmed: &str, url: &url::Url) -> Option<FfiSpitiNoteDeepLink> {
    // Reject dot-segment traversal (`..` / `.`) before `url::Url::parse` normalizes it away.
    if let Some((_, after_scheme)) = trimmed.split_once("://") {
        let authority_and_path = after_scheme.split(['?', '#']).next().unwrap_or("");
        if let Some((_, raw_path)) = authority_and_path.split_once('/') {
            let decoded_raw = percent_decode_path(raw_path)?;
            if decoded_raw.split('/').any(|seg| seg == ".." || seg == ".") {
                return None;
            }
        }
    }
    let host = url.host_str()?.trim().to_ascii_lowercase();
    if host.is_empty() || RESERVED_HOSTS.contains(&host.as_str()) {
        return None;
    }
    let workspace_address = parse_workspace_address_wire_host(host)?;
    let decoded_path = percent_decode_path(url.path())?;
    let path = normalize_deep_link_path(&decoded_path)?;
    let disposition = parse_disposition_query_param(url)?;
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
    })
}

fn parse_spiti_folder_url_inner(url: &url::Url) -> Option<FfiSpitiFolderDeepLink> {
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
    let disposition = parse_disposition_query_param(url)?;

    Some(FfiSpitiFolderDeepLink {
        folder_path,
        relative_path,
        create_if_missing,
        disposition,
    })
}

fn parse_spiti_capability_url_inner(url: &url::Url) -> Option<FfiSpitiCapabilityLink> {
    if url.port().is_some()
        || !url.username().is_empty()
        || url.password().is_some()
        || url.query().is_some()
    {
        return None;
    }
    let fragment = url.fragment()?;
    let scheme = url.scheme();
    let host = url.host_str()?.to_ascii_lowercase();
    let path = url.path();

    let is_invite_origin =
        (scheme == "https" && host == CAPABILITY_HTTPS_HOST && path == INVITE_HTTPS_PATH)
            || (scheme == "spiti" && host == "invite" && path.is_empty());
    if is_invite_origin {
        let token = fragment.strip_prefix(INVITE_FRAGMENT_PREFIX)?;
        if !is_url_safe_token(token, MAX_INVITE_TOKEN_BYTES) {
            return None;
        }
        return Some(FfiSpitiCapabilityLink::GroupInvite {
            token: token.to_owned(),
        });
    }

    let is_pair_origin =
        (scheme == "https" && host == CAPABILITY_HTTPS_HOST && path == PAIR_HTTPS_PATH)
            || (scheme == "spiti" && host == "pair" && path.is_empty());
    if is_pair_origin {
        let token = fragment.strip_prefix(PAIR_FRAGMENT_PREFIX)?;
        if !is_url_safe_token(token, MAX_PAIR_TOKEN_BYTES) {
            return None;
        }
        return Some(FfiSpitiCapabilityLink::DevicePairing {
            token: token.to_owned(),
        });
    }

    None
}

/// Parses any Spiti-owned URI (`spiti://<host>/<path>`, `spiti://folder?...`,
/// `spiti://{invite,pair}#...`, or `https://notes.f7z.io/{invite,pair}#...`).
///
/// Returns `NotSpiti` for non-Spiti inputs, `InvalidSpiti` for malformed Spiti URIs,
/// and `Valid` for canonical Spiti URIs.
#[uniffi::export]
pub fn parse_spiti_url(raw: String) -> FfiSpitiUrlParseResult {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return FfiSpitiUrlParseResult::NotSpiti;
    }

    let is_spiti_scheme = uri_scheme(trimmed).is_some_and(|s| s.eq_ignore_ascii_case("spiti"));
    if !has_valid_uri_spelling(trimmed) {
        return if is_spiti_scheme {
            FfiSpitiUrlParseResult::InvalidSpiti
        } else {
            FfiSpitiUrlParseResult::NotSpiti
        };
    }

    let Ok(url) = url::Url::parse(trimmed) else {
        return if is_spiti_scheme {
            FfiSpitiUrlParseResult::InvalidSpiti
        } else {
            FfiSpitiUrlParseResult::NotSpiti
        };
    };

    if url.scheme() == "spiti" {
        let Some(host) = url.host_str().map(|h| h.trim().to_ascii_lowercase()) else {
            return FfiSpitiUrlParseResult::InvalidSpiti;
        };
        if host == "folder" {
            return match parse_spiti_folder_url_inner(&url) {
                Some(link) => FfiSpitiUrlParseResult::Valid {
                    url: FfiSpitiUrl::Folder { link },
                },
                None => FfiSpitiUrlParseResult::InvalidSpiti,
            };
        }
        if host == "invite" || host == "pair" {
            return match parse_spiti_capability_url_inner(&url) {
                Some(link) => FfiSpitiUrlParseResult::Valid {
                    url: FfiSpitiUrl::Capability { link },
                },
                None => FfiSpitiUrlParseResult::InvalidSpiti,
            };
        }
        return match parse_spiti_note_url_inner(trimmed, &url) {
            Some(link) => FfiSpitiUrlParseResult::Valid {
                url: FfiSpitiUrl::Note { link },
            },
            None => FfiSpitiUrlParseResult::InvalidSpiti,
        };
    }

    if url.scheme() == "https"
        && url
            .host_str()
            .is_some_and(|h| h.eq_ignore_ascii_case(CAPABILITY_HTTPS_HOST))
        && (url.path() == INVITE_HTTPS_PATH || url.path() == PAIR_HTTPS_PATH)
    {
        return match parse_spiti_capability_url_inner(&url) {
            Some(link) => FfiSpitiUrlParseResult::Valid {
                url: FfiSpitiUrl::Capability { link },
            },
            None => FfiSpitiUrlParseResult::InvalidSpiti,
        };
    }

    FfiSpitiUrlParseResult::NotSpiti
}

fn format_spiti_note_url_inner(link: &FfiSpitiNoteDeepLink) -> Option<String> {
    let host = match &link.workspace_address {
        FfiWorkspaceAddress::DefaultLocal => LOCAL_WORKSPACE_HOST.to_owned(),
        FfiWorkspaceAddress::Slug { slug } => {
            let lowered = slug.trim().to_ascii_lowercase();
            if !is_valid_workspace_slug(&lowered) {
                return None;
            }
            lowered
        }
    };
    let path = normalize_deep_link_path(&link.path)?;
    let parsed_disposition = match link.disposition.as_deref() {
        Some(raw) if !raw.trim().is_empty() => Some(Disposition::parse_wire(raw)?),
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
            query.append_pair(DISPOSITION_PARAM_ID, &d.wire_value());
        }
    }
    if url.query().is_some_and(str::is_empty) {
        url.set_query(None);
    }
    Some(url.to_string())
}

fn format_spiti_folder_url_inner(link: &FfiSpitiFolderDeepLink) -> Option<String> {
    let folder_path = link.folder_path.trim();
    if folder_path.is_empty() {
        return None;
    }
    let parsed_disposition = match link.disposition.as_deref() {
        Some(raw) if !raw.trim().is_empty() => Some(Disposition::parse_wire(raw)?),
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
            query.append_pair(DISPOSITION_PARAM_ID, &d.wire_value());
        }
    }
    Some(url.to_string())
}

fn format_spiti_capability_app_url_inner(link: &FfiSpitiCapabilityLink) -> Option<String> {
    match link {
        FfiSpitiCapabilityLink::GroupInvite { token } => {
            if !is_url_safe_token(token, MAX_INVITE_TOKEN_BYTES) {
                return None;
            }
            Some(format!("spiti://invite#{INVITE_FRAGMENT_PREFIX}{token}"))
        }
        FfiSpitiCapabilityLink::DevicePairing { token } => {
            if !is_url_safe_token(token, MAX_PAIR_TOKEN_BYTES) {
                return None;
            }
            Some(format!("spiti://pair#{PAIR_FRAGMENT_PREFIX}{token}"))
        }
    }
}

/// Formats any `FfiSpitiUrl` into its canonical `spiti://` deep link.
#[uniffi::export]
pub fn format_spiti_url(link: FfiSpitiUrl) -> Option<String> {
    match &link {
        FfiSpitiUrl::Note { link } => format_spiti_note_url_inner(link),
        FfiSpitiUrl::Folder { link } => format_spiti_folder_url_inner(link),
        FfiSpitiUrl::Capability { link } => format_spiti_capability_app_url_inner(link),
    }
}

/// Formats a capability link into its canonical `https://notes.f7z.io/{invite,pair}#...` handoff URL.
#[uniffi::export]
pub fn format_spiti_capability_https_url(link: FfiSpitiCapabilityLink) -> Option<String> {
    match &link {
        FfiSpitiCapabilityLink::GroupInvite { token } => {
            if !is_url_safe_token(token, MAX_INVITE_TOKEN_BYTES) {
                return None;
            }
            Some(format!(
                "https://{CAPABILITY_HTTPS_HOST}{INVITE_HTTPS_PATH}#{INVITE_FRAGMENT_PREFIX}{token}"
            ))
        }
        FfiSpitiCapabilityLink::DevicePairing { token } => {
            if !is_url_safe_token(token, MAX_PAIR_TOKEN_BYTES) {
                return None;
            }
            Some(format!(
                "https://{CAPABILITY_HTTPS_HOST}{PAIR_HTTPS_PATH}#{PAIR_FRAGMENT_PREFIX}{token}"
            ))
        }
    }
}

/// Extracts the first valid Spiti invite or device-pairing URL from pasted/clipboard text.
#[uniffi::export]
pub fn extract_spiti_capability_url(raw_text: String) -> Option<String> {
    let trimmed = raw_text.trim();
    if trimmed.is_empty() {
        return None;
    }
    if matches!(
        parse_spiti_url(trimmed.to_owned()),
        FfiSpitiUrlParseResult::Valid {
            url: FfiSpitiUrl::Capability { .. }
        }
    ) {
        return Some(trimmed.to_owned());
    }
    for token in trimmed.split_whitespace() {
        let cleaned = token.trim_matches(CLIPBOARD_TRIM_PUNCTUATION);
        if !cleaned.is_empty()
            && matches!(
                parse_spiti_url(cleaned.to_owned()),
                FfiSpitiUrlParseResult::Valid {
                    url: FfiSpitiUrl::Capability { .. }
                }
            )
        {
            return Some(cleaned.to_owned());
        }
    }
    None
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

/// Applies or replaces the `disposition` query parameter on `spiti://` note and folder URIs.
/// Leaves capability links and non-Spiti URIs unchanged, and rejects malformed `spiti://` URIs.
pub fn apply_spiti_uri_placement(uri: &str, disposition: Disposition) -> Result<String, String> {
    let wire_disposition = Some(disposition.wire_value());

    match parse_spiti_url(uri.to_owned()) {
        FfiSpitiUrlParseResult::Valid {
            url: FfiSpitiUrl::Note { mut link },
        } => {
            link.disposition = wire_disposition;
            format_spiti_url(FfiSpitiUrl::Note { link })
                .ok_or_else(|| "could not format spiti:// note URL".to_owned())
        }
        FfiSpitiUrlParseResult::Valid {
            url: FfiSpitiUrl::Folder { mut link },
        } => {
            link.disposition = wire_disposition;
            format_spiti_url(FfiSpitiUrl::Folder { link })
                .ok_or_else(|| "could not format spiti:// folder URL".to_owned())
        }
        FfiSpitiUrlParseResult::Valid {
            url: FfiSpitiUrl::Capability { .. },
        }
        | FfiSpitiUrlParseResult::NotSpiti => Ok(uri.to_owned()),
        FfiSpitiUrlParseResult::InvalidSpiti => Err(format!("invalid Spiti URI: {uri:?}")),
    }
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
    fn canonical_note_url_round_trips_workspace_slug_and_placement() {
        let slug = workspace_slug_for_name("Personal".to_owned()).unwrap();
        assert_eq!(slug, "personal");
        assert_eq!(
            parse_workspace_address_wire_host("LOCAL".to_owned()),
            Some(FfiWorkspaceAddress::DefaultLocal)
        );
        assert_eq!(
            format_workspace_address_wire_host(FfiWorkspaceAddress::DefaultLocal),
            "local"
        );

        let link = FfiSpitiNoteDeepLink {
            workspace_address: FfiWorkspaceAddress::Slug { slug: slug.clone() },
            path: "/projects/spiti/architecture".to_owned(),
            item_id: Some("item-42".to_owned()),
            disposition: Some("split-right:33%".to_owned()),
        };
        let encoded = format_spiti_url(FfiSpitiUrl::Note { link: link.clone() }).unwrap();
        assert_eq!(
            encoded,
            "spiti://personal/projects/spiti/architecture?item=item-42&disposition=split-right%3A33%25"
        );
        assert_eq!(
            parse_spiti_url(encoded),
            FfiSpitiUrlParseResult::Valid {
                url: FfiSpitiUrl::Note { link }
            }
        );
    }

    #[test]
    fn canonical_note_url_rejects_legacy_note_query_and_opaque_uuid_hosts() {
        assert_eq!(
            parse_spiti_url(
                "spiti://note?group=11111111-2222-3333-4444-555555555555&path=/inbox/a".to_owned()
            ),
            FfiSpitiUrlParseResult::InvalidSpiti
        );
        assert_eq!(
            parse_spiti_url("spiti://g-11111111222233334444555555555555/inbox/a".to_owned()),
            FfiSpitiUrlParseResult::InvalidSpiti
        );
        assert_eq!(
            parse_spiti_url("spiti://11111111-2222-3333-4444-555555555555/inbox/a".to_owned()),
            FfiSpitiUrlParseResult::InvalidSpiti
        );
        assert_eq!(
            parse_spiti_url("spiti://local/inbox/a?disposition=split_right".to_owned()),
            FfiSpitiUrlParseResult::InvalidSpiti
        );
        assert_eq!(
            parse_spiti_url("spiti://local/inbox/a?disposition=new-tab:33%25".to_owned()),
            FfiSpitiUrlParseResult::InvalidSpiti
        );
        assert_eq!(
            parse_spiti_url("spiti://local/inbox/a?disposition=split-right:".to_owned()),
            FfiSpitiUrlParseResult::InvalidSpiti
        );
        assert_eq!(
            parse_spiti_url("https://example.com/inbox/a".to_owned()),
            FfiSpitiUrlParseResult::NotSpiti
        );
    }

    #[test]
    fn canonical_folder_url_distinguishes_two_local_folders_with_identical_logical_paths() {
        let link_a = FfiSpitiFolderDeepLink {
            folder_path: "/Users/pablo/Work/alpha".to_owned(),
            relative_path: Some("inbox/note".to_owned()),
            create_if_missing: false,
            disposition: Some("split-down:240px".to_owned()),
        };
        let link_b = FfiSpitiFolderDeepLink {
            folder_path: "/Users/pablo/Work/beta".to_owned(),
            relative_path: Some("inbox/note".to_owned()),
            create_if_missing: false,
            disposition: Some("split-down:240px".to_owned()),
        };
        let url_a = format_spiti_url(FfiSpitiUrl::Folder {
            link: link_a.clone(),
        })
        .unwrap();
        let url_b = format_spiti_url(FfiSpitiUrl::Folder {
            link: link_b.clone(),
        })
        .unwrap();
        assert_ne!(url_a, url_b);
        assert_eq!(
            parse_spiti_url(url_a),
            FfiSpitiUrlParseResult::Valid {
                url: FfiSpitiUrl::Folder { link: link_a }
            }
        );
        assert_eq!(
            parse_spiti_url(url_b),
            FfiSpitiUrlParseResult::Valid {
                url: FfiSpitiUrl::Folder { link: link_b }
            }
        );
    }

    #[test]
    fn capability_links_round_trip_and_redact_debug() {
        let invite = FfiSpitiCapabilityLink::GroupInvite {
            token: "abc123_XYZ-9".to_owned(),
        };
        assert!(!format!("{invite:?}").contains("abc123_XYZ-9"));
        assert!(format!("{invite:?}").contains("[redacted]"));

        let https = format_spiti_capability_https_url(invite.clone()).unwrap();
        assert_eq!(https, "https://notes.f7z.io/invite#peer.abc123_XYZ-9");
        let app = format_spiti_url(FfiSpitiUrl::Capability {
            link: invite.clone(),
        })
        .unwrap();
        assert_eq!(app, "spiti://invite#peer.abc123_XYZ-9");

        assert_eq!(
            parse_spiti_url(https),
            FfiSpitiUrlParseResult::Valid {
                url: FfiSpitiUrl::Capability {
                    link: invite.clone()
                }
            }
        );
        assert_eq!(
            parse_spiti_url(app),
            FfiSpitiUrlParseResult::Valid {
                url: FfiSpitiUrl::Capability { link: invite }
            }
        );
        assert_eq!(
            parse_spiti_url("https://notes.f7z.io/invite?extra=1#peer.abc123".to_owned()),
            FfiSpitiUrlParseResult::InvalidSpiti
        );
        assert_eq!(
            parse_spiti_url("https://evil.example/invite#peer.abc123".to_owned()),
            FfiSpitiUrlParseResult::NotSpiti
        );
    }

    #[test]
    fn apply_spiti_uri_placement_rejects_invalid_spiti_uris() {
        assert!(
            apply_spiti_uri_placement(
                "spiti://g-11111111222233334444555555555555/foo",
                Disposition::NewTab
            )
            .is_err()
        );
        assert_eq!(
            apply_spiti_uri_placement("spiti://invite#peer.abc123", Disposition::NewTab).unwrap(),
            "spiti://invite#peer.abc123"
        );
        assert_eq!(
            apply_spiti_uri_placement("https://example.com/docs", Disposition::NewTab).unwrap(),
            "https://example.com/docs"
        );
    }

    #[test]
    fn file_uri_to_path_parses_local_file_uris_and_rejects_others() {
        assert_eq!(
            file_uri_to_path("file:///tmp/hello%20world.md"),
            Some(PathBuf::from("/tmp/hello world.md"))
        );
        assert!(file_uri_to_path("https://example.com/a").is_none());
    }

    #[test]
    fn split_pane_size_wire_value_round_trips_extreme_valid_sizes() {
        use crate::placement_vocabulary::{SplitDirection, SplitPaneSize};

        for raw in [
            "33%", "1%", "99%", "99.999%", "0.001%", "0.4px", "0.999px", "360px", "360.5px",
            "0.00004", "0.999999", "1e-12",
        ] {
            let parsed =
                SplitPaneSize::parse(raw).unwrap_or_else(|| panic!("failed to parse {raw}"));
            let wire = parsed.wire_value();
            assert!(
                !matches!(wire.as_str(), "0%" | "100%" | "0px" | "0"),
                "wire_value({raw}) emitted invalid token {wire}"
            );
            let reparsed = SplitPaneSize::parse(&wire)
                .unwrap_or_else(|| panic!("wire_value({raw})={wire} failed to re-parse"));
            assert_eq!(parsed, reparsed, "round-trip mismatch for {raw} via {wire}");

            let disp = Disposition::Split {
                direction: SplitDirection::Right,
                size: Some(parsed),
            };
            let disp_wire = disp.wire_value();
            assert_eq!(
                Disposition::parse_wire(&disp_wire),
                Some(disp),
                "Disposition round-trip failed for {raw} via {disp_wire}"
            );
        }
    }
}
