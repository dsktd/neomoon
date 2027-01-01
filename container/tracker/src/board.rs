//! The items as cards of the board: Backlog.md's files, a card each. They are read here and
//! written by the command `backlog` alone, whose locks the board's page and every other writer
//! go by too.
//!
//! A state is a column, and a label where one column holds two:
//!
//! | state | written as                  | read from                                  |
//! |-------|-----------------------------|--------------------------------------------|
//! | TODO  | Ideas                       | Ideas; Ready, which has the tag `ready` too |
//! | NEXT  | the column, and label `next` | Ideas or Ready with the label              |
//! | WAIT  | Ideas and label `wait`      | that; Needs you                            |
//! | DOING | Running                     | Running                                    |
//! | DONE  | Done                        | Done                                       |
//! | DROP  | Done and label `dropped`    | that                                       |
//!
//! The order of NEXT is the card's place in its column (`ordinal`), go-now the label `now`, the
//! repo the label `repo:<name>`. The owner, a role's key, is the assignee, by the name that
//! `roles.json` beside the cards has for it. Each other property is a reference
//! `<name>:<value>`: a key of its own in the file is one that `backlog` cannot write.
//!
//! Several projects are one board: `projects` in the folder's config.yml names their folders beside
//! it, each with cards and a prefix of its own. A new card goes to the project that has the name of
//! its repo or the label `repo:<name>` among the `labels` of its config.yml, else to the first.

use std::collections::BTreeMap;
use std::collections::HashMap;
use std::hash::BuildHasher;
use std::hash::RandomState;
use std::io::ErrorKind;
use std::io::Read;
use std::path::Path;
use std::path::PathBuf;
use std::process::Command;
use std::process::Stdio;
use std::thread::sleep;
use std::time::Duration;
use std::time::Instant;

use anyhow::Context;
use anyhow::Result;
use anyhow::anyhow;
use chrono::DateTime;
use chrono::Local;
use chrono::NaiveDateTime;
use serde_yaml_ng::Value;

use crate::item;
use crate::item::Id;
use crate::item::Item;
use crate::item::New;
use crate::item::Note;
use crate::item::Question;
use crate::item::Said;
use crate::item::Store;
use crate::item::check_tags;
use crate::item::letter;

const STATES: &str = "TODO NEXT DOING WAIT DONE DROP";
/// The labels that say something else than a tag does.
const MARKS: [&str; 4] = ["next", "wait", "dropped", "now"];
const READY: &str = "ready";
const PRIORITIES: [(&str, &str); 3] = [("A", "high"), ("B", "medium"), ("C", "low")];
/// Between the places of two cards, as Backlog.md has it.
const STEP: f64 = 1000.0;
/// How long a card that another program changes is tried again.
const PATIENCE: Duration = Duration::from_secs(15);

pub struct Board {
    /// The folder `backlog`, with the cards or, where there are projects, without any.
    dir: PathBuf,
    projects: Vec<Project>,
}

/// The cards with one prefix.
struct Project {
    /// What `backlog --project` takes; empty where there are no projects.
    name: String,
    /// The folder of its cards.
    dir: PathBuf,
    /// As an id has it.
    prefix: String,
    labels: Vec<String>,
}

struct Card {
    item: Item,
    column: String,
    place: Option<f64>,
    updated: String,
    references: Vec<String>,
}

impl Project {
    fn read(
        name: &str,
        dir: PathBuf,
    ) -> Result<Project> {
        let config = config(&dir)?;
        let prefix = one(&config["task_prefix"]).unwrap_or("task".into());
        let id: Id = format!("{prefix}-0").parse()?;
        Ok(Project {
            name: name.to_owned(),
            dir,
            prefix: id.prefix,
            labels: many(&config["labels"]),
        })
    }

    /// The names of the milestones by their ids, which the cards have.
    fn milestones(&self) -> Result<HashMap<String, String>> {
        let found = files(&self.dir.join("milestones"))?.into_iter();
        Ok(found
            .filter_map(|(_, text)| {
                let (front, _) = parts(&text).ok()?;
                Some((one(&front["id"])?, one(&front["title"])?))
            })
            .collect())
    }
}

impl Board {
    /// The board in the folder DIR. A project that cannot be one costs no other.
    pub fn open(dir: PathBuf) -> Result<Board> {
        let mut projects: Vec<Project> = Vec::new();
        for path in many(&config(&dir)?["projects"]) {
            let name = path.trim_start_matches("./");
            let folder = dir.with_file_name(name).join("backlog");
            let found = if name.contains(['/', '.']) || !folder.join("config.yml").is_file() {
                Err(anyhow!("no folder with a board beside {}", dir.display()))
            } else {
                Project::read(name, folder)
            };
            match found {
                Ok(new) if projects.iter().any(|p| p.prefix == new.prefix) => {
                    eprintln!("tracker: the project {path} is left out: another has its prefix");
                }
                Ok(new) => projects.push(new),
                Err(e) => eprintln!("tracker: the project {path} is left out: {e:#}"),
            }
        }
        if projects.is_empty() {
            projects.push(Project::read("", dir.clone())?);
        }
        Ok(Board { dir, projects })
    }

