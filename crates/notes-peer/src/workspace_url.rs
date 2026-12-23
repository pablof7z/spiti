//! Workspace URI recognition and opening validation.

use std::path::PathBuf;

use crate::property_schema::MEMBER_REFERENCE_SCHEME;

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

/// Applies or replaces the `disposition` query parameter on `spiti://` URIs that accept it,
/// leaving `spiti://invite`, `spiti://pair`, and non-`spiti://` URIs unchanged.
pub fn apply_spiti_uri_disposition(uri: &str, disposition: &str) -> String {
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
        .filter(|(k, _)| k != "disposition")
        .map(|(k, v)| (k.into_owned(), v.into_owned()))
        .collect();
    {
        let mut query = url.query_pairs_mut();
        query.clear();
        for (k, v) in existing_pairs {
            query.append_pair(&k, &v);
        }
        query.append_pair("disposition", disposition);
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
    // The URL parser does not report malformed escapes in every component.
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
    fn file_uri_to_path_parses_local_file_uris_and_rejects_others() {
        assert_eq!(
            file_uri_to_path("file:///tmp/hello%20world.md"),
            Some(PathBuf::from("/tmp/hello world.md"))
        );
        assert_eq!(
            file_uri_to_path("  file:///Users/alice/notes  "),
            Some(PathBuf::from("/Users/alice/notes"))
        );
        assert_eq!(
            file_uri_to_path("file://localhost/tmp/note%201.md"),
            Some(PathBuf::from("/tmp/note 1.md"))
        );
        assert_eq!(
            file_uri_to_path("file:/tmp/note%201.md"),
            Some(PathBuf::from("/tmp/note 1.md"))
        );
        assert_eq!(file_uri_to_path("https://example.com"), None);
        assert_eq!(file_uri_to_path("spiti://personal/projects"), None);
        assert_eq!(file_uri_to_path("/tmp/not-a-uri"), None);
        for malformed in [
            "file:///tmp/bad%escape.md",
            "file:///tmp/bad name.md",
            "file:relative.md",
        ] {
            assert_eq!(file_uri_to_path(malformed), None, "{malformed}");
        }
    }

    #[test]
    fn workspace_link_openable_uri_accepts_openable_schemes_and_rejects_local_schemes() {
        for valid in [
            "spiti://personal/projects/spiti",
            "https://example.com/docs?q=1#top",
            "mosaico://channel/household",
            "mailto:alice@example.com",
            "tel:+15551234567",
        ] {
            assert_eq!(
                workspace_link_openable_uri(valid.to_owned()).as_deref(),
                Some(valid),
                "expected {valid} to be openable"
            );
        }

        for rejected in [
            "javascript:alert(1)",
            "data:text/html,<h1>hi</h1>",
            "blob:https://example.com/123",
            "about:blank",
            "file:///tmp/notes",
            "not a uri",
        ] {
            assert_eq!(
                workspace_link_openable_uri(rejected.to_owned()),
                None,
                "expected {rejected} to be rejected"
            );
        }
    }

    #[test]
    fn apply_spiti_uri_disposition_updates_only_non_invite_pair_spiti_uris() {
        assert_eq!(
            apply_spiti_uri_disposition("spiti://personal/projects/spiti", "new-tab"),
            "spiti://personal/projects/spiti?disposition=new-tab"
        );
        assert_eq!(
            apply_spiti_uri_disposition(
                "spiti://personal/projects/spiti?item=abc&disposition=split-left#frag",
                "new-window"
            ),
            "spiti://personal/projects/spiti?item=abc&disposition=new-window#frag"
        );
        assert_eq!(
            apply_spiti_uri_disposition("spiti://invite#token123", "new-tab"),
            "spiti://invite#token123"
        );
        assert_eq!(
            apply_spiti_uri_disposition("spiti://pair#pair.xyz", "new-tab"),
            "spiti://pair#pair.xyz"
        );
        assert_eq!(
            apply_spiti_uri_disposition("https://example.com/page", "new-tab"),
            "https://example.com/page"
        );
    }
}
