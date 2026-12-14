use std::collections::HashSet;

use anyhow::{Context, Result, ensure};
use serde::Serialize;
use serde_json::Value;
use unicode_normalization::UnicodeNormalization;
use yaml_edit::{Document, Mapping};

#[derive(Serialize)]
pub(crate) struct Property {
    pub key: String,
    pub yaml: String,
}

pub(crate) struct Frontmatter<'a> {
    prefix: &'a str,
    header: &'a str,
    suffix: &'a str,
    newline: &'a str,
    document: Document,
}

fn line_text(line: &str) -> &str {
    line.trim_end_matches(['\r', '\n'])
}

pub(crate) fn normalized_key(key: &str) -> String {
    key.trim_matches(|c: char| c.is_whitespace() || c == '\u{feff}')
        .nfc()
        .collect::<String>()
        .to_lowercase()
}

impl<'a> Frontmatter<'a> {
    pub(crate) fn parse(text: &'a str) -> Result<Self> {
        let bom = text
            .strip_prefix('\u{feff}')
            .map_or(0, |_| '\u{feff}'.len_utf8());
        let mut lines = text[bom..].split_inclusive('\n');
        let opening = lines.next().unwrap_or_default();
        let newline = if opening.ends_with("\r\n") {
            "\r\n"
        } else {
            "\n"
        };
        if line_text(opening) != "---" {
            return Ok(Self {
                prefix: &text[..bom],
                header: "",
                suffix: &text[bom..],
                newline,
                document: Document::new(),
            });
        }
        let start = bom + opening.len();
        let mut end = start;
        for line in lines {
            if matches!(line_text(line), "---" | "...") {
                let header = &text[start..end];
                let document: Document = header.parse().context("frontmatter is not valid YAML")?;
                if document.as_mapping().is_none() {
                    ensure!(
                        header.lines().all(
                            |line| line.trim().is_empty() || line.trim_start().starts_with('#')
                        ),
                        "frontmatter must contain a single mapping"
                    );
                }
                let frontmatter = Self {
                    prefix: &text[..start],
                    header,
                    suffix: &text[end..],
                    newline,
                    document,
                };
                frontmatter.properties()?;
                return Ok(frontmatter);
            }
            end += line.len();
        }
        anyhow::bail!("frontmatter has no closing fence")
    }

    pub(crate) fn properties(&self) -> Result<Vec<Property>> {
        let Some(mapping) = self.document.as_mapping() else {
            return Ok(Vec::new());
        };
        let mut keys = HashSet::new();
        mapping
            .iter()
            .map(|(key, value)| {
                let key = key
                    .as_scalar()
                    .context("frontmatter keys must be scalar")?
                    .as_string();
                let id = normalized_key(&key);
                ensure!(
                    !id.is_empty() && keys.insert(id),
                    "frontmatter contains empty or duplicate property keys"
                );
                Ok(Property {
                    key,
                    yaml: value.to_string().trim().to_owned(),
                })
            })
            .collect()
    }

    pub(crate) fn change(
        &self,
        key: &str,
        value: Option<&Value>,
        existing: Option<&Property>,
    ) -> Result<String> {
        let yaml = match (self.document.as_mapping(), existing, value) {
            (Some(mapping), Some(existing), Some(value)) => {
                let value_doc: Document = format!("value: {value}\n").parse()?;
                let replacement = value_doc.get("value").context("invalid property value")?;
                mapping.set(existing.key.as_str(), replacement);
                self.document.to_string()
            }
            (Some(mapping), Some(existing), None) => {
                mapping
                    .remove(existing.key.as_str())
                    .context("property disappeared")?;
                self.document.to_string()
            }
            (_, None, Some(value)) => self.append(key, value)?,
            _ => anyhow::bail!("property does not exist"),
        };
        let text = if self
            .prefix
            .strip_prefix('\u{feff}')
            .unwrap_or(self.prefix)
            .is_empty()
        {
            format!(
                "{}---{}{yaml}---{}{}{}",
                self.prefix, self.newline, self.newline, self.newline, self.suffix
            )
        } else {
            // The lossless parser preserves existing end-of-line bytes. A newly
            // inserted row must still be separated from the closing fence.
            let ending = if yaml.is_empty() || yaml.ends_with('\n') {
                ""
            } else {
                self.newline
            };
            format!("{}{yaml}{ending}{}", self.prefix, self.suffix)
        };
        Frontmatter::parse(&text)?;
        Ok(text)
    }

    fn append(&self, key: &str, value: &Value) -> Result<String> {
        if let Some(mapping) = self.document.as_mapping().filter(Mapping::is_flow_style) {
            let parsed: Document = format!("value: {value}\n").parse()?;
            mapping.set(key, parsed.get("value").context("invalid property value")?);
            return Ok(self.document.to_string());
        }
        let key = serde_json::to_string(key)?;
        Ok(format!("{}{key}: {value}{}", self.header, self.newline))
    }
}