    /// The project that has the card ID.
    fn project(
        &self,
        id: &Id,
    ) -> Result<&Project> {
        let found = self.projects.iter().find(|p| p.prefix == id.prefix);
        found.ok_or(anyhow!("No entry with id {id}"))
    }

    /// The project that the cards of REPO go to.
    fn project_of(
        &self,
        repo: &str,
    ) -> &Project {
        let label = format!("repo:{repo}");
        let of = |p: &&Project| p.name == repo || p.labels.contains(&label);
        self.projects.iter().find(of).unwrap_or(&self.projects[0])
    }

    /// The roles' names by their keys: a copy kept with the cards, since not everyone who reads
    /// these sees the host's own file, else that file.
    fn names(&self) -> Result<BTreeMap<String, String>> {
        let mut path = self.dir.join("roles.json");
        let mut text = crate::text(&path)?;
        if text.is_empty() {
            path = crate::home()?.join("claude/.services/identities/roles.json");
            text = crate::text(&path)?;
        }
        if text.is_empty() {
            return Ok(BTreeMap::new());
        }
        let roles: BTreeMap<String, serde_json::Value> =
            serde_json::from_str(&text).with_context(|| path.display().to_string())?;
        Ok(roles
            .into_iter()
            .filter_map(|(role, about)| Some((role, about["name"].as_str()?.to_owned())))
            .collect())
    }

    /// Every card by its id, the finished ones that left the board too.
    fn cards(&self) -> Result<BTreeMap<Id, Card>> {
        let names = self.names()?;
        let mut cards: BTreeMap<Id, Card> = BTreeMap::new();
        for project in &self.projects {
            let milestones = project.milestones()?;
            for folder in ["tasks", "completed"] {
                for (path, text) in files(&project.dir.join(folder))? {
                    match card(&text, &milestones, &names, project) {
                        // A card that gets another title is there twice for a moment
                        Ok(card)
                            if cards
                                .get(&card.item.id)
                                .is_some_and(|c| c.updated > card.updated) => {}
                        Ok(card) => drop(cards.insert(card.item.id.clone(), card)),
                        Err(e) => eprintln!("tracker: {} is left out: {e:#}", path.display()),
                    }
                }
            }
        }
        let mut queue: Vec<&Card> = cards
            .values()
            .filter(|c| c.item.state.as_deref() == Some("NEXT"))
            .collect();
        // As the page draws them
        queue.sort_by(|a, b| {
            let place = |c: &Card| c.place.unwrap_or(f64::INFINITY);
            let rank = |c: &Card| c.item.priority.clone().unwrap_or("Z".into());
            place(a)
                .total_cmp(&place(b))
                .then_with(|| rank(a).cmp(&rank(b)))
                .then(a.item.id.cmp(&b.item.id))
        });
        let queue: Vec<Id> = queue.iter().map(|c| c.item.id.clone()).collect();
        for (n, id) in (1..).zip(queue) {
            cards.entry(id).and_modify(|c| c.item.order = Some(n));
        }
        Ok(cards)
    }

    fn card(
        &self,
        id: &Id,
    ) -> Result<Card> {
        self.cards()?
            .remove(id)
            .ok_or(anyhow!("No entry with id {id}"))
    }

    /// Run `backlog` with ARGS on PROJECT; what it prints. While another program changes the same card it
    /// writes nothing and is run again.
    fn backlog(
        &self,
        project: &Project,
        args: &[String],
    ) -> Result<String> {
        let named = Some(format!("--project={}", project.name));
        let end = Instant::now() + PATIENCE;
        loop {
            let out = Command::new("backlog")
                .args(named.iter().filter(|_| !project.name.is_empty()))
                .args(args)
                .env("BACKLOG_CWD", self.dir.parent().unwrap_or(Path::new("/")))
                .stdin(Stdio::null())
                .output()
                .map_err(|e| match e.kind() {
                    ErrorKind::NotFound => anyhow!(
                        "nothing was changed: the items are on the board ({}), and the command \
                         `backlog`, which writes them, is not here. A restart of this container or \
                         session brings it",
                        self.dir.display()
                    ),
                    _ => anyhow!("backlog: {e}"),
                })?;
            if out.status.success() {
                return Ok(String::from_utf8_lossy(&out.stdout).into_owned());
            }
            let why = String::from_utf8_lossy(&out.stderr).trim().to_owned();
            let busy = why.contains("by another process") || why.contains("already in progress");
            if !busy || Instant::now() > end {
                return Err(anyhow!("backlog: {why}"));
            }
            sleep(Duration::from_millis(
                100 + RandomState::new().hash_one(0) % 200,
            ));
        }
    }

