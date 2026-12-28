use std::{
    fs::{self, File},
    io::{Read, Write},
    path::{Path, PathBuf},
    sync::atomic::{AtomicU64, Ordering},
};

use rustix::{
    fs::{self as rfs, Mode, OFlags},
    io::Errno,
};

/// Default ignore rules seeded into `~/.spiti/ignore` when no global ignore file exists.
pub const DEFAULT_IGNORE_CONTENT: &str = "\
# Spiti+ default ignore rules for local directory workspaces.
# Standard gitignore syntax. Edit freely; layered with each folder's .gitignore.
node_modules/
target/
build/
.build/
DerivedData/
dist/
out/
.next/
.nuxt/
.venv/
venv/
__pycache__/
.tox/
.pytest_cache/
.mypy_cache/
.ruff_cache/
.gradle/
.bazel/
bazel-*/
vendor/
Pods/
Carthage/
.turbo/
.cache/
coverage/
*.xcresult/
";

const MAX_IGNORE_FILE_BYTES: usize = 512 * 1024;
static IGNORE_SEED_SEQUENCE: AtomicU64 = AtomicU64::new(0);

/// Returns the default global ignore file path (`~/.spiti/ignore`, or `SPITI_IGNORE_FILE` if set).
pub fn default_global_ignore_path() -> Option<PathBuf> {
    if let Ok(override_path) = std::env::var("SPITI_IGNORE_FILE") {
        let trimmed = override_path.trim();
        if !trimmed.is_empty() {
            return Some(PathBuf::from(trimmed));
        }
    }
    let home = std::env::var_os("HOME").filter(|value| !value.is_empty())?;
    Some(PathBuf::from(home).join(".spiti").join("ignore"))
}

/// Ensures the global ignore file exists with `DEFAULT_IGNORE_CONTENT` (creating parent
/// directories and seeding atomically only when missing). Call on workspace open/init,
/// never on read/query paths.
pub fn ensure_global_ignore_seeded(path: Option<&Path>) {
    let default_path = if path.is_none() {
        default_global_ignore_path()
    } else {
        None
    };
    let Some(path) = path.or(default_path.as_deref()) else {
        return;
    };
    if path.exists() {
        return;
    }
    if let Some(parent) = path.parent() {
        let _ = fs::create_dir_all(parent);
    }
    seed_global_ignore_atomically(path);
}

/// Reads the global ignore file strictly read-only, falling back to `DEFAULT_IGNORE_CONTENT`
/// in memory if the file does not exist or cannot be read.
pub fn load_global_ignore(path: Option<&Path>) -> String {
    let Some(path) = path else {
        return DEFAULT_IGNORE_CONTENT.to_owned();
    };
    fs::read_to_string(path).unwrap_or_else(|_| DEFAULT_IGNORE_CONTENT.to_owned())
}

/// Publishes complete default contents with create-only semantics. Writing the
/// destination directly lets a concurrent opener observe an empty/partial file.
fn seed_global_ignore_atomically(path: &Path) {
    let Some(parent) = path.parent() else {
        return;
    };
    let sequence = IGNORE_SEED_SEQUENCE.fetch_add(1, Ordering::Relaxed);
    let temporary = parent.join(format!(
        ".spiti-ignore-seed-{}-{sequence}",
        std::process::id()
    ));
    let seeded = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&temporary)
        .and_then(|mut file| file.write_all(DEFAULT_IGNORE_CONTENT.as_bytes()))
        .and_then(|()| fs::hard_link(&temporary, path));
    let _ = fs::remove_file(&temporary);
    // An existing destination won the race; other errors are non-fatal because
    // the caller falls back to in-memory defaults if the final read fails.
    let _ = seeded;
}

#[derive(Clone, Debug)]
struct IgnoreRule {
    negated: bool,
    dir_only: bool,
    anchored: bool,
    pattern: String,
    /// Directory prefix ("" for root/global, or "a/b/" for nested `.gitignore`).
    base_prefix: String,
}

