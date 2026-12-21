use anyhow::{Context, Result};

/// A configuration file read by its exact path, outside the query's candidates.
#[derive(Clone, Debug, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ViewDefinition {
    pub path: String,
    pub requested_path: String,
    pub directory: String,
    pub text: String,
}

// The evaluator validates the View document. This scan only identifies the exact
// dependency to capture alongside the selected View before releasing the store.
fn view_base_path(markdown: &str) -> Option<String> {
    let (body, _) = crate::markdown::read_scalar_frontmatter(markdown);
    let json = crate::markdown::fenced_markdown_body(body, "spiti-view")?;
    serde_json::from_str::<serde_json::Value>(&json)
        .ok()?
        .get("extends")?
        .as_str()
        .map(str::trim)
        .filter(|path| !path.is_empty())
        .map(str::to_owned)
}

pub fn capture_view_definitions(
    raw: &str,
    read: impl Fn(&str) -> Result<Option<ViewDefinition>>,
) -> Result<Vec<ViewDefinition>> {
    let selected = read(raw)?.with_context(|| format!("View '{raw}' not found in group"))?;
    let base = view_base_path(&selected.text)
        .map(|path| read(&path))
        .transpose()?
        .flatten();
    let mut definitions = vec![selected];
    definitions.extend(base);
    Ok(definitions)
}