    fn edit(
        &self,
        id: &Id,
        args: &[String],
    ) -> Result<()> {
        let words = ["task", "edit", &id.n.to_string()].map(str::to_owned);
        let project = self.project(id)?;
        self.backlog(project, &[&words, args].concat()).map(drop)
    }

    /// Make OWNER, a role's key or name, the owner. Backlog.md asks for a word of its own before it replaces one.
    fn set_owner(
        &self,
        id: &Id,
        owner: &str,
    ) -> Result<()> {
        let names = self.names()?;
        let role = role(owner, &names);
        let name = names.get(&role).unwrap_or(&role);
        let args = vec![if name.is_empty() {
            "--clear-assignees".to_owned()
        } else {
            format!("--assignee={name}")
        }];
        let Err(e) = self.edit(id, &args) else {
            return Ok(());
        };
        let why = e.to_string();
        let word = why
            .split_once("--take-over ")
            .and_then(|(_, rest)| rest.split_whitespace().next())
            .ok_or(e)?;
        self.edit(id, &[args, vec![format!("--take-over={word}")]].concat())
    }

    fn set_milestone(
        &self,
        id: &Id,
        name: &str,
    ) -> Result<()> {
        if name.is_empty() {
            return self.edit(id, &["--clear-milestone".to_owned()]);
        }
        let project = self.project(id)?;
        if !project.milestones()?.values().any(|title| title == name) {
            self.backlog(
                project,
                &["milestone", "add", "--", name].map(str::to_owned),
            )?;
        }
        self.edit(id, &[format!("--milestone={name}")])
    }
}

impl Store for Board {
    fn items(&self) -> Result<Vec<Item>> {
        Ok(self.cards()?.into_values().map(|c| c.item).collect())
    }

    fn add(
        &self,
        new: &New,
    ) -> Result<Id> {
        check_tags(new.tags)?;
        own_words(new.tags)?;
        let mut args = vec!["task".to_owned(), "create".to_owned()];
        args.push("--status=Ideas".to_owned());
        let (project, repo) = match &new.parent {
            Some(parent) => {
                args.push(format!("--parent={}", parent.n));
                (self.project(parent)?, self.card(parent)?.item.repo)
            }
            None => (self.project_of(new.repo), new.repo.to_owned()),
        };
        args.push(format!("--label=repo:{repo}"));
        args.extend(new.tags.iter().map(|t| format!("--label={t}")));
        if let Some(priority) = new.priority {
            args.push(priority_flag(priority)?);
        }
        if let Some(body) = new.body.filter(|b| !b.trim().is_empty()) {
            args.push(format!("--description={}", guard(body)));
        }
        args.extend(["--".to_owned(), new.title.to_owned()]);
        let said = self.backlog(project, &args)?;
        said.split_once("Created task ")
            .and_then(|(_, rest)| rest.split_whitespace().next()?.parse().ok())
            .ok_or(anyhow!("backlog: no number in {said:?}"))
    }

    fn set_state(
        &self,
        id: &Id,
        state: &str,
    ) -> Result<()> {
        let state = state.to_uppercase();
        let cards = self.cards()?;
        let card = cards.get(id).ok_or(anyhow!("No entry with id {id}"))?;
        // A card that is in this state by its column keeps the column that the user chose
        if card.item.state.as_ref() == Some(&state) {
            return Ok(());
        }
        let mut args = Vec::new();
        let (column, mark) = match state.as_str() {
            "TODO" => ("Ideas", None),
            "NEXT" => {
                let queue = cards.values().filter(|c| c.item.order.is_some());
                let last = queue.filter_map(|c| c.place).fold(0.0, f64::max);
                args.push(format!("--ordinal={}", last + STEP));
                let column = if card.column == "Ready" {
                    "Ready"
                } else {
                    "Ideas"
                };
                (column, Some("next"))
            }
            "WAIT" => ("Ideas", Some("wait")),
            "DOING" => ("Running", None),
            "DONE" => ("Done", None),
            // What was to be true of it need not be
            "DROP" => {
                args.push("--force".to_owned());
                ("Done", Some("dropped"))
            }
            _ => return Err(anyhow!("No state {state}; the board has {STATES}")),
        };
        args.push(format!("--status={column}"));
        for label in MARKS {
            let keep = Some(label) == mark || (label == "now" && mark == Some("next"));
            if Some(label) == mark {
                args.push(format!("--add-label={label}"));
            } else if !keep {
                args.push(format!("--remove-label={label}"));
            }
        }
        self.edit(id, &args)
    }

    fn note(
        &self,
        id: &Id,
        text: &str,
    ) -> Result<()> {
        self.edit(id, &[format!("--comment={}", guard(text))])
    }

