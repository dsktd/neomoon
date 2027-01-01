//! The tracker CLI. The items are in the org file (`org.rs`), or on the board (`board.rs`) once
//! `bin/neom-board-fill --switch` has run on this host: it leaves a link in the org file's place, which
//! an older tracker refuses, to read as well as to write. The org file is read as it is; a write
//! takes an exclusive lock on a lock file beside it, changes only the lines it must and renames a
//! temporary file over it.

mod board;
mod item;
mod org;

use std::env::args;
use std::env::var_os;
use std::fs::File;
use std::fs::OpenOptions;
use std::fs::TryLockError;
use std::hash::BuildHasher;
use std::hash::RandomState;
use std::io::ErrorKind;
use std::io::Read;
use std::io::Write;
use std::io::stdin;
use std::os::unix::fs::OpenOptionsExt;
use std::path::Path;
use std::path::PathBuf;
use std::process::Command;
use std::process::exit;
use std::thread::sleep;
use std::time::Duration;
use std::time::Instant;

use anyhow::Context;
use anyhow::Result;
use anyhow::anyhow;
use board::Board;
use chrono::DateTime;
use chrono::Local;
use chrono::TimeDelta;
use item::Id;
use item::Item;
use item::New;
use item::Store;
use org::Doc;

const HELP: &str = "\
Usage: tracker list [state open|closed|all|KEYWORD] [tag TAG] [repo REPO] [id ID]
       tracker show ID
       tracker add repo REPO title TITLE [body TEXT] [prio a|b|c] [tags T1,T2] [parent ID]
       tracker state ID todo|next|doing|wait|done|drop
       tracker note ID TEXT|-        (- reads the text from stdin)
       tracker set ID PROPERTY VALUE (priority and title set those)
       tracker tag ID add|del TAG
       tracker start ID [repo R]...  (workspace ID-slug under ~/claude with a worktree
                                      per repo, default the issue's project; sets
                                      :WORKSPACE: and DOING; prints the paths)
       tracker done ID               (removes the workspace if every worktree is clean
                                      and merged; sets DONE; never forces)
       tracker archive               (moves DONE/DROP entries closed over 14 days ago
                                      to archive.org beside the file; prints their ids;
                                      on the board the page does it)
       tracker next                  (the NEXT queue in order, each a prepared agent: AGENT type, BRIEF
                                      text (a file's content when the property is a path), MODEL, GO;
                                      the first entry is the one to launch)
       tracker go ID                 (flag NEXT entry ID go-now and move it to the top)
       tracker move ID up|down|top|bottom   (reorder a NEXT entry; ORDER property)
       tracker help
Any verb takes --op-id OP last: the same OP again does nothing and succeeds
(the last 64 are kept in the file beside the tracker file, with .ops for .org).
Reads print JSON, writes the entry's id: a number, and for a card of another project
than the first its whole id, WOW-99. The file is $TRACKER_FILE, default
~/claude/context/tracker.org. Where a link is in its place the items are the
cards of the board, the folder backlog beside it, written by `backlog`. There
a card in Ready has the tag ready, and one in Needs you is WAIT. The property OWNER
is a role's key here, and its name on the card (roles.json in that folder, else
~/claude/.services/identities/roles.json). Only a card has created_by, owner_by (who
gave it to its owner) and questions: [{number, by, at, answers: [{by, at}]}]; no
`by` is the user, or someone who gave no name.";

/// Repositories whose work happens elsewhere, with the reason `start` gives.
const NO_WORKSPACE: [(&str, &str); 3] = [
    ("neomoon", "work happens on main in ~/claude/_tools/neomoon"),
    (
        "dotfiles",
        "work happens in ~/claude/_tools/dotfiles on nixnixnix",
    ),
    ("treebundel", "the user's own project, hands-off"),
];

fn home() -> Result<PathBuf> {
    var_os("HOME")
        .map(PathBuf::from)
        .ok_or(anyhow!("HOME is not set"))
}

