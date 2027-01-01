//! An item as the verbs that read print it, wherever it is kept.

use anyhow::Result;
use anyhow::anyhow;
use serde::Serialize;

#[derive(Clone, Debug, Default, PartialEq, Serialize)]
pub struct Item {
    /// The file whose text `brief` is (`next` alone reads it).
    #[serde(rename = "brief-file", skip_serializing_if = "Option::is_none")]
    pub brief_file: Option<String>,
    pub id: u64,
    pub state: Option<String>,
    pub priority: Option<String>,
    pub title: String,
    pub repo: String,
    pub parent: Option<u64>,
    pub tags: Vec<String>,
    pub owner: Option<String>,
    pub queue: Option<String>,
    pub workspace: Option<String>,
    pub milestone: Option<String>,
    /// Its place among the NEXT items.
    pub order: Option<i64>,
    pub agent: Option<String>,
    pub brief: Option<String>,
    pub model: Option<String>,
    pub go: bool,
    pub created: Option<String>,
    pub closed: Option<String>,
    /// The role whose command made it, and the one whose command gave it its owner. None: the
    /// user, or nothing says who.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub created_by: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub owner_by: Option<String>,
    /// None where the store keeps no questions, nor who changed an item.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub questions: Option<Vec<Question>>,
    #[serde(skip)]
    pub done: bool,
    /// The bare clone of its project, where that has another name than the repo.
    #[serde(skip)]
    pub clone: Option<String>,
    #[serde(skip)]
    pub body: String,
    /// Newest first.
    #[serde(skip)]
    pub notes: Vec<Note>,
}

/// A question on an item, without its text. It is open while it has no answer.
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Question {
    pub number: u64,
    #[serde(flatten)]
    pub asked: Said,
    pub answers: Vec<Said>,
}

/// Who said something, a role by its key, and when. `by` is None for who gave no name: the user.
#[derive(Clone, Debug, Default, PartialEq, Serialize)]
pub struct Said {
    pub by: Option<String>,
    pub at: String,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Note {
    pub time: String,
    pub text: String,
}

/// What `add` makes an item from.
pub struct New<'a> {
    pub repo: &'a str,
    pub title: &'a str,
    pub body: Option<&'a str>,
    pub priority: Option<&'a str>,
    pub tags: &'a [String],
    pub parent: Option<u64>,
}

/// Where the items are kept: the org file, or the board once the host has switched.
pub trait Store {
    fn items(&self) -> Result<Vec<Item>>;
    fn add(
        &self,
        new: &New,
    ) -> Result<u64>;
    fn set_state(
        &self,
        id: u64,
        state: &str,
    ) -> Result<()>;
    fn note(
        &self,
        id: u64,
        text: &str,
    ) -> Result<()>;
    fn set(
        &self,
        id: u64,
        property: &str,
        value: &str,
    ) -> Result<()>;
    fn tag(
        &self,
        id: u64,
        action: &str,
        tag: &str,
    ) -> Result<()>;
    fn move_to(
        &self,
        id: u64,
        place: &str,
    ) -> Result<()>;
    fn archive(&self) -> Result<String>;
}

pub fn find(
    items: &[Item],
    id: u64,
) -> Result<&Item> {
    items
        .iter()
        .find(|i| i.id == id)
        .ok_or(anyhow!("No entry with id {id}"))
}

pub fn list(
    items: &[Item],
    state: Option<&str>,
    tag: Option<&str>,
    repo: Option<&str>,
    id: Option<u64>,
) -> Result<String> {
    let found: Vec<&Item> = items
        .iter()
        .filter(|i| match state {
            None | Some("all") => true,
            Some("open") => !i.done,
            Some("closed") => i.done,
            Some(keyword) => i.state.as_deref() == Some(&keyword.to_uppercase()),
        })
        .filter(|i| tag.is_none_or(|t| i.tags.iter().any(|x| x == t)))
        .filter(|i| repo.is_none_or(|r| i.repo == r))
        .filter(|i| id.is_none_or(|id| i.id == id))
        .collect();
    Ok(serde_json::to_string(&found)?)
}

/// An item with its text, its notes and the items below it.
pub fn show(
    items: &[Item],
    id: u64,
) -> Result<String> {
    #[derive(Serialize)]
    struct Shown<'a> {
        #[serde(flatten)]
        item: &'a Item,
        body: &'a str,
        notes: &'a [Note],
        children: Vec<&'a Item>,
    }
    let item = find(items, id)?;
    Ok(serde_json::to_string(&Shown {
        item,
        body: &item.body,
        notes: &item.notes,
        children: items.iter().filter(|i| i.parent == Some(id)).collect(),
    })?)
}

/// The NEXT items in queue order.
pub fn queue(items: &[Item]) -> Vec<&Item> {
    let mut queue: Vec<&Item> = items
        .iter()
        .filter(|i| i.state.as_deref() == Some("NEXT"))
        .collect();
    queue.sort_by_key(|i| (i.order.unwrap_or(i64::MAX), i.id));
    queue
}

/// The manager's queue, each brief that names a file as the text of that.
pub fn next(items: &[Item]) -> Result<String> {
    let mut queue: Vec<Item> = queue(items)
        .into_iter()
        .filter(|i| i.owner.as_deref().is_none_or(|o| o == "manager"))
        .cloned()
        .collect();
    for item in &mut queue {
        let file = item.brief.as_deref().filter(|b| !b.contains('\n'));
        if let Some(file) = file.map(expand)
            && let Ok(text) = std::fs::read_to_string(&file)
        {
            item.brief_file = Some(file);
            item.brief = Some(text.trim_matches([' ', '\t', '\n', '\r']).to_owned());
        }
    }
    Ok(serde_json::to_string(&queue)?)
}

/// IDS with ID moved to PLACE.
pub fn moved(
    ids: &[u64],
    id: u64,
    place: &str,
) -> Result<Vec<u64>> {
    let at = ids
        .iter()
        .position(|x| *x == id)
        .ok_or(anyhow!("Entry {id} is not NEXT"))?;
    let mut ids = ids.to_vec();
    ids.remove(at);
    let to = match place {
        "up" => at.saturating_sub(1),
        "down" => (at + 1).min(ids.len()),
        "top" => 0,
        "bottom" => ids.len(),
        _ => return Err(anyhow!("No move {place}")),
    };
    ids.insert(to, id);
    Ok(ids)
}

/// A priority letter, A to C.
pub fn letter(text: &str) -> Result<char> {
    let c = text.chars().next().map_or('\0', |c| c.to_ascii_uppercase());
    if ('A'..='C').contains(&c) {
        Ok(c)
    } else {
        Err(anyhow!("Priority must be between `A' and `C'"))
    }
}

pub fn check_tags(tags: &[String]) -> Result<()> {
    match tags
        .iter()
        .find(|t| t.is_empty() || !t.chars().all(|c| c.is_alphanumeric() || "_@#%".contains(c)))
    {
        Some(tag) => Err(anyhow!("Not a tag: {tag:?}")),
        None => Ok(()),
    }
}

/// A path with a leading `~` made the home directory.
fn expand(path: &str) -> String {
    match path.strip_prefix('~') {
        Some(rest) if rest.is_empty() || rest.starts_with('/') => {
            format!("{}{rest}", std::env::var("HOME").unwrap_or_default())
        }
        _ => path.to_owned(),
    }
}