    fn set(
        &self,
        id: &Id,
        property: &str,
        value: &str,
    ) -> Result<()> {
        let name = property.to_lowercase();
        if name.is_empty() || name.contains(|c: char| c.is_whitespace() || ":,".contains(c)) {
            return Err(anyhow!("Not a property name: {property}"));
        }
        match name.as_str() {
            "priority" => self.edit(id, &[priority_flag(value)?]),
            "title" => self.edit(id, &[format!("--title={value}")]),
            "owner" => self.set_owner(id, value),
            "milestone" => self.set_milestone(id, value),
            "go" => {
                let verb = if value.is_empty() { "remove" } else { "add" };
                self.edit(id, &[format!("--{verb}-label=now")])
            }
            "order" => Err(anyhow!("the order is set by `tracker move`")),
            _ => {
                let prefix = format!("{name}:");
                let new = format!("{prefix}{}", encode(value));
                let card = self.card(id)?;
                let old = card.references.iter();
                let mut args: Vec<String> = old
                    .filter(|r| r.starts_with(&prefix) && **r != new)
                    .map(|r| format!("--remove-ref={r}"))
                    .collect();
                if !value.is_empty() && !card.references.contains(&new) {
                    args.push(format!("--add-ref={new}"));
                }
                if args.is_empty() {
                    return Ok(());
                }
                self.edit(id, &args)
            }
        }
    }

    fn tag(
        &self,
        id: &Id,
        action: &str,
        tag: &str,
    ) -> Result<()> {
        let tags = [tag.to_owned()];
        own_words(&tags)?;
        let verb = if action == "add" {
            check_tags(&tags)?;
            "add"
        } else {
            "remove"
        };
        self.edit(id, &[format!("--{verb}-label={tag}")])
    }

    fn move_to(
        &self,
        id: &Id,
        place: &str,
    ) -> Result<()> {
        let cards = self.cards()?;
        let items: Vec<Item> = cards.values().map(|c| c.item.clone()).collect();
        let was: Vec<Id> = item::queue(&items).iter().map(|i| i.id.clone()).collect();
        let now = item::moved(&was, id, place)?;
        if was == now {
            return Ok(());
        }
        let place = |n: usize| now.get(n).and_then(|id| cards[id].place);
        let set = |id: &Id, to: f64| self.edit(id, &[format!("--ordinal={to}")]);
        let at = now.iter().position(|x| x == id).unwrap_or(0);
        let before = if at == 0 { Some(0.0) } else { place(at - 1) };
        let after = if at + 1 == now.len() {
            before.map(|b| b + 2.0 * STEP)
        } else {
            place(at + 1)
        };
        // Between its neighbours, as the page puts it: one card is written
        if let (Some(before), Some(after)) = (before, after) {
            let middle = f64::midpoint(before, after);
            if before < middle && middle < after {
                return set(id, middle);
            }
        }
        for (n, id) in (1..).zip(&now) {
            let to = f64::from(n) * STEP;
            if cards[id].place != Some(to) {
                set(id, to)?;
            }
        }
        Ok(())
    }

    fn archive(&self) -> Result<String> {
        Err(anyhow!(
            "the board's page moves finished cards away: Clean Up in the column Done"
        ))
    }
}

/// The Markdown files in DIR with their texts.
fn files(dir: &Path) -> Result<Vec<(PathBuf, String)>> {
    let about = || dir.display().to_string();
    let there = match dir.symlink_metadata() {
        Err(e) if e.kind() == ErrorKind::NotFound => return Ok(Vec::new()),
        there => there.with_context(about)?,
    };
    if !there.is_dir() {
        return Err(anyhow!("{}: refused, not a folder", about()));
    }
    let mut found = Vec::new();
    // A card gets another name with another title: what is gone when it is read is there under the new one
    for _ in 0..5 {
        found.clear();
        let mut gone = false;
        for entry in std::fs::read_dir(dir).with_context(about)? {
            let path = entry?.path();
            let name = path.file_name().unwrap_or_default().to_string_lossy();
            if name.starts_with('.') || !name.ends_with(".md") {
                continue;
            }
            match crate::existing(&path) {
                Ok(None) => gone = true,
                // One odd byte in one card is no reason to have none of them
                Ok(Some(mut file)) => {
                    let mut text = Vec::new();
                    file.read_to_end(&mut text).with_context(about)?;
                    found.push((path, String::from_utf8_lossy(&text).into_owned()));
                }
                Err(e) => eprintln!("tracker: {e:#}"),
            }
        }
        if !gone {
            break;
        }
    }
    Ok(found)
}

/// The config.yml in DIR, nothing when there is none.
fn config(dir: &Path) -> Result<Value> {
    let path = dir.join("config.yml");
    serde_yaml_ng::from_str(&crate::text(&path)?).with_context(|| path.display().to_string())
}

/// The head of a file of Backlog.md, and the text below it.
fn parts(text: &str) -> Result<(Value, String)> {
    let text = text.replace("\r\n", "\n");
    let (head, rest) = text
        .strip_prefix("---\n")
        .and_then(|t| t.split_once("\n---\n"))
        .ok_or(anyhow!("no head"))?;
    Ok((serde_yaml_ng::from_str(head)?, rest.to_owned()))
}