/// `KEY VALUE` pairs from ARGS, each key one of KEYS.
fn pairs(
    args: &[String],
    keys: &[&str],
) -> Result<Vec<(String, String)>> {
    let mut found = Vec::new();
    let mut rest = args;
    while let [key, value, tail @ ..] = rest {
        if !keys.contains(&key.as_str()) {
            return Err(anyhow!("Unknown keyword {key}; one of {}", keys.join(", ")));
        }
        found.push((key.clone(), value.clone()));
        rest = tail;
    }
    if let [key] = rest {
        return Err(anyhow!("{key} needs a value"));
    }
    Ok(found)
}

fn get<'a>(
    pairs: &'a [(String, String)],
    key: &str,
) -> Option<&'a String> {
    pairs.iter().find(|(k, _)| k == key).map(|(_, v)| v)
}

fn git(
    dir: &Path,
    args: &[&str],
) -> Result<String> {
    let out = Command::new("git").arg("-C").arg(dir).args(args).output()?;
    if !out.status.success() {
        return Err(anyhow!(
            "git {}: {}",
            args.join(" "),
            String::from_utf8_lossy(&out.stderr).trim()
        ));
    }
    Ok(String::from_utf8_lossy(&out.stdout).into_owned())
}

/// Fetch `origin`; dsktd org clones need the org token's credential helper.
fn fetch(
    home: &Path,
    bare: &Path,
) -> Result<()> {
    let url = git(bare, &["remote", "get-url", "origin"])?;
    let ghd = var_os("TRACKER_GHD")
        .map(PathBuf::from)
        .unwrap_or_else(|| home.join("claude/_tools/neomoon/bin/ghd"));
    if url.trim().starts_with("https://github.com/dsktd/") && ghd.exists() {
        let helper = format!("credential.helper=!{} auth git-credential", ghd.display());
        git(bare, &["-c", "credential.helper=", "-c", &helper, "fetch"])?;
    } else {
        git(bare, &["fetch"])?;
    }
    Ok(())
}

/// The one place that knows the layout: the bare clone and a workspace's worktree.
fn bare_dir(
    home: &Path,
    repo: &str,
) -> PathBuf {
    home.join("claude/.bare").join(format!("{repo}.git"))
}

fn workspace_dir(
    home: &Path,
    ws: &str,
) -> PathBuf {
    home.join("claude").join(ws)
}

fn worktree_dir(
    home: &Path,
    ws: &str,
    repo: &str,
) -> PathBuf {
    workspace_dir(home, ws).join(repo)
}

/// `id-slug`: lowercase words of the title, at most 5 and 40 characters.
fn workspace_name(
    id: &str,
    title: &str,
) -> String {
    let lower = title.to_lowercase();
    let words: Vec<String> = lower
        .split(|c: char| !c.is_ascii_alphanumeric())
        .filter(|w| !w.is_empty())
        .take(5)
        .map(str::to_owned)
        .collect();
    let slug: String = words.join("-").chars().take(40).collect();
    format!("{id}-{}", slug.trim_end_matches('-'))
}

fn default_branch(bare: &Path) -> Result<String> {
    Ok(git(bare, &["symbolic-ref", "--short", "HEAD"])?
        .trim()
        .to_owned())
}

/// Open PATH as OPTIONS say, only if it is a regular file. Every role can write the folder of
/// the tracker file: a link there is not followed and a pipe is not waited on.
fn open(
    options: &mut OpenOptions,
    path: &Path,
) -> Result<File> {
    let opened = options
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(path);
    let odd = match &opened {
        Ok(file) => !file.metadata()?.is_file(),
        // A link, and a pipe or socket opened to write
        Err(e) => matches!(e.raw_os_error(), Some(libc::ELOOP | libc::ENXIO)),
    };
    if odd {
        return Err(anyhow!("{}: refused, not a regular file", path.display()));
    }
    opened.with_context(|| path.display().to_string())
}

