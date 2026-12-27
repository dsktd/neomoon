//! The editor's slots, the one Rust reader of screen.json (`nix/screen.nix`): `NEOMOON_SCREEN_JSON`,
//! else the one run.nu mounts, else the switch's, else the shipped `container/screen.json`, compiled in.

use std::path::{Path, PathBuf};

use serde_json::Value;

const SHIPPED: &str = include_str!("../../../container/screen.json");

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
    /// Whether it takes live reloads (else it takes promotes)
    pub live: bool,
}

impl Slot {
    /// Whether WORD names this slot: its name, or an older word for it.
    pub fn is(
        &self,
        word: &str,
    ) -> bool {
        self.name == word || self.id == word || self.bus == word || self.aliases.iter().any(|a| a == word)
    }
}

fn parse(screen: &str) -> Vec<Slot> {
    let screen: Value = serde_json::from_str(screen).expect("screen.json is JSON");
    let text = |entry: &Value, key: &str| entry[key].as_str().expect("a slot of screen.json has every word").to_string();
    screen["slots"]
        .as_array()
        .expect("screen.json has slots")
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

#[cfg(not(test))]
fn candidates(_services: &Path) -> Vec<PathBuf> {
    let config = std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("HOME").map(|h| PathBuf::from(h).join(".config")));
    [
        std::env::var_os("NEOMOON_SCREEN_JSON").map(PathBuf::from),
        Some("/run/neomoon-screen.json".into()),
        config.map(|c| c.join("neomoon/screen.json")),
    ]
    .into_iter()
    .flatten()
    .collect()
}

/// A test reads the file of its own services tree, never the host's.
#[cfg(test)]
fn candidates(services: &Path) -> Vec<PathBuf> {
    vec![services.join("screen.json")]
}

/// The declared slots. The first one is the default of `editor/use`.
pub fn table(services: &Path) -> Vec<Slot> {
    match candidates(services).iter().find(|p| p.exists()) {
        Some(file) => parse(&std::fs::read_to_string(file).expect("screen.json reads")),
        None => parse(SHIPPED),
    }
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

    #[test]
    fn the_shipped_slots_answer_to_their_old_words() {
        let slots = parse(SHIPPED);
        for (word, name) in [("stable", "stable"), ("a", "stable"), ("neomacs", "stable"), ("neo", "stable"), ("b", "dev")] {
            assert_eq!(find(&slots, word).unwrap().name, name, "{word}");
        }
        assert_eq!(slots.iter().map(|s| s.live).collect::<Vec<_>>(), [false, true]);
    }
}