fn one(value: &Value) -> Option<String> {
    match value {
        Value::String(text) => Some(text.clone()),
        Value::Number(n) => Some(n.to_string()),
        Value::Bool(b) => Some(b.to_string()),
        _ => None,
    }
    .filter(|t| !t.is_empty())
}

fn many(value: &Value) -> Vec<String> {
    match value {
        Value::Sequence(all) => all.iter().filter_map(one).collect(),
        value => one(value).into_iter().collect(),
    }
}

/// A time of Backlog.md, in UTC, as the tracker prints one.
fn local(time: &str) -> String {
    let time = time.trim();
    DateTime::parse_from_rfc3339(time)
        .map(|t| t.with_timezone(&Local))
        .or_else(|_| {
            NaiveDateTime::parse_from_str(time, "%Y-%m-%d %H:%M")
                .map(|t| t.and_utc().with_timezone(&Local))
        })
        .map_or(time.to_owned(), crate::stamp_of)
}

/// The key of the role that an assignee is, by its name or its key; another one as it stands.
fn role(
    assignee: &str,
    names: &BTreeMap<String, String>,
) -> String {
    let said = assignee.trim_start_matches('@');
    let is = |text: &str| text.to_lowercase() == said.to_lowercase();
    let named = names.iter().find(|(_, name)| is(name));
    let found = named.or_else(|| names.iter().find(|(key, _)| is(key)));
    found.map_or(said, |(key, _)| key).to_owned()
}

fn card(
    text: &str,
    milestones: &HashMap<String, String>,
    names: &BTreeMap<String, String>,
    project: &Project,
) -> Result<Card> {
    let (front, text) = parts(text)?;
    let id: Id = one(&front["id"]).unwrap_or_default().parse()?;
    if id.prefix != project.prefix {
        return Err(anyhow!("{id} is no id of this project"));
    }
    let column = one(&front["status"]).unwrap_or_default();
    let labels = many(&front["labels"]);
    let has = |label: &str| labels.iter().any(|l| l == label);
    let references = many(&front["references"]);
    // One that two programs set at once is there twice: the later one holds
    let property = |name: &str| {
        let found = references
            .iter()
            .filter_map(|r| r.strip_prefix(name)?.strip_prefix(':'));
        found.last().map(decode)
    };
    let state = match column.as_str() {
        "Done" if has("dropped") => "DROP",
        "Done" => "DONE",
        "Running" => "DOING",
        "Needs you" => "WAIT",
        "Ideas" | "Ready" if has("next") => "NEXT",
        "Ideas" if has("wait") => "WAIT",
        _ => "TODO",
    };
    let mut tags: Vec<String> = labels
        .iter()
        .filter(|l| !l.starts_with("repo:") && !MARKS.contains(&l.as_str()))
        .cloned()
        .collect();
    if column == "Ready" {
        tags.push(READY.to_owned());
    }
    let done = column == "Done";
    let history = front["workflow_history"].as_sequence();
    let history: Vec<&Value> = history.into_iter().flatten().collect();
    let author = |entry: &Value| one(&entry["author"]).map(|name| role(&name, names));
    // Only the entry of a card that is made has a state and none before it
    let made = history
        .first()
        .filter(|m| m["from"].is_null() && !m["status"].is_null());
    let created_by = made.and_then(|m| author(m));
    let given = history.iter().rfind(|m| m["assignee"].is_sequence());
    let owner = many(&front["assignee"]).first().map(|o| role(o, names));
    let owner_by = match given {
        _ if owner.is_none() => None,
        Some(entry) => author(entry),
        // Given to someone else since it was made, by a program that does not say who did it
        None if !front["field_updated_at"]["assignee"].is_null() => None,
        None => created_by.clone(),
    };
    let updated = one(&front["updated_date"]).unwrap_or_default();
    let closed = done.then(|| {
        let ends = history
            .iter()
            .filter(|m| one(&m["status"]).as_deref() == Some("Done"));
        ends.filter_map(|m| one(&m["at"]))
            .last()
            .unwrap_or(updated.clone())
    });
    let priority = one(&front["priority"]).and_then(|p| {
        let known = PRIORITIES.iter().find(|(_, name)| *name == p)?;
        Some(known.0.to_owned())
    });
    let (body, notes) = sections(&text);
    let item = Item {
        brief_file: None,
        id,
        state: Some(state.to_owned()),
        priority,
        title: one(&front["title"]).unwrap_or_default(),
        repo: labels
            .iter()
            .find_map(|l| l.strip_prefix("repo:"))
            .unwrap_or(&project.name)
            .to_owned(),
        parent: one(&front["parent_task_id"]).and_then(|id| id.parse().ok()),
        tags,
        owner,
        queue: property("queue"),
        workspace: property("workspace"),
        milestone: one(&front["milestone"]).map(|m| milestones.get(&m).cloned().unwrap_or(m)),
        order: None,
        agent: property("agent"),
        brief: property("brief"),
        model: property("model"),
        go: has("now"),
        created: one(&front["created_date"]).map(|t| local(&t)),
        closed: closed.map(|t| local(&t)),
        created_by,
        owner_by,
        questions: Some(questions(&text, names)),
        done,
        clone: None,
        body,
        notes,
    };
    Ok(Card {
        item,
        column,
        place: front["ordinal"].as_f64(),
        updated,
        references,
    })
}

