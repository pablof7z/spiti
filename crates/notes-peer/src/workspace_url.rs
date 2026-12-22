//! Workspace URI recognition, address-entry precedence, and opening validation.

use crate::property_schema::MEMBER_REFERENCE_SCHEME;

/// Recognizes the scheme of an absolute URI without deciding whether it can be opened.
#[uniffi::export]
pub fn workspace_link_has_uri_scheme(target: String) -> bool {
    has_uri_scheme(target.trim())
}

/// These established schemes take precedence over a host-and-port interpretation.
#[uniffi::export]
pub fn workspace_link_has_reserved_uri_scheme(target: String) -> bool {
    uri_scheme(target.trim()).is_some_and(|scheme| {
        let scheme = scheme.to_ascii_lowercase();
        is_document_local_scheme(&scheme)
            || matches!(
                scheme.as_str(),
                "http" | "https" | "mailto" | "tel" | "sms" | "ftp" | "ssh"
            )
    })
}

/// Returns the original URI spelling after validation for platform navigation.
#[uniffi::export]
pub fn workspace_link_openable_uri(target: String) -> Option<String> {
    let trimmed = target.trim();
    if trimmed
        .chars()
        .any(|c| c.is_whitespace() || c.is_control() || c == '\\')
    {
        return None;
    }
    // The URL parser does not report malformed escapes in every component.
    let bytes = trimmed.as_bytes();
    for (index, byte) in bytes.iter().enumerate() {
        if *byte == b'%'
            && !bytes
                .get(index + 1..index + 3)
                .is_some_and(|escape| escape.iter().all(u8::is_ascii_hexdigit))
        {
            return None;
        }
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

fn is_document_local_scheme(scheme: &str) -> bool {
    matches!(
        scheme,
        "about" | "blob" | "data" | "file" | MEMBER_REFERENCE_SCHEME | "javascript"
    )
}

pub(crate) fn has_uri_scheme(target: &str) -> bool {
    uri_scheme(target).is_some()
}

fn uri_scheme(target: &str) -> Option<&str> {
    let (scheme, _) = target.split_once(':')?;
    let mut bytes = scheme.bytes();
    (bytes.next().is_some_and(|byte| byte.is_ascii_alphabetic())
        && bytes.all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'+' | b'-' | b'.')))
    .then_some(scheme)
}