/// Layered gitignore-style matcher supporting global rules (`~/.spiti/ignore`) and
/// nested `.gitignore` files encountered while walking a directory tree.
#[derive(Clone, Debug, Default)]
pub struct IgnoreStack {
    rules: Vec<IgnoreRule>,
}

impl IgnoreStack {
    /// Creates an ignore stack seeded from the global ignore file (`~/.spiti/ignore`
    /// or an explicit override path).
    pub fn from_global(global_ignore_override: Option<&Path>) -> Self {
        let default_path = if global_ignore_override.is_none() {
            default_global_ignore_path()
        } else {
            None
        };
        let path = global_ignore_override.or(default_path.as_deref());
        let content = load_global_ignore(path);
        let mut stack = Self::default();
        stack.push_rules("", &content);
        stack
    }

    /// Creates an ignore stack with explicit raw global rule text (useful for tests).
    pub fn from_raw_global(content: &str) -> Self {
        let mut stack = Self::default();
        stack.push_rules("", content);
        stack
    }

    /// Reads `.gitignore` from an open directory file descriptor (never following symlinks)
    /// and pushes its rules scoped to `dir_prefix` ("" for root, or `"sub/dir/"`).
    /// Returns the previous rule count so callers can truncate when leaving the directory.
    pub fn push_dir_gitignore(&mut self, directory: &File, dir_prefix: &str) -> usize {
        let checkpoint = self.rules.len();
        if let Some(content) = read_gitignore_nofollow(directory) {
            self.push_rules(dir_prefix, &content);
        }
        checkpoint
    }

    /// Restores the stack to a checkpoint returned by `push_dir_gitignore`.
    pub fn pop_to(&mut self, checkpoint: usize) {
        self.rules.truncate(checkpoint);
    }

    /// Parses and appends gitignore lines scoped to `base_prefix` ("" or `"sub/dir/"`).
    pub fn push_rules(&mut self, base_prefix: &str, content: &str) {
        for raw_line in content.lines() {
            if let Some(rule) = parse_rule(base_prefix, raw_line) {
                self.rules.push(rule);
            }
        }
    }

    /// Returns `true` if `rel_path` (relative to workspace root, `/` separated, no leading `/`)
    /// is ignored according to the currently stacked rules.
    pub fn is_ignored(&self, rel_path: &str, is_dir: bool) -> bool {
        let rel_path = rel_path.trim_matches('/');
        if rel_path.is_empty() {
            return false;
        }
        let mut ignored = false;
        for rule in &self.rules {
            if rule.dir_only && !is_dir {
                continue;
            }
            let scoped = if rule.base_prefix.is_empty() {
                rel_path
            } else if let Some(rest) = rel_path.strip_prefix(&rule.base_prefix) {
                rest
            } else {
                continue;
            };
            if scoped.is_empty() {
                continue;
            }
            if rule_matches(rule, scoped) {
                ignored = !rule.negated;
            }
        }
        ignored
    }
}

fn read_gitignore_nofollow(directory: &File) -> Option<String> {
    let fd = match rfs::openat(
        directory,
        ".gitignore",
        OFlags::RDONLY | OFlags::NONBLOCK | OFlags::NOFOLLOW | OFlags::CLOEXEC,
        Mode::empty(),
    ) {
        Ok(fd) => fd,
        Err(Errno::NOENT | Errno::LOOP | Errno::NOTDIR | Errno::ACCESS) => return None,
        Err(_) => return None,
    };
    let file = File::from(fd);
    if !file.metadata().ok()?.is_file() {
        return None;
    }
    let mut text = String::new();
    file.take(MAX_IGNORE_FILE_BYTES as u64)
        .read_to_string(&mut text)
        .ok()?;
    Some(text)
}