/// The text of a card, its criteria and its plan with it, and its comments, newest first.
fn sections(text: &str) -> (String, Vec<Note>) {
    let (begin, end) = ("<!-- COMMENTS:BEGIN -->", "<!-- COMMENTS:END -->");
    let (above, comments, below) = match text.split_once(begin) {
        Some((above, rest)) => {
            let (comments, below) = rest.split_once(end).unwrap_or((rest, ""));
            let above = above.trim_end();
            (
                above.strip_suffix("## Comments").unwrap_or(above),
                comments,
                below,
            )
        }
        None => (text, "", ""),
    };
    let marks = ["SECTION:", "AC:", "DOD:", "QUESTIONS:"];
    let is_mark = |line: &&str| {
        line.strip_prefix("<!-- ")
            .is_some_and(|l| l.ends_with("-->") && marks.iter().any(|m| l.starts_with(m)))
    };
    let body: Vec<&str> = above
        .lines()
        .chain(below.lines())
        .filter(|l| !is_mark(l))
        .collect();
    let body = body.join("\n");
    let body = body.trim();
    let body = body.strip_prefix("## Description\n").unwrap_or(body).trim();

    let mut notes = Vec::new();
    let mut blocks = Vec::from([Vec::new()]);
    for line in comments.lines() {
        if line.trim() == "---" {
            blocks.push(Vec::new());
        } else if let Some(block) = blocks.last_mut() {
            block.push(line);
        }
    }
    for pair in blocks.chunks_exact(2) {
        let about = |key| pair[0].iter().find_map(|l: &&str| l.strip_prefix(key));
        let text = pair[1].join("\n").trim().to_owned();
        notes.push(Note {
            time: about("created:").map(local).unwrap_or_default(),
            text: match about("author:") {
                Some(author) => format!("{}: {text}", author.trim()),
                None => text,
            },
        });
    }
    notes.reverse();
    (body.to_owned(), notes)
}

/// The questions of a card. Their texts are quoted, so a line that begins otherwise is Backlog.md's own.
fn questions(
    text: &str,
    names: &BTreeMap<String, String>,
) -> Vec<Question> {
    let section = text
        .rsplit_once("\n<!-- SECTION:QUESTIONS:BEGIN -->\n")
        .map_or("", |(_, rest)| rest);
    let said = |line: &str| {
        let (at, by) = match line.split_once(" by ") {
            Some((at, by)) => (at, Some(role(by.trim(), names))),
            None => (line, None),
        };
        Said { by, at: local(at) }
    };
    let mut found: Vec<Question> = Vec::new();
    for line in section.lines() {
        if line == "<!-- SECTION:QUESTIONS:END -->" {
            break;
        } else if let Some(number) = line.strip_prefix("### Q") {
            found.extend(number.trim().parse().ok().map(|number| Question {
                number,
                asked: Said::default(),
                answers: Vec::new(),
            }));
        } else if let Some(last) = found.last_mut() {
            if let Some(rest) = line.strip_prefix("Asked ") {
                last.asked = said(rest);
            } else if let Some(rest) = line.strip_prefix("Answered ") {
                last.answers.push(said(rest));
            }
        }
    }
    found
}

fn priority_flag(text: &str) -> Result<String> {
    let letter = letter(text)?.to_string();
    let name = PRIORITIES.iter().find(|(l, _)| *l == letter);
    Ok(format!("--priority={}", name.map_or("", |(_, n)| n)))
}

/// Refuse TAGS that are labels with a meaning of their own.
fn own_words(tags: &[String]) -> Result<()> {
    match tags
        .iter()
        .find(|t| **t == READY || MARKS.contains(&t.as_str()))
    {
        Some(tag) => Err(anyhow!(
            "{tag} is no tag on the board: it is set with `tracker state` or `tracker go`"
        )),
        None => Ok(()),
    }
}

/// TEXT without what Backlog.md takes for its own marks, as bin/neom-board-fill writes it.
fn guard(text: &str) -> String {
    let marks = ["SECTION:", "COMMENT:", "COMMENTS:", "AC:", "DOD:"];
    let lines: Vec<&str> = text
        .split('\n')
        .map(|l| if l.trim() == "---" { "- - -" } else { l })
        .collect();
    let text = lines.join("\n");
    let mut parts = text.split("<!--");
    let mut out = parts.next().unwrap_or_default().to_owned();
    for part in parts {
        let own = marks.iter().any(|m| part.trim_start().starts_with(m));
        out.push_str(if own { "<!- -" } else { "<!--" });
        out.push_str(part);
    }
    out
}

/// TEXT as part of a list that is split at commas and trimmed.
fn encode(text: &str) -> String {
    text.trim()
        .replace('%', "%25")
        .replace(',', "%2C")
        .replace('\n', "%0A")
}