/// The file at PATH opened to read, None when there is none.
fn existing(path: &Path) -> Result<Option<File>> {
    match open(File::options().read(true), path) {
        Err(e)
            if e.downcast_ref::<std::io::Error>()
                .is_some_and(|e| e.kind() == ErrorKind::NotFound) =>
        {
            Ok(None)
        }
        file => file.map(Some),
    }
}

/// The text of the file at PATH, empty when there is none.
fn text(path: &Path) -> Result<String> {
    let mut text = String::new();
    if let Some(mut file) = existing(path)? {
        file.read_to_string(&mut text)
            .with_context(|| path.display().to_string())?;
    }
    Ok(text)
}

/// Put TEXT in the place of the file at PATH, with its permissions: a new file beside it,
/// renamed over it.
fn replace(
    path: &Path,
    text: &str,
) -> Result<()> {
    let old = existing(path)?;
    let tmp = PathBuf::from(format!(
        "{}.{:016x}.tmp",
        path.display(),
        RandomState::new().hash_one(0)
    ));
    let mut new = open(File::options().write(true).create_new(true), &tmp)?;
    let put = || -> Result<()> {
        if let Some(old) = old {
            new.set_permissions(old.metadata()?.permissions())?;
        }
        new.write_all(text.as_bytes())?;
        Ok(std::fs::rename(&tmp, path)?)
    };
    put().inspect_err(|_| drop(std::fs::remove_file(&tmp)))
}

/// The file as it is now; only the header when it does not exist or is empty, so the
/// first edit writes the states every command knows.
fn read(file: &Path) -> Result<Doc> {
    let text = text(file)?;
    Ok(Doc::parse(if text.is_empty() {
        org::HEADER
    } else {
        &text
    }))
}

/// A time as Org writes an inactive one.
fn stamp_of(time: DateTime<Local>) -> String {
    time.format("[%Y-%m-%d %a %H:%M]").to_string()
}

/// The time stamp an edit writes.
fn stamp() -> String {
    stamp_of(Local::now())
}

const LOCK_WAIT: Duration = Duration::from_secs(10);

/// The lock of FILE, held until it is dropped; an error when it is not free within WAIT.
fn lock(
    file: &Path,
    wait: Duration,
) -> Result<File> {
    let path = PathBuf::from(format!("{}.lock", file.display()));
    let lock = open(File::options().create(true).append(true), &path)?;
    let end = Instant::now() + wait;
    loop {
        match lock.try_lock() {
            Ok(()) => return Ok(lock),
            Err(TryLockError::Error(e)) => return Err(e.into()),
            Err(TryLockError::WouldBlock) if Instant::now() < end => {
                sleep(Duration::from_millis(50))
            }
            Err(TryLockError::WouldBlock) => {
                return Err(anyhow!(
                    "{} is held by another program, nothing was changed: a tracker command that \
                     hangs, or a program of a role that can write this folder (see lslocks)",
                    path.display()
                ));
            }
        }
    }
}

/// Change FILE under its lock: read it, run CHANGE, write the result through a rename.
fn edit<T>(
    file: &Path,
    change: impl FnOnce(&mut Doc) -> Result<T>,
) -> Result<T> {
    std::fs::create_dir_all(file.parent().unwrap_or(Path::new(".")))?;
    let _lock = lock(file, LOCK_WAIT)?;
    let mut doc = read(file)?;
    let out = change(&mut doc)?;
    replace(file, &doc.text())?;
    Ok(out)
}

fn archive_file(file: &Path) -> PathBuf {
    file.with_file_name("archive.org")
}

/// The items in the org file.
struct Org<'a>(&'a Path);