fn parse_rule(base_prefix: &str, raw_line: &str) -> Option<IgnoreRule> {
    // Strip trailing '\r' (CRLF) and unescaped trailing spaces.
    let line = raw_line.strip_suffix('\r').unwrap_or(raw_line);
    let line = trim_unescaped_trailing_spaces(line);
    if line.is_empty() || line.starts_with('#') {
        return None;
    }

    let (negated, rest) = if let Some(stripped) = line.strip_prefix('!') {
        (true, stripped)
    } else {
        (false, line)
    };
    let rest = if rest.starts_with("\\#") || rest.starts_with("\\!") {
        &rest[1..]
    } else {
        rest
    };
    if rest.is_empty() {
        return None;
    }

    let (dir_only, rest) = if let Some(stripped) = rest.strip_suffix('/') {
        (true, stripped)
    } else {
        (false, rest)
    };
    if rest.is_empty() {
        return None;
    }

    let (leading_slash, rest) = if let Some(stripped) = rest.strip_prefix('/') {
        (true, stripped)
    } else {
        (false, rest)
    };
    if rest.is_empty() {
        return None;
    }

    // In gitignore semantics, a pattern containing a `/` (other than a trailing `/`)
    // is anchored to the directory containing the `.gitignore`.
    let anchored = leading_slash || rest.contains('/');

    Some(IgnoreRule {
        negated,
        dir_only,
        anchored,
        pattern: rest.to_owned(),
        base_prefix: base_prefix.to_owned(),
    })
}

fn trim_unescaped_trailing_spaces(line: &str) -> &str {
    let bytes = line.as_bytes();
    let mut end = bytes.len();
    while end > 0 && bytes[end - 1] == b' ' {
        if end >= 2 && bytes[end - 2] == b'\\' {
            break;
        }
        end -= 1;
    }
    &line[..end]
}

fn rule_matches(rule: &IgnoreRule, scoped_path: &str) -> bool {
    if rule.anchored {
        glob_match(&rule.pattern, scoped_path)
    } else {
        // Match against the basename, or against the full path if `**` is used.
        let basename = scoped_path
            .rsplit_once('/')
            .map_or(scoped_path, |(_, name)| name);
        glob_match(&rule.pattern, basename)
    }
}

/// Gitignore-compatible glob matcher supporting `*` (non-`/`), `?` (non-`/`),
/// `**` (any path segments including zero), `[abc]`/`[!abc]`/`[a-z]`, and `\` escapes.
fn glob_match(pattern: &str, text: &str) -> bool {
    let pat: Vec<char> = pattern.chars().collect();
    let txt: Vec<char> = text.chars().collect();
    glob_match_slice(&pat, &txt)
}

fn glob_match_slice(pat: &[char], txt: &[char]) -> bool {
    if pat.is_empty() {
        return txt.is_empty();
    }

    // Handle `**` wildcards.
    if pat.len() >= 2 && pat[0] == '*' && pat[1] == '*' {
        // Collapse consecutive `*` runs.
        let mut next = 2;
        while next < pat.len() && pat[next] == '*' {
            next += 1;
        }
        // `**/rest` matches zero or more leading directories (including `rest` at root).
        if next < pat.len() && pat[next] == '/' {
            let after_slash = &pat[next + 1..];
            if glob_match_slice(after_slash, txt) {
                return true;
            }
            for i in 0..txt.len() {
                if txt[i] == '/' && glob_match_slice(after_slash, &txt[i + 1..]) {
                    return true;
                }
            }
            return false;
        }
        // Trailing `**` or `**foo` matches any sequence including `/`.
        let rest = &pat[next..];
        if rest.is_empty() {
            return true;
        }
        for i in 0..=txt.len() {
            if glob_match_slice(rest, &txt[i..]) {
                return true;
            }
        }
        return false;
    }

    match pat[0] {
        '*' => {
            // Single `*` matches zero or more non-`/` characters.
            let rest = &pat[1..];
            for i in 0..=txt.len() {
                if i > 0 && txt[i - 1] == '/' {
                    break;
                }
                if glob_match_slice(rest, &txt[i..]) {
                    return true;
                }
            }
            false
        }
        '?' => !txt.is_empty() && txt[0] != '/' && glob_match_slice(&pat[1..], &txt[1..]),
        '\\' if pat.len() >= 2 => {
            !txt.is_empty() && txt[0] == pat[1] && glob_match_slice(&pat[2..], &txt[1..])
        }
        '[' => {
            if txt.is_empty() || txt[0] == '/' {
                return false;
            }
            if let Some((matched, consumed)) = match_char_class(&pat[1..], txt[0]) {
                matched && glob_match_slice(&pat[1 + consumed..], &txt[1..])
            } else {
                // Malformed `[` — treat literally.
                txt[0] == '[' && glob_match_slice(&pat[1..], &txt[1..])
            }
        }
        ch => !txt.is_empty() && txt[0] == ch && glob_match_slice(&pat[1..], &txt[1..]),
    }
}