fn decode(text: &str) -> String {
    text.replace("%0A", "\n")
        .replace("%2C", ",")
        .replace("%25", "%")
}

#[cfg(test)]
mod tests {
    use super::*;

    const CARD: &str = "---
id: TASK-7
title: 'Paint it: red'
status: Ideas
assignee:
  - '@mechanic'
created_date: '2026-12-28T14:13:00Z'
labels:
  - 'repo:launcher'
  - later
  - next
  - now
milestone: m-0
dependencies: []
references:
  - 'brief:one%2C two%0Athree'
  - 'agent:researcher'
  - 'https://example.org/a'
parent_task_id: TASK-2
priority: high
ordinal: 1500
workflow_history:
  - at: '2026-12-29T10:00:00Z'
    status: Done
  - at: '2026-12-30T10:00:00Z'
    status: Ideas
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The text.

---
more
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 It is red
<!-- AC:END -->

## Comments

<!-- COMMENTS:BEGIN -->
created: 2026-12-28T14:13:00Z

---

the first

---

author: @agent
created: 2026-12-28T15:13:00Z

---

the second
- a point

---
<!-- COMMENTS:END -->
";

    fn read(text: &str) -> Card {
        let names = BTreeMap::from([("mechanic".into(), "Ada".into())]);
        let milestones = HashMap::from([("m-0".into(), "2.0".into())]);
        let project = Project::read("", "/none".into()).unwrap();
        card(text, &milestones, &names, &project).unwrap()
    }

    #[test]
    fn a_card_has_every_field_of_an_item() {
        let Item {
            state,
            priority,
            title,
            repo,
            parent,
            tags,
            owner,
            milestone,
            agent,
            brief,
            go,
            closed,
            body,
            notes,
            ..
        } = read(CARD).item;
        let text = |t: &str| Some(t.to_owned());
        assert_eq!((state, priority), (text("NEXT"), text("A")));
        assert_eq!(
            (title.as_str(), repo.as_str()),
            ("Paint it: red", "launcher")
        );
        assert_eq!((parent, tags), (Some(2.into()), vec!["later".to_owned()]));
        assert_eq!((owner, milestone), (text("mechanic"), text("2.0")));
        for (assignee, wanted) in [
            ("Ada", "mechanic"),
            ("@ada", "mechanic"),
            ("Mechanic", "mechanic"),
            ("manager", "manager"),
            ("Someone", "Someone"),
        ] {
            let card = read(&CARD.replace("@mechanic", assignee));
            assert_eq!(card.item.owner.as_deref(), Some(wanted), "{assignee}");
        }
        assert_eq!(
            (agent, brief),
            (text("researcher"), text("one, two\nthree"))
        );
        assert_eq!((go, closed), (true, None), "it was opened again");
        assert_eq!(
            body,
            "The text.\n\n---\nmore\n\n## Acceptance Criteria\n- [ ] #1 It is red"
        );
        let notes: Vec<&str> = notes.iter().map(|n| n.text.as_str()).collect();
        assert_eq!(notes, ["@agent: the second\n- a point", "the first"]);
    }

    #[test]
    fn a_card_says_who_asked_and_who_gave_it_to_whom() {
        let by = |history: &str| {
            let item = read(&CARD.replace("workflow_history:\n", &format!("{history}\n"))).item;
            (item.created_by, item.owner_by)
        };
        let ada = || Some("mechanic".to_owned());
        let made = "workflow_history:
  - at: '2026-12-28T14:13:00Z'
    author: '@Ada'
    status: Ideas";
        assert_eq!(by(made), (ada(), ada()));
        assert_eq!(by("workflow_history:").0, None, "its start is not known");
        let given = format!("{made}\n  - at: '2026-12-28T14:14:00Z'\n    assignee:\n      - Ada");
        assert_eq!(by(&given), (ada(), None), "given on the page");
        let older = format!("field_updated_at:\n  assignee: '2026-12-28T14:14:00Z'\n{made}");
        assert_eq!(by(&older), (ada(), None), "no one wrote down who");

        assert_eq!(read(CARD).item.questions, Some(Vec::new()));
        let asked = "
## Questions & answers

<!-- SECTION:QUESTIONS:BEGIN -->
### Q1

Asked 2027-01-01T16:52:24Z by @Ada

> Answered 2027-01-01T16:52:24Z by @Eve

Answered 2027-01-01T19:17:24Z

> yes

### Q3

Asked 2027-01-01T19:18:25Z by @Someone

> and now?
<!-- SECTION:QUESTIONS:END -->
";
        let found = read(&format!("{CARD}{asked}")).item.questions.unwrap();
        let said = |by: Option<&str>, at| Said {
            by: by.map(str::to_owned),
            at: local(at),
        };
        let question = |number, asked, answers| Question {
            number,
            asked,
            answers,
        };
        assert_eq!(
            found,
            [
                question(
                    1,
                    said(Some("mechanic"), "2027-01-01T16:52:24Z"),
                    vec![said(None, "2027-01-01T19:17:24Z")]
                ),
                question(3, said(Some("Someone"), "2027-01-01T19:18:25Z"), vec![]),
            ]
        );
    }