impl Store for Org<'_> {
    fn items(&self) -> Result<Vec<Item>> {
        Ok(read(self.0)?.items())
    }

    fn add(
        &self,
        new: &New,
    ) -> Result<Id> {
        let above = read(&archive_file(self.0))?.max_id();
        edit(self.0, |doc| doc.add(above, new, &stamp())).map(Id::from)
    }

    fn set_state(
        &self,
        id: &Id,
        state: &str,
    ) -> Result<()> {
        edit(self.0, |doc| doc.set_state(id.number()?, state, &stamp()))
    }

    fn note(
        &self,
        id: &Id,
        text: &str,
    ) -> Result<()> {
        edit(self.0, |doc| doc.note(id.number()?, text, &stamp()))
    }

    fn set(
        &self,
        id: &Id,
        property: &str,
        value: &str,
    ) -> Result<()> {
        edit(self.0, |doc| doc.set(id.number()?, property, value))
    }

    fn tag(
        &self,
        id: &Id,
        action: &str,
        tag: &str,
    ) -> Result<()> {
        edit(self.0, |doc| doc.tag(id.number()?, action, tag))
    }

    fn move_to(
        &self,
        id: &Id,
        place: &str,
    ) -> Result<()> {
        edit(self.0, |doc| doc.move_to(id.number()?, place))
    }

    /// Move the entries closed over 14 days ago to archive.org beside the file; their ids as JSON.
    fn archive(&self) -> Result<String> {
        let cutoff = Local::now() - TimeDelta::days(14);
        edit(self.0, |doc| {
            let moved = doc.archive(&cutoff.format("%Y-%m-%d %H:%M").to_string());
            let ids: Vec<String> = moved
                .iter()
                .filter_map(|m| m.0)
                .map(|id| id.to_string())
                .collect();
            if !moved.is_empty() {
                edit(&archive_file(self.0), |old| {
                    old.paste(moved);
                    Ok(())
                })?;
            }
            Ok(format!("[{}]", ids.join(",")))
        })
    }
}

/// Where the items are: a link in FILE's place says that they are on the board beside it. It is
/// not followed.
fn store(file: &Path) -> Result<Box<dyn Store + '_>> {
    if !file.is_symlink() {
        return Ok(Box::new(Org(file)));
    }
    let dir = file.with_file_name("backlog");
    if !dir.join("config.yml").is_file() {
        return Err(anyhow!(
            "{} is a link, which says that the items are on the board, and {} has none",
            file.display(),
            dir.display()
        ));
    }
    Ok(Box::new(Board::open(dir)?))
}

fn start(
    home: &Path,
    store: &dyn Store,
    id: &Id,
    repos: &[String],
) -> Result<()> {
    let items = store.items()?;
    let item = item::find(&items, id)?;
    let repos = if repos.is_empty() {
        vec![item.clone.clone().unwrap_or(item.repo.clone())]
    } else {
        repos.to_vec()
    };
    for repo in &repos {
        if let Some((_, why)) = NO_WORKSPACE.iter().find(|(name, _)| name == repo) {
            return Err(anyhow!("{repo} has no workspaces: {why}"));
        }
        if !bare_dir(home, repo).is_dir() {
            return Err(anyhow!("No bare clone {}", bare_dir(home, repo).display()));
        }
    }
    let ws = match &item.workspace {
        Some(linked) if !linked.is_empty() => linked.clone(),
        _ => workspace_name(&id.to_string(), &item.title),
    };
    for repo in &repos {
        let path = worktree_dir(home, &ws, repo);
        if !path.exists() {
            let bare = bare_dir(home, repo);
            fetch(home, &bare)?;
            let base = format!("origin/{}", default_branch(&bare)?);
            git(
                &bare,
                &[
                    "worktree",
                    "add",
                    &path.to_string_lossy(),
                    "-b",
                    &format!("feature/{ws}"),
                    &base,
                ],
            )?;
        }
        println!("{}", path.display());
    }
    store.set(id, "WORKSPACE", &ws)?;
    store.set_state(id, "doing")
}

