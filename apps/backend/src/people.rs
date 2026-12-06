use std::collections::BTreeMap;

use anyhow::{Result, ensure};
use notes_peer::membership::Person;
use serde::Deserialize;
use uuid::Uuid;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct PeopleFile {
    people: Vec<Entry>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Entry {
    id: Uuid,
    name: String,
    detail: Option<String>,
}

pub fn parse(input: &str) -> Result<BTreeMap<Uuid, Person>> {
    let file: PeopleFile = serde_json::from_str(input)?;
    let mut people = BTreeMap::new();
    for person in file.people {
        let name = label(&person.name)?;
        let detail = person.detail.as_deref().map(label).transpose()?;
        ensure!(
            people
                .insert(
                    person.id,
                    Person {
                        display_name: name,
                        detail
                    }
                )
                .is_none(),
            "duplicate person ID"
        );
    }
    Ok(people)
}

fn label(value: &str) -> Result<String> {
    let value = value.trim();
    ensure!(
        !value.is_empty()
            && value.len() <= 120
            && !value
                .chars()
                .any(|character| character.is_control()
                    || matches!(character, '\u{2028}' | '\u{2029}')),
        "invalid person label"
    );
    Ok(value.to_owned())
}