    #[test]
    fn a_file_that_is_no_card_costs_no_other() {
        let dir = std::env::temp_dir().join(format!("tracker-cards-{}", std::process::id()));
        std::fs::create_dir_all(dir.join("tasks")).unwrap();
        for (name, text) in [
            ("7 - a", CARD.as_bytes()),
            ("8 - b", b"---\nid: TASK-8\ntitle: \xff\n---\n"),
            ("9 - c", b"---\nid: [\n---\n"),
        ] {
            std::fs::write(dir.join(format!("tasks/task-{name}.md")), text).unwrap();
        }
        let board = Board::open(dir).unwrap();
        let ids: Vec<Id> = board.items().unwrap().into_iter().map(|i| i.id).collect();
        assert_eq!(ids, [7.into(), 8.into()]);
        std::fs::remove_dir_all(&board.dir).unwrap();
    }

    #[test]
    fn projects_are_one_board_in_which_a_card_of_the_first_keeps_its_number() {
        let top = std::env::temp_dir().join(format!("tracker-projects-{}", std::process::id()));
        let write = |file: &str, text: &str| {
            let path = top.join(file);
            std::fs::create_dir_all(path.parent().unwrap()).unwrap();
            std::fs::write(path, text).unwrap();
        };
        write(
            "backlog/config.yml",
            "projects: [./a, ./w, ./twin, ./none, ../out]\n",
        );
        write("a/backlog/config.yml", "task_prefix: task\n");
        write(
            "w/backlog/config.yml",
            "task_prefix: wow\nlabels: ['repo:wow-mcp']\n",
        );
        write("twin/backlog/config.yml", "task_prefix: WOW\n");
        write("a/backlog/tasks/task-7 - a.md", CARD);
        let card = |text: &str| text.replace("TASK-", "WOW-").replace("1500", "1400");
        write("w/backlog/tasks/wow-7 - a.md", &card(CARD));
        let bare = CARD.replace("  - 'repo:launcher'\n", "");
        write(
            "w/backlog/completed/wow-3 - b.md",
            &card(&bare.replace("TASK-7", "TASK-3")),
        );
        write(
            "w/backlog/tasks/task-9 - c.md",
            &CARD.replace("TASK-7", "TASK-9"),
        );

        let board = Board::open(top.join("backlog")).unwrap();
        let items = board.items().unwrap();
        let found: Vec<_> = items
            .iter()
            .map(|i| {
                let parent = i.parent.as_ref().unwrap();
                (
                    i.id.to_string(),
                    parent.to_string(),
                    i.repo.as_str(),
                    i.order,
                )
            })
            .collect();
        let row =
            |id: &str, parent: &str, repo, order| (id.into(), parent.into(), repo, Some(order));
        assert_eq!(
            found,
            [
                row("WOW-3", "WOW-2", "w", 1),
                row("7", "2", "launcher", 3),
                row("WOW-7", "WOW-2", "launcher", 2),
            ]
        );
        let json = item::list(&items, None, None, None, Some(&"wow-7".parse().unwrap())).unwrap();
        assert!(json.contains("\"id\":\"WOW-7\"") && json.contains("\"parent\":\"WOW-2\""));
        for id in ["TASK-7", "task-7", "7"] {
            assert_eq!(id.parse::<Id>().unwrap(), 7.into());
        }
        for id in ["", "-7", "WOW-", "W W-7", "WOW-7.1"] {
            assert!(id.parse::<Id>().is_err(), "{id}");
        }
        let of = |repo| board.project_of(repo).name.as_str();
        assert_eq!(["wow-mcp", "w", "a", "other"].map(of), ["w", "w", "a", "a"]);
        std::fs::remove_dir_all(&top).unwrap();
    }

    #[test]
    fn a_dragged_card_is_in_the_state_of_its_column() {
        let state = |column: &str, label: &str| {
            let text = CARD.replace("status: Ideas\na", &format!("status: {column}\na"));
            let item = read(&text.replace("  - next\n", &format!("  - {label}\n"))).item;
            let ready = item.tags.contains(&READY.to_owned());
            (item.state.unwrap(), ready)
        };
        for (column, label, wanted) in [
            ("Ideas", "x", "TODO"),
            ("Ideas", "wait", "WAIT"),
            ("Needs you", "next", "WAIT"),
            ("Ready", "x", "TODO"),
            ("Ready", "wait", "TODO"),
            ("Ready", "next", "NEXT"),
            ("Running", "wait", "DOING"),
            ("Done", "next", "DONE"),
            ("Done", "dropped", "DROP"),
        ] {
            let wanted = (wanted.to_owned(), column == "Ready");
            assert_eq!(state(column, label), wanted, "{column} {label}");
        }
    }
}