fn finish(
    home: &Path,
    store: &dyn Store,
    id: &Id,
) -> Result<()> {
    let items = store.items()?;
    let ws = item::find(&items, id)?.workspace.clone();
    let ws = ws
        .filter(|ws| !ws.is_empty())
        .ok_or(anyhow!("#{id} has no workspace"))?;
    let dir = workspace_dir(home, &ws);
    let mut trees = Vec::new();
    for entry in std::fs::read_dir(&dir)? {
        let path = entry?.path();
        if path.join(".git").exists() {
            trees.push(path);
        }
    }
    for tree in &trees {
        let repo = tree.file_name().unwrap().to_string_lossy();
        if !git(tree, &["status", "--porcelain"])?.is_empty() {
            return Err(anyhow!("{repo} is dirty"));
        }
        let base = format!("origin/{}", default_branch(&bare_dir(home, &repo))?);
        if git(tree, &["cherry", &base, "HEAD"])?
            .lines()
            .any(|l| l.starts_with('+'))
        {
            return Err(anyhow!("{repo} has commits not in {base}"));
        }
    }
    for tree in &trees {
        let repo = tree.file_name().unwrap().to_string_lossy();
        git(
            &bare_dir(home, &repo),
            &["worktree", "remove", &tree.to_string_lossy()],
        )?;
    }
    std::fs::remove_dir(&dir)?;
    store.set_state(id, "done")
}

/// Run one verb: JSON for a read, the entry's id for a write.
fn run_verb(
    home: &Path,
    file: &Path,
    args: &[String],
) -> Result<String> {
    let store = store(file)?;
    let strings: Vec<&str> = args.iter().map(String::as_str).collect();
    // The id of the write's entry
    let wrote = |id: &Id, result: Result<()>| result.map(|()| id.to_string());
    Ok(match strings.as_slice() {
        ["list", ..] => {
            let pairs = pairs(&args[1..], &["state", "tag", "repo", "id"])?;
            let id: Option<Id> = get(&pairs, "id").map(|t| t.parse()).transpose()?;
            item::list(
                &store.items()?,
                get(&pairs, "state").map(String::as_str),
                get(&pairs, "tag").map(String::as_str),
                get(&pairs, "repo").map(String::as_str),
                id.as_ref(),
            )?
        }
        ["show", id] => item::show(&store.items()?, &id.parse()?)?,
        ["add", ..] => {
            let pairs = pairs(
                &args[1..],
                &["repo", "title", "body", "prio", "tags", "parent"],
            )?;
            let repo = get(&pairs, "repo").ok_or(anyhow!("add needs repo"))?;
            let title = get(&pairs, "title").ok_or(anyhow!("add needs title"))?;
            let tags: Vec<String> = get(&pairs, "tags")
                .map(|t| {
                    t.split(',')
                        .filter(|t| !t.is_empty())
                        .map(str::to_owned)
                        .collect()
                })
                .unwrap_or_default();
            let parent = get(&pairs, "parent").map(|t| t.parse()).transpose()?;
            store
                .add(&New {
                    repo,
                    title,
                    body: get(&pairs, "body").map(String::as_str),
                    priority: get(&pairs, "prio").map(String::as_str),
                    tags: &tags,
                    parent,
                })?
                .to_string()
        }
        ["state", id, state] => {
            let id = &id.parse()?;
            wrote(id, store.set_state(id, state))?
        }
        ["note", id, text] => {
            let text = if *text == "-" {
                let mut text = String::new();
                stdin().read_to_string(&mut text)?;
                text.trim_end().to_owned()
            } else {
                (*text).to_owned()
            };
            let id = &id.parse()?;
            wrote(id, store.note(id, &text))?
        }
        ["set", id, property, value] => {
            let id = &id.parse()?;
            wrote(id, store.set(id, property, value))?
        }
        ["tag", id, action @ ("add" | "del"), tag] => {
            let id = &id.parse()?;
            wrote(id, store.tag(id, action, tag))?
        }
        ["next"] => item::next(&store.items()?)?,
        ["move", id, place @ ("up" | "down" | "top" | "bottom")] => {
            let id = &id.parse()?;
            wrote(id, store.move_to(id, place))?
        }
        ["go", id] => {
            let id = &id.parse()?;
            // The move first: it refuses an entry that is not NEXT
            wrote(
                id,
                store
                    .move_to(id, "top")
                    .and_then(|()| store.set(id, "GO", "t")),
            )?
        }
        ["archive"] => store.archive()?,
        ["start", id, ..] => {
            let repos = pairs(&args[2..], &["repo"])?;
            let repos: Vec<String> = repos.into_iter().map(|(_, v)| v).collect();
            start(home, &*store, &id.parse()?, &repos)?;
            String::new()
        }
        ["done", id] => {
            finish(home, &*store, &id.parse()?)?;
            String::new()
        }
        _ => return Err(anyhow!("{HELP}")),
    })
}