fn match_char_class(pat: &[char], ch: char) -> Option<(bool, usize)> {
    let mut i = 0;
    let negated = if i < pat.len() && (pat[i] == '!' || pat[i] == '^') {
        i += 1;
        true
    } else {
        false
    };
    let mut matched = false;
    let start = i;
    while i < pat.len() {
        if pat[i] == ']' && i > start {
            return Some((if negated { !matched } else { matched }, i + 1));
        }
        let c = pat[i];
        if i + 2 < pat.len() && pat[i + 1] == '-' && pat[i + 2] != ']' {
            let end = pat[i + 2];
            if c <= ch && ch <= end {
                matched = true;
            }
            i += 3;
        } else {
            if c == ch {
                matched = true;
            }
            i += 1;
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{Arc, Barrier};

    #[test]
    fn default_rules_ignore_common_build_dirs_and_keep_notes() {
        let stack = IgnoreStack::from_raw_global(DEFAULT_IGNORE_CONTENT);
        assert!(stack.is_ignored("node_modules", true));
        assert!(stack.is_ignored("apps/web/node_modules", true));
        assert!(stack.is_ignored("target", true));
        assert!(stack.is_ignored("bazel-out", true));
        assert!(stack.is_ignored("DerivedData", true));
        assert!(stack.is_ignored("foo.xcresult", true));
        assert!(!stack.is_ignored("README.md", false));
        assert!(!stack.is_ignored("docs/architecture.md", false));
        // Directory-only rule `build/` does not ignore a regular file named `build`.
        assert!(!stack.is_ignored("build", false));
        assert!(stack.is_ignored("build", true));
    }

    #[test]
    fn concurrent_first_openers_only_observe_complete_default_rules() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("ignore");
        let barrier = Arc::new(Barrier::new(24));
        let readers = (0..24)
            .map(|_| {
                let path = path.clone();
                let barrier = Arc::clone(&barrier);
                std::thread::spawn(move || {
                    barrier.wait();
                    ensure_global_ignore_seeded(Some(&path));
                    load_global_ignore(Some(&path))
                })
            })
            .collect::<Vec<_>>();

        for reader in readers {
            assert_eq!(reader.join().unwrap(), DEFAULT_IGNORE_CONTENT);
        }
        assert_eq!(fs::read_to_string(path).unwrap(), DEFAULT_IGNORE_CONTENT);
    }

    #[test]
    fn nested_gitignore_and_negation_layer_correctly() {
        let mut stack = IgnoreStack::from_raw_global("*.log\ngenerated/\n");
        stack.push_rules("", "docs/secret.md\n!important.log\n");
        stack.push_rules("sub/", "*.tmp\n!keep.tmp\n/only-here.md\n");

        assert!(stack.is_ignored("app.log", false));
        assert!(!stack.is_ignored("important.log", false));
        assert!(stack.is_ignored("docs/secret.md", false));
        assert!(!stack.is_ignored("other/docs/secret.md", false));
        assert!(stack.is_ignored("sub/a.tmp", false));
        assert!(!stack.is_ignored("sub/keep.tmp", false));
        assert!(stack.is_ignored("sub/only-here.md", false));
        assert!(!stack.is_ignored("sub/nested/only-here.md", false));
        assert!(!stack.is_ignored("root.tmp", false));
    }

    #[test]
    fn double_star_and_char_classes_match() {
        let stack = IgnoreStack::from_raw_global("**/cache/**\ndraft-[0-9].md\n");
        assert!(stack.is_ignored("cache/a.md", false));
        assert!(stack.is_ignored("a/b/cache/c/d.md", false));
        assert!(stack.is_ignored("draft-3.md", false));
        assert!(!stack.is_ignored("draft-a.md", false));
    }
}
