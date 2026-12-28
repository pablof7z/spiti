use std::collections::BTreeMap;

use anyhow::Result;
use notes_peer::{logical_path::PathResolver, workspace_path::WorkspacePath};
use serde_json::{Map, Value};

use super::{
    parser::{DocumentOutline, ParsedBlock, ParsedItem},
    patch::ListKind,
    path_helpers::canonical_tree_path_with_resolver,
};

fn is_read_field(key: &str) -> bool {
    matches!(
        key,
        "ok" | "path"
            | "title"
            | "content"
            | "note_id"
            | "exists"
            | "text"
            | "created_at_ms"
            | "updated_at_ms"
    )
}

type ReadProperties =
    std::collections::HashMap<String, notes_peer::property_schema::PropertyObservation>;

pub struct CapturedReadNote {
    pub markdown: String,
    pub properties: ReadProperties,
}

impl DocumentOutline {
    pub(crate) fn render_captured_note<F>(
        path: &WorkspacePath,
        markdown: &str,
        depth: u32,
        resolver: &PathResolver,
        properties: &ReadProperties,
        is_active: &impl Fn(&WorkspacePath) -> bool,
        read_child: &F,
    ) -> Result<Value>
    where
        F: Fn(&WorkspacePath) -> Result<Option<CapturedReadNote>>,
    {
        Self::parse_with_resolver(path, markdown, Some(resolver))?
            .to_read_json(depth, resolver, properties, is_active, read_child)
    }

    /// Renders this outline into the hashless JSON object returned by `spiti read --json`.
    fn to_read_json<F>(
        &self,
        depth: u32,
        resolver: &PathResolver,
        properties: &ReadProperties,
        is_active: &impl Fn(&WorkspacePath) -> bool,
        read_child: &F,
    ) -> Result<Value>
    where
        F: Fn(&WorkspacePath) -> Result<Option<CapturedReadNote>>,
    {
        let mut obj = Map::new();
        obj.insert("ok".into(), Value::Bool(true));
        obj.insert(
            "path".into(),
            Value::String(canonical_tree_path_with_resolver(&self.path, resolver)),
        );
        if let Some(title) = &self.title {
            obj.insert("title".into(), Value::String(title.clone()));
        }
        for (key, value) in self.read_properties(properties) {
            if !is_read_field(&key) {
                obj.insert(key, value);
            }
        }
        let mut content = Vec::new();
        for block in &self.blocks {
            match block {
                ParsedBlock::Prose(text) => content.push(Value::String(text.clone())),
                ParsedBlock::Section(idx) => {
                    let sec = &self.sections[*idx];
                    let mut sec_obj = Map::new();
                    let label = sec.title.clone().unwrap_or_else(|| "root".to_owned());
                    match sec.kind {
                        ListKind::Checkboxes => {
                            sec_obj.insert("checkboxes".into(), Value::String(label));
                        }
                        ListKind::Bullets => {
                            sec_obj.insert("bullets".into(), Value::String(label));
                        }
                    }
                    sec_obj.insert("id".into(), Value::String(sec.id.clone()));
                    let mut items_json = Vec::new();
                    for item in &sec.items {
                        if let Some(item) =
                            item_to_read_json(item, depth, resolver, is_active, read_child)?
                        {
                            items_json.push(item);
                        }
                    }
                    sec_obj.insert("items".into(), Value::Array(items_json));
                    content.push(Value::Object(sec_obj));
                }
            }
        }
        obj.insert("content".into(), Value::Array(content));
        Ok(Value::Object(obj))
    }

    fn read_properties(&self, observations: &ReadProperties) -> BTreeMap<String, Value> {
        use notes_peer::property_schema::{PropertyProvider, normalize_property_key_str};
        let authored_labels: BTreeMap<_, _> = self
            .properties
            .keys()
            .map(|key| (normalize_property_key_str(key), key))
            .collect();
        observations
            .iter()
            .map(|(key, observation)| {
                let label = if observation.provider == PropertyProvider::Authored {
                    authored_labels.get(key).copied().unwrap_or(key)
                } else {
                    key
                };
                (label.clone(), observation.json_scalar())
            })
            .collect()
    }
}

pub(super) fn item_to_read_json<F>(
    item: &ParsedItem,
    depth: u32,
    resolver: &PathResolver,
    is_active: &impl Fn(&WorkspacePath) -> bool,
    read_child: &F,
) -> Result<Option<Value>>
where
    F: Fn(&WorkspacePath) -> Result<Option<CapturedReadNote>>,
{
    if item
        .resolved_path
        .as_ref()
        .is_some_and(|path| !is_active(path))
    {
        return Ok(None);
    }
    let mut obj = Map::new();
    obj.insert("id".into(), Value::String(item.id.clone()));
    let mut display_title = item.title.clone();
    let mut child_props: BTreeMap<String, Value> = BTreeMap::new();
    let mut child_content: Option<Value> = None;

    if let Some(child_path) = &item.resolved_path {
        let loaded_child = match read_child(child_path) {
            Ok(Some(md)) => Some((child_path.clone(), md)),
            Ok(None) => {
                let child_lp = resolver.logical_for_storage(child_path);
                resolver
                    .resolve_existing(&child_lp)
                    .filter(|p| p != child_path)
                    .and_then(|alt_path| {
                        read_child(&alt_path)
                            .ok()
                            .flatten()
                            .map(|md| (alt_path, md))
                    })
            }
            _ => None,
        };
        if let Some((actual_child_path, child_md)) = loaded_child
            && let Ok(child_outline) = DocumentOutline::parse_with_resolver(
                &actual_child_path,
                &child_md.markdown,
                Some(resolver),
            )
        {
            if let Some(h1) = &child_outline.title {
                display_title = h1.clone();
            }
            child_props = child_outline.read_properties(&child_md.properties);
            if depth > 0 {
                let nested = child_outline.to_read_json(
                    depth - 1,
                    resolver,
                    &child_md.properties,
                    is_active,
                    read_child,
                )?;
                if let Some(c) = nested.get("content") {
                    child_content = Some(c.clone());
                }
            }
        }
    }

    obj.insert("title".into(), Value::String(display_title));
    if let Some(line_checked) = item.checked {
        let child_checked = child_props.get("checked").and_then(Value::as_bool);
        obj.insert(
            "checked".into(),
            Value::Bool(child_checked.unwrap_or(line_checked)),
        );
    }
    for (k, v) in child_props {
        if !is_read_field(&k)
            && !matches!(
                k.as_str(),
                "id" | "title" | "checked" | "content" | "children"
            )
        {
            obj.insert(k, v);
        }
    }
    if let Some(c) = child_content {
        obj.insert("content".into(), c);
    }
    if !item.children.is_empty() {
        let mut kids = Vec::new();
        for kid in &item.children {
            if let Some(kid) = item_to_read_json(kid, depth, resolver, is_active, read_child)? {
                kids.push(kid);
            }
        }
        obj.insert("children".into(), Value::Array(kids));
    }
    Ok(Some(Value::Object(obj)))
}