/// ARGS without a trailing `--op-id OP`, and the OP.
fn split_op(mut args: Vec<String>) -> (Vec<String>, Option<String>) {
    let n = args.len();
    if n > 2 && args[n - 2] == "--op-id" {
        let op = args.pop();
        args.pop();
        return (args, op);
    }
    (args, None)
}

/// Whether OP was done before, by the `.ops` file beside FILE.
fn op_seen(
    file: &Path,
    op: &str,
) -> Result<bool> {
    Ok(text(&file.with_extension("ops"))?
        .lines()
        .any(|line| line == op))
}

/// Note OP as done: the last 64 are kept.
fn op_note(
    file: &Path,
    op: &str,
) -> Result<()> {
    let ops = file.with_extension("ops");
    let seen = text(&ops)?;
    let kept: Vec<&str> = seen.lines().chain([op]).collect();
    let tail = &kept[kept.len().saturating_sub(64)..];
    replace(&ops, &(tail.join("\n") + "\n"))
}

fn run() -> Result<()> {
    let (args, op) = split_op(args().skip(1).collect());
    if args.is_empty() || args[0] == "help" {
        println!("{HELP}");
        return Ok(());
    }
    let home = home()?;
    let file = match var_os("TRACKER_FILE") {
        Some(file) => PathBuf::from(file),
        None => home.join("claude/context/tracker.org"),
    };
    if let Some(op) = &op
        && op_seen(&file, op)?
    {
        return Ok(());
    }
    let out = run_verb(&home, &file, &args)?;
    if let Some(op) = &op {
        op_note(&file, op)?;
    }
    if !out.is_empty() {
        println!("{out}");
    }
    Ok(())
}

fn main() {
    if let Err(err) = run() {
        eprintln!("tracker: {err:#}");
        exit(1);
    }
}

#[cfg(test)]
mod tests {
    use std::os::unix::fs::symlink;

    use super::*;

