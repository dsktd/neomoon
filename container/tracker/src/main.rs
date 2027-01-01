//! The tracker CLI: it reads and edits the org file itself (`org.rs`), with no editor in
//! between. A read parses the file as it is; a write takes an exclusive lock on a lock file
//! beside it, changes only the lines it must and renames a temporary file over it.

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
                                      to archive.org beside the file; prints their ids)
       tracker next                  (the NEXT queue in order, each a prepared agent: AGENT type, BRIEF
                                      text (a file's content when the property is a path), MODEL, GO;
                                      the first entry is the one to launch)
       tracker go ID                 (flag NEXT entry ID go-now and move it to the top)
       tracker move ID up|down|top|bottom   (reorder a NEXT entry; ORDER property)
       tracker help
Any verb takes --op-id OP last: the same OP again does nothing and succeeds
(the last 64 are kept in the file beside the tracker file, with .ops for .org).
Reads print JSON, writes the entry's id. The file is $TRACKER_FILE, default
~/claude/context/tracker.org, read and edited in place under a lock
beside it.";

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

fn id(text: &str) -> Result<u64> {
    text.parse::<u64>()
        .map_err(|_| anyhow!("Not an id: {text}"))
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

/// `date +FORMAT`, DAYS days from now.
fn date(
    format: &str,
    days: i64,
) -> Result<String> {
    let out = Command::new("date")
        .env("LC_ALL", "C")
        .args(["-d", &format!("{days} days"), format])
        .output()?;
    Ok(String::from_utf8_lossy(&out.stdout).trim().to_owned())
}

/// The time stamp an edit writes, as Org writes an inactive one.
fn stamp() -> Result<String> {
    date("+[%Y-%m-%d %a %H:%M]", 0)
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

/// Move the entries closed over 14 days ago to archive.org beside FILE; their ids as JSON.
fn archive(file: &Path) -> Result<String> {
    let cutoff = date("+%Y-%m-%d %H:%M", -14)?;
    edit(file, |doc| {
        let moved = doc.archive(&cutoff);
        let ids: Vec<String> = moved
            .iter()
            .filter_map(|m| m.0)
            .map(|id| id.to_string())
            .collect();
        if !moved.is_empty() {
            edit(&archive_file(file), |old| {
                old.paste(moved);
                Ok(())
            })?;
        }
        Ok(format!("[{}]", ids.join(",")))
    })
}

fn start(
    home: &Path,
    file: &Path,
    id: u64,
    repos: &[String],
) -> Result<()> {
    let items = read(file)?.items();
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
    let stamp = stamp()?;
    edit(file, |doc| {
        doc.set(id, "WORKSPACE", &ws)?;
        doc.set_state(id, "doing", &stamp)
    })
}

fn finish(
    home: &Path,
    file: &Path,
    id: u64,
) -> Result<()> {
    let items = read(file)?.items();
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
    let stamp = stamp()?;
    edit(file, |doc| doc.set_state(id, "done", &stamp))
}

/// Run one verb: JSON for a read, the entry's id for a write.
fn run_verb(
    home: &Path,
    file: &Path,
    args: &[String],
) -> Result<String> {
    let strings: Vec<&str> = args.iter().map(String::as_str).collect();
    // The id of the write's entry
    let wrote = |id: u64, result: Result<()>| result.map(|()| id.to_string());
    Ok(match strings.as_slice() {
        ["list", ..] => {
            let pairs = pairs(&args[1..], &["state", "tag", "repo", "id"])?;
            let id = get(&pairs, "id").map(|t| id(t)).transpose()?;
            item::list(
                &read(file)?.items(),
                get(&pairs, "state").map(String::as_str),
                get(&pairs, "tag").map(String::as_str),
                get(&pairs, "repo").map(String::as_str),
                id,
            )?
        }
        ["show", id_] => item::show(&read(file)?.items(), id(id_)?)?,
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
            let parent = get(&pairs, "parent").map(|t| id(t)).transpose()?;
            let above = read(&archive_file(file))?.max_id();
            let stamp = stamp()?;
            edit(file, |doc| {
                doc.add(
                    above,
                    repo,
                    title,
                    get(&pairs, "body").map(String::as_str),
                    get(&pairs, "prio").map(String::as_str),
                    &tags,
                    parent,
                    &stamp,
                )
            })?
            .to_string()
        }
        ["state", id_, state] => {
            let (id, stamp) = (id(id_)?, stamp()?);
            wrote(id, edit(file, |doc| doc.set_state(id, state, &stamp)))?
        }
        ["note", id_, text] => {
            let text = if *text == "-" {
                let mut text = String::new();
                stdin().read_to_string(&mut text)?;
                text.trim_end().to_owned()
            } else {
                (*text).to_owned()
            };
            let (id, stamp) = (id(id_)?, stamp()?);
            wrote(id, edit(file, |doc| doc.note(id, &text, &stamp)))?
        }
        ["set", id_, property, value] => {
            let id = id(id_)?;
            wrote(id, edit(file, |doc| doc.set(id, property, value)))?
        }
        ["tag", id_, action @ ("add" | "del"), tag] => {
            let id = id(id_)?;
            wrote(id, edit(file, |doc| doc.tag(id, action, tag)))?
        }
        ["next"] => item::next(&read(file)?.items())?,
        ["move", id_, place @ ("up" | "down" | "top" | "bottom")] => {
            let id = id(id_)?;
            wrote(id, edit(file, |doc| doc.move_to(id, place)))?
        }
        ["go", id_] => {
            let id = id(id_)?;
            wrote(
                id,
                edit(file, |doc| {
                    doc.set(id, "GO", "t")?;
                    doc.move_to(id, "top")
                }),
            )?
        }
        ["archive"] => archive(file)?,
        ["start", id_, ..] => {
            let repos = pairs(&args[2..], &["repo"])?;
            let repos: Vec<String> = repos.into_iter().map(|(_, v)| v).collect();
            start(home, file, id(id_)?, &repos)?;
            String::new()
        }
        ["done", id_] => {
            finish(home, file, id(id_)?)?;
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
            edit(&file, |doc| {
                doc.add(
                    0,
                    "r",
                    title,
                    None,
                    None,
                    &[],
                    None,
                    "[2026-01-02 Fri 10:00]",
                )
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
        assert_eq!(archive(&file).unwrap(), "[7]");
        assert!(item::show(&read(&file).unwrap().items(), 7).is_err());
        assert!(item::show(&read(&archive_file(&file)).unwrap().items(), 7).is_ok());
        let left = std::fs::read_dir(&dir).unwrap().count();
        assert_eq!(left, 4, "the two files and their locks, no temporary file");
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
