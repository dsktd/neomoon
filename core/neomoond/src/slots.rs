//! The editor's slots, the one Rust reader: the shipped table (`container/editor-slots.json`,
//! compiled in) plus the slots of the table the launcher publishes to
//! `~/claude/.services/editor/slots.json`. Every container can write that file, so only the name
//! and code of an added slot are taken from it: the rest is derived from the name, and a shipped
//! slot is never redefined (the same rules as `container/editor_slots.py`).

use std::path::Path;

use serde_json::Value;

const SHIPPED: &str = include_str!("../../../container/editor-slots.json");

/// Names no added slot may take (beside every word of an earlier slot).
const RESERVED: [&str; 11] = [
    "gnu", "all", "live", "editor", "emacs", "none", "active", "good", "log", "servers", "use",
];

#[derive(Clone, PartialEq, Eq, Debug)]
pub struct Slot {
    pub name: String,
    /// The daemon's `$NEOMOON_SLOT`, what its registry reports
    pub id: String,
    /// The service directory's name
    pub service: String,
    /// The daemon's bus name
    pub bus: String,
    aliases: Vec<String>,
    /// The table says it takes live code (else it takes promotes)
    live: bool,
}

impl Slot {
    /// Whether WORD names this slot: its name, or an older word for it.
    pub fn is(
        &self,
        word: &str,
    ) -> bool {
        self.name == word || self.id == word || self.bus == word || self.aliases.iter().any(|a| a == word)
    }

    /// Whether it takes live reloads now: a file `stable` in its service directory makes it promoted.
    pub fn takes_live_code(
        &self,
        services: &Path,
    ) -> bool {
        self.live && !services.join(&self.service).join("stable").exists()
    }
}

fn valid_name(name: &str) -> bool {
    (1..=24).contains(&name.len())
        && name.starts_with(|c: char| c.is_ascii_lowercase())
        && !name.ends_with('-')
        && name.chars().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-')
}

fn shipped() -> Vec<Slot> {
    let entries: Vec<Value> = serde_json::from_str(SHIPPED).expect("container/editor-slots.json");
    let text = |entry: &Value, key: &str| entry[key].as_str().expect("container/editor-slots.json").to_string();
    entries
        .iter()
        .map(|e| Slot {
            name: text(e, "name"),
            id: text(e, "id"),
            service: text(e, "service"),
            bus: text(e, "bus"),
            aliases: e["aliases"].as_array().into_iter().flatten().filter_map(Value::as_str).map(String::from).collect(),
            live: text(e, "code") == "live",
        })
        .collect()
}

/// The shipped slots, then the added ones of the table published under SERVICES. The first slot is
/// the default of `editor/use`.
pub fn table(services: &Path) -> Vec<Slot> {
    let mut slots = shipped();
    let published = std::fs::read_to_string(services.join("editor/slots.json")).unwrap_or_default();
    let entries: Vec<Value> = serde_json::from_str(&published).unwrap_or_default();
    for entry in &entries {
        let Some(name) = entry["name"].as_str() else { continue };
        let code = match &entry["code"] {
            Value::Null => "live",
            code => code.as_str().unwrap_or(""),
        };
        let taken = RESERVED.contains(&name) || slots.iter().any(|s| s.is(name));
        if valid_name(name) && !taken && (code == "live" || code == "promoted") {
            slots.push(Slot {
                name: name.into(),
                id: name.into(),
                service: format!("claude-neomacs-{name}"),
                bus: name.into(),
                aliases: vec![],
                live: code == "live",
            });
        }
    }
    slots
}

pub fn find<'a>(
    slots: &'a [Slot],
    word: &str,
) -> Option<&'a Slot> {
    slots.iter().find(|s| s.is(word))
}

pub fn names(slots: &[Slot]) -> String {
    slots.iter().map(|s| s.name.as_str()).collect::<Vec<_>>().join(", ")
}

#[cfg(test)]
mod tests {
    use super::*;

    fn published(text: &str) -> Vec<Slot> {
        let services = std::env::temp_dir().join(format!("slots-{}-{}", text.len(), std::process::id()));
        std::fs::create_dir_all(services.join("editor")).unwrap();
        std::fs::write(services.join("editor/slots.json"), text).unwrap();
        let slots = table(&services);
        let _ = std::fs::remove_dir_all(services);
        slots
    }

    #[test]
    fn the_shipped_slots_answer_to_their_old_words() {
        let slots = shipped();
        for (word, name) in [("stable", "stable"), ("a", "stable"), ("neomacs", "stable"), ("neo", "stable"), ("b", "dev")] {
            assert_eq!(find(&slots, word).unwrap().name, name, "{word}");
        }
    }

    #[test]
    fn an_added_slot_is_derived_from_its_name_alone() {
        let slots = published(r#"[{"name":"scratch","service":"claude-neomacs","bus":"neomacs"}]"#);
        let s = find(&slots, "scratch").unwrap();
        assert_eq!((s.service.as_str(), s.bus.as_str(), s.id.as_str()), ("claude-neomacs-scratch", "scratch", "scratch"));
        assert!(s.takes_live_code(Path::new("/nonexistent")));
    }

    #[test]
    fn an_invalid_or_taken_name_is_left_out() {
        let slots = published(
            r#"[{"name":"../x"},{"name":"b"},{"name":"gnu"},{"name":"Up"},{"name":"end-"},{"name":"stable"},{"name":"two","code":"x"}]"#,
        );
        assert_eq!(names(&slots), "stable, dev");
    }
}