    #[test]
    fn a_new_or_empty_file_starts_with_the_header() {
        let dir = std::env::temp_dir().join(format!("tracker-new-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let file = dir.join("t.org");
        assert_eq!(read(&file).unwrap().text(), org::HEADER);
        edit(&file, |_| Ok(())).unwrap();
        assert_eq!(std::fs::read_to_string(&file).unwrap(), org::HEADER);
        std::fs::write(&file, "").unwrap();
        assert_eq!(read(&file).unwrap().text(), org::HEADER);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn an_op_id_is_split_off_and_noted_once() {
        let words = ["move", "3", "up", "--op-id", "o1"].map(String::from);
        let (args, op) = split_op(words.to_vec());
        assert_eq!(args, ["move", "3", "up"]);
        assert_eq!(op.as_deref(), Some("o1"));
        let (args, op) = split_op(vec!["list".to_owned()]);
        assert_eq!((args.len(), op), (1, None));

        let dir = std::env::temp_dir().join(format!("tracker-op-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let file = dir.join("t.org");
        assert!(!op_seen(&file, "o1").unwrap());
        op_note(&file, "o1").unwrap();
        assert!(op_seen(&file, "o1").unwrap());
        assert!(!op_seen(&file, "o2").unwrap());
        for n in 0..70 {
            op_note(&file, &format!("x{n}")).unwrap();
        }
        assert!(!op_seen(&file, "o1").unwrap());
        assert!(op_seen(&file, "x69").unwrap());
        std::fs::remove_dir_all(&dir).unwrap();
    }

    /// An empty folder of its own for the test NAME.
    fn scratch(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("tracker-{name}-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn a_planted_link_is_never_followed() {
        // What was refused, and what the file the link leads to holds afterwards
        let planted = |name: &str, act: &dyn Fn(&Path) -> bool| {
            let dir = scratch("link");
            let victim = dir.join("victim");
            std::fs::write(&victim, "mine\n").unwrap();
            symlink(&victim, dir.join(name)).unwrap();
            let refused = act(&dir.join("t.org"));
            let text = std::fs::read_to_string(&victim).unwrap();
            std::fs::remove_dir_all(&dir).unwrap();
            (name.to_owned(), refused, text)
        };
        let edited = |file: &Path| edit(file, |_| Ok(())).is_err();
        let noted = |file: &Path| op_seen(file, "mine").is_err() && op_note(file, "o1").is_err();
        let found = [
            planted("t.org.tmp", &edited),
            planted("t.org", &edited),
            planted("t.org.lock", &edited),
            planted("t.ops", &noted),
        ];
        // The temporary file has another name, so a link at its old one is in no one's way
        let wanted = [
            ("t.org.tmp", false),
            ("t.org", true),
            ("t.org.lock", true),
            ("t.ops", true),
        ]
        .map(|(name, refused)| (name.to_owned(), refused, "mine\n".to_owned()));
        assert_eq!(found, wanted);
    }

    #[test]
    fn a_pipe_as_the_tracker_file_is_refused_at_once() {
        let dir = scratch("pipe");
        let file = dir.join("t.org");
        assert!(
            Command::new("mkfifo")
                .arg(&file)
                .status()
                .unwrap()
                .success()
        );
        assert!(read(&file).is_err());
        assert!(edit(&file, |_| Ok(())).is_err());
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_held_lock_ends_with_an_error() {
        let dir = scratch("held");
        let file = dir.join("t.org");
        let held = lock(&file, LOCK_WAIT).unwrap();
        let err = lock(&file, Duration::from_millis(120)).unwrap_err();
        assert!(err.to_string().contains("t.org.lock is held"), "{err}");
        drop(held);
        lock(&file, Duration::ZERO).unwrap();
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn edits_at_once_are_all_kept_and_old_entries_archived() {
        let dir = scratch("edits");
        let file = dir.join("t.org");
        let add = |title: &str| {
            Org(&file)
                .add(&New {
                    repo: "r",
                    title,
                    body: None,
                    priority: None,
                    tags: &[],
                    parent: None,
                })
                .unwrap()
        };
        std::thread::scope(|s| {
            for title in ["one", "two"] {
                s.spawn(move || {
                    for _ in 0..10 {
                        add(title);
                    }
                });
            }
        });
        assert_eq!(read(&file).unwrap().max_id(), 20);
        edit(&file, |doc| {
            doc.set_state(7, "done", "[2026-01-02 Fri 10:00]")
        })
        .unwrap();
        assert_eq!(Org(&file).archive().unwrap(), "[7]");
        assert!(item::show(&read(&file).unwrap().items(), &7.into()).is_err());
        assert!(item::show(&read(&archive_file(&file)).unwrap().items(), &7.into()).is_ok());
        let left = std::fs::read_dir(&dir).unwrap().count();
        assert_eq!(left, 4, "the two files and their locks, no temporary file");
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
