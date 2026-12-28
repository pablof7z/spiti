use anyhow::Result;

/// The changed part of one exact Markdown replacement. Offsets are UTF-8 bytes.
#[derive(Clone, Debug)]
pub(super) struct NoteSplice {
    start: usize,
    remove: usize,
    insert: String,
}

impl NoteSplice {
    pub(crate) fn for_replacement(start: usize, old: &str, new: &str) -> Vec<Self> {
        if let Some(after) = new.strip_prefix(old) {
            return vec![Self {
                start: start + old.len(),
                remove: 0,
                insert: after.into(),
            }];
        }
        if let Some(before) = new.strip_suffix(old) {
            return vec![Self {
                start,
                remove: 0,
                insert: before.into(),
            }];
        }
        let mut matches = new.match_indices(old);
        if let Some((offset, _)) = matches.next()
            && matches.next().is_none()
        {
            return vec![
                Self {
                    start: start + old.len(),
                    remove: 0,
                    insert: new[offset + old.len()..].into(),
                },
                Self {
                    start,
                    remove: 0,
                    insert: new[..offset].into(),
                },
            ];
        }

        // Preserve the matched suffix first for a replacement with no intact anchor. With `--replace anchor 'new anchor'`,
        // all of the original anchor remains old text even if it shares a prefix
        // with the insertion. A concurrent delete can then remove the anchor
        // without deleting part of the insertion.
        let suffix: usize = old
            .chars()
            .rev()
            .zip(new.chars().rev())
            .take_while(|(a, b)| a == b)
            .map(|(ch, _)| ch.len_utf8())
            .sum();
        let old = &old[..old.len() - suffix];
        let new = &new[..new.len() - suffix];
        let prefix: usize = old
            .chars()
            .zip(new.chars())
            .take_while(|(a, b)| a == b)
            .map(|(ch, _)| ch.len_utf8())
            .sum();
        vec![Self {
            start: start + prefix,
            remove: old.len() - prefix,
            insert: new[prefix..].into(),
        }]
    }

    pub(crate) fn apply(&self, text: &loro::LoroText) -> Result<()> {
        if self.remove != 0 {
            text.delete_utf8(self.start, self.remove)?;
        }
        if !self.insert.is_empty() {
            text.insert_utf8(self.start, &self.insert)?;
        }
        Ok(())
    }
}

/// A caller-specified target in the unmodified Markdown, in UTF-8 bytes.
#[derive(Clone, Debug)]
pub(crate) struct LocatedReplacement {
    pub start: usize,
    pub old: String,
    pub new: String,
}

impl LocatedReplacement {
    pub fn end(&self) -> usize {
        self.start + self.old.len()
    }

    pub fn right_to_left(batch: &[Self]) -> Vec<&Self> {
        let mut ordered: Vec<_> = batch.iter().collect();
        ordered.sort_unstable_by_key(|r| std::cmp::Reverse(r.start));
        ordered
    }
}

#[derive(Clone, Debug)]
pub(crate) enum NoteEdit {
    Markdown(String),
    Header(Vec<NoteSplice>),
    Replacements(Vec<LocatedReplacement>),
}

impl NoteEdit {
    pub fn from_markdown_change(before: &str, after: &str) -> Self {
        let body = editor_body(before);
        if editor_body(after) == body {
            let old = &before[..before.len() - body.len()];
            let new = &after[..after.len() - body.len()];
            return Self::Header(NoteSplice::for_replacement(0, old, new));
        }
        Self::Markdown(after.into())
    }

    pub fn body_replacements(edits: &[Self]) -> Option<&[LocatedReplacement]> {
        match edits {
            [Self::Replacements(batch), rest @ ..]
                if rest.iter().all(|edit| matches!(edit, Self::Header(_))) =>
            {
                Some(batch)
            }
            _ => None,
        }
    }
}

pub(crate) fn editor_body(markdown: &str) -> String {
    match notes_peer::markdown::editor_frontmatter(markdown.into()) {
        notes_peer::markdown::EditorFrontmatter::Parsed { body, .. }
        | notes_peer::markdown::EditorFrontmatter::Absent { body, .. } => body,
        _ => markdown.into(),
    }
}

pub(crate) fn edit_target(
    start: usize,
    old: &str,
    new: &str,
    body: &str,
) -> notes_peer::presence::EditTarget {
    let start = body[..start].encode_utf16().count() as u32;
    notes_peer::presence::EditTarget {
        start,
        end: start + old.encode_utf16().count() as u32,
        inserted: new.encode_utf16().count() as u32,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use loro::{ExportMode, LoroDoc};

    #[test]
    fn exact_replacement_keeps_inserted_punctuation_when_a_peer_deletes_the_anchor() -> Result<()> {
        for (replacement, surviving) in [
            ("[burst 03] [cli anchor]", "[burst 03] "),
            ("[cli anchor] [burst 03]", " [burst 03]"),
            ("[before] [cli anchor] [after]", "[before]  [after]"),
        ] {
            let doc = LoroDoc::new();
            let original = "🌱 [cli anchor] tail";
            let text = doc.get_text("content");
            text.insert(0, original)?;
            doc.commit();
            let base = doc.oplog_vv();
            let clear = doc.fork();
            for splice in NoteSplice::for_replacement("🌱 ".len(), "[cli anchor]", replacement) {
                splice.apply(&text)?;
            }
            doc.commit();
            assert_eq!(text.to_string(), format!("🌱 {replacement} tail"));

            clear.get_text("content").delete_utf8(0, original.len())?;
            clear.commit();
            doc.import(&clear.export(ExportMode::updates(&base))?)?;
            assert_eq!(text.to_string(), surviving);
        }
        Ok(())
    }
}
