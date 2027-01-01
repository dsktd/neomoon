//! `session docs [<dir>]`: the documents that belong to no one session, served in the shim's
//! socket form (design/neomoon-next, step 9a). Each has a socket of its own, `<dir>/<name>.sock`
//! (default `~/claude/.services/docs`, mode 0600), and the protocol of `shim.rs`: `hello` with
//! `v:[1]` and an optional `since:"<epoch>-<seq>"` answers a snapshot or the deltas after it;
//! `{"op":"snapshot"}` asks for a new snapshot; every other op answers `ok:false, error:"unknown op"`,
//! since these documents take no input.
//!
//! - `tasks`: `{"tasks": {<id>: <task record>}}` from the task store (`task::Store`).
//! - `inbox`: `{"items": {<id>: <item>}}`, what waits on the user: the review entries that are not
//!   done (`source:"review"`, the entry as `bin/neom-review` wrote it) and the permission requests still
//!   inside their timeout (`source:"permission"`, without the tool's input).
//! - `queue`: `{"queue": {<id>: <entry>}}`, the `NEXT` entries of the tracker (title, repo, id,
//!   order, agent, model, go, owner when it has one); the client sorts by `order`, then id. This and
//!   `tracker` are what `tracker list` says, run when the items' files change: the Org file, and the
//!   folders of the board and of its projects, which are watched from when they are there.
//! - `doctor`: `{"info": {"state": {"where"}}, "checks": {<id>: <check>}}` from `neomoon-doctor json`,
//!   run every 30 s in a thread of its own.
//!
//! - `look`: `{<section>: {<id>: <value>}}` as the desktop's editor wrote it to `LOOK_FILE` (default
//!   `~/claude/.services/look/look.json`): theme, faces, font and settings, for a remote client to look
//!   like it. Only an object of objects is served; anything else is an empty document.
//!
//! - `resolved`: `{"sigs": {<sig>: {"at"}}}` from `RESOLVED_FILE` (default
//!   `~/claude/.services/warnings/resolved.json`), the warnings that are handled; a client removes them
//!   from its *Warnings* buffer (app `neomoon-health-warnings`). Served like `look`.
//!
//! - `widget-repairs`: `{<message>/<hash>: {"text","error","at"}}` as the desktop's transcript wrote it to
//!   `WIDGET_REPAIRS_FILE` (default `~/claude/.services/emacs/widget-repairs.json`): widget blocks written
//!   again, which a remote client draws in place of the broken ones. Served like `look`.
//!
//! - `role-colours`: `{"colours": {<role>: "#rrggbb"}}` from the role registry (`ROLES_FILE`, default
//!   `/dev/shm/neomoon/roles.json`), the roles' own colours; a remote client fits them to its palette.
//!
//! - `tracker`: `{"tracker": {<id>: {"state","title","tags","repo","milestone","closed"}}}`, every entry
//!   of the tracker; the board lists what was done today from it.
//!
//! - `questions`: `{"questions": {<id>: <record>}}`, the files of `ask/pending` (`ASK_DIR`, default
//!   `~/claude/.services/ask/pending`), what waits for an answer, as `claude-question` wrote them.
//!
//! A document is a map of sections, each a map by id, so a delta is `set` or `remove` of
//! `/<section>/<id>`. The sources are watched with inotify (`Sources`): a change rebuilds its document
//! and becomes deltas, and while nothing changes nothing is read.
//! The epoch is new at every start, so a client of a restarted daemon takes a snapshot.

use std::collections::BTreeMap;
use std::collections::HashMap;
use std::ffi::CString;
use std::ffi::OsString;
use std::fs;
use std::io::Read;
use std::os::fd::AsRawFd;
use std::os::fd::FromRawFd;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::ffi::OsStringExt;
use std::os::unix::net::UnixStream;
use std::path::Path;
use std::path::PathBuf;
use std::process::ExitCode;
use std::sync::Arc;
use std::sync::Mutex;
use std::sync::MutexGuard;
use std::sync::PoisonError;
use std::thread;
use std::time::Duration;

use serde_json::Map;
use serde_json::Value;
use serde_json::json;

use super::caps;
use super::caps::Kind;
use super::caps::Line;
use super::caps::Out;
use super::home;
use super::now;
use super::safe;
use super::shim::Log;
use super::shim::Speaker;
use super::shim::serve;
use super::state::VERSION;
use super::uuid4;

const RING: usize = 2048;
const DOCTOR_EVERY: Duration = Duration::from_secs(30);
const LIST_WAIT: Duration = Duration::from_secs(10);
/// Far above any source; what is longer is cut off.
const SOURCE_MAX: u64 = 16 << 20;

/// The text of a source file. Agents can write these, so a link or a pipe in its place reads as
/// nothing and cannot block the watch thread.
fn read_source(path: &Path) -> Option<String> {
    safe::read_bounded(path, SOURCE_MAX).ok().map(|b| String::from_utf8_lossy(&b).into_owned())
}

struct Content {
    epoch: String,
    state: Value,
    log: Log,
}

/// One served document: the state, its epoch and the log of its deltas.
pub struct Doc(Mutex<Content>);

/// A JSON pointer segment.
fn esc(key: &str) -> String {
    key.replace('~', "~0").replace('/', "~1")
}

/// The `set` and `remove` deltas that turn `old` into `next`: both are maps of sections, each a map by id.
fn diff(
    old: &Value,
    next: &Value,
) -> Vec<(Kind, String, Value)> {
    let empty = Map::new();
    let (old, next) = (old.as_object().unwrap_or(&empty), next.as_object().unwrap_or(&empty));
    let mut out = Vec::new();
    for (section, items) in next {
        let items = items.as_object().unwrap_or(&empty);
        let before = old.get(section).and_then(Value::as_object).unwrap_or(&empty);
        for (id, value) in items {
            if before.get(id) != Some(value) {
                out.push((Kind::DeltaSet,format!("/{}/{}", esc(section), esc(id)), value.clone()));
            }
        }
        for id in before.keys().filter(|id| !items.contains_key(*id)) {
            out.push((Kind::DeltaRemove,format!("/{}/{}", esc(section), esc(id)), Value::Null));
        }
    }
    out
}

impl Doc {
    pub fn new(initial: Value) -> Arc<Doc> {
        Arc::new(Doc(Mutex::new(Content { epoch: uuid4(), state: initial, log: Log::new(RING) })))
    }

    fn lock(&self) -> MutexGuard<'_, Content> {
        self.0.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Make the document `next`: its deltas are numbered, kept in the ring and sent to every client.
    pub fn update(
        &self,
        next: Value,
    ) {
        let mut doc = self.lock();
        let epoch = doc.epoch.clone();
        for (kind, path, value) in diff(&doc.state, &next) {
            doc.log.push(|seq| caps::line(kind, json!({"epoch": epoch, "seq": seq, "path": path, "value": value})));
        }
        doc.state = next;
    }

    fn snapshot(doc: &Content) -> Line {
        caps::line(Kind::Snapshot, json!({"v": VERSION, "epoch": doc.epoch, "seq": doc.log.seq, "state": doc.state}))
    }
}

impl Speaker for Doc {
    fn request(
        &self,
        op: &Value,
        out: &Out,
        sock: &UnixStream,
        joined: &mut bool,
    ) -> bool {
        let reply = |l: Line| {
            let _ = out.send(&l);
        };
        let mut doc = self.lock();
        match op.get("op").and_then(Value::as_str).unwrap_or("") {
            "hello" => {
                let versions = op.get("v").and_then(Value::as_array).cloned().unwrap_or_default();
                if !versions.iter().any(|v| v.as_u64() == Some(u64::from(VERSION))) {
                    reply(caps::error(&format!("only v{VERSION} is spoken")));
                    return false;
                }
                out.hello(op);
                let since = op.get("since").and_then(Value::as_str);
                for l in doc.log.after(&doc.epoch, since).unwrap_or_else(|| vec![Self::snapshot(&doc)]) {
                    reply(l);
                }
                doc.log.join(out, sock, joined);
            }
            _ if !*joined => reply(caps::error("hello first")),
            "snapshot" => reply(Self::snapshot(&doc)),
            _ => reply(caps::line(Kind::Ack, json!({"id": op.get("id"), "ok": false, "error": "unknown op"}))),
        }
        true
    }
}

/// The files the shared documents are made from, watched with inotify: the parent directories are
/// watched (a file replaced by a rename is a new inode, and a missing one may appear), and an event
/// rebuilds only the documents whose source it names. Nothing is read while nothing changes.
struct Sources {
    fd: fs::File,
    dirs: HashMap<i32, PathBuf>,
    /// The folder beside which the board is, whose folders come and go: each event looks for them again.
    board: Option<PathBuf>,
    docs: Vec<Source>,
}

struct Source {
    /// A directory, and the one file of it that counts (none: any file that is not hidden).
    triggers: Vec<(PathBuf, Option<OsString>)>,
    rebuild: Box<dyn Fn() + Send>,
}

impl Sources {
    fn new() -> std::io::Result<Sources> {
        // SAFETY: a plain syscall; the fd it returns is owned by the File.
        let fd = unsafe { libc::inotify_init1(libc::IN_CLOEXEC) };
        if fd < 0 {
            return Err(std::io::Error::last_os_error());
        }
        // SAFETY: `fd` is a fresh, open descriptor nobody else owns.
        Ok(Sources { fd: unsafe { fs::File::from_raw_fd(fd) }, dirs: HashMap::new(), board: None, docs: Vec::new() })
    }

    fn watch(
        &mut self,
        dir: &Path,
    ) -> std::io::Result<()> {
        self.watch_as(dir, dir)
    }

    /// Watch `dir`; its events count as those of the trigger `name`.
    fn watch_as(
        &mut self,
        dir: &Path,
        name: &Path,
    ) -> std::io::Result<()> {
        const EVENTS: u32 = libc::IN_CLOSE_WRITE | libc::IN_MOVED_TO | libc::IN_MOVED_FROM | libc::IN_CREATE | libc::IN_DELETE;
        let path = CString::new(dir.as_os_str().as_bytes())?;
        // SAFETY: `path` is a NUL-terminated string that outlives the call.
        let wd = unsafe { libc::inotify_add_watch(self.fd.as_raw_fd(), path.as_ptr(), EVENTS) };
        if wd < 0 {
            return Err(std::io::Error::last_os_error());
        }
        self.dirs.insert(wd, name.to_path_buf());
        Ok(())
    }

    /// A document built by `build`, rebuilt when one of `triggers` changes. The watches come before
    /// the first build, so a change in between is not lost.
    fn add(
        &mut self,
        triggers: &[(&Path, Option<&str>)],
        build: impl Fn() -> Value + Send + 'static,
    ) -> std::io::Result<Arc<Doc>> {
        for (dir, _) in triggers {
            fs::create_dir_all(dir)?;
            self.watch(dir)?;
        }
        let doc = Doc::new(build());
        let served = Arc::clone(&doc);
        self.source(triggers, move || served.update(build()));
        Ok(doc)
    }

    fn source(
        &mut self,
        triggers: &[(&Path, Option<&str>)],
        rebuild: impl Fn() + Send + 'static,
    ) {
        let triggers = triggers.iter().map(|(d, n)| (d.to_path_buf(), n.map(OsString::from))).collect();
        self.docs.push(Source { triggers, rebuild: Box::new(rebuild) });
    }

    /// The documents `queue` and `tracker`, from one run of `list` for both. While it fails they stay
    /// as they are.
    fn items(
        &mut self,
        tracker: &Path,
        list: impl Fn() -> Result<Vec<Value>, String> + Send + 'static,
    ) -> std::io::Result<[Arc<Doc>; 2]> {
        let file = file_of(tracker);
        fs::create_dir_all(file.0)?;
        self.watch(file.0)?;
        self.board = Some(file.0.to_path_buf());
        self.look_again();
        let docs = [Doc::new(queue_doc(&[])), Doc::new(tracker_doc(&[]))];
        let [queue, all] = docs.clone();
        let rebuild = move || match list() {
            Ok(items) => {
                queue.update(queue_doc(&items));
                all.update(tracker_doc(&items));
            }
            Err(e) => eprintln!("session docs: tracker list: {e}"),
        };
        rebuild();
        self.source(&[file, (&file.0.join("backlog"), None)], rebuild);
        Ok(docs)
    }

    /// Watch the folders of the board that are there now, those of each project too: another one in the
    /// place of one, too.
    fn look_again(&mut self) {
        let Some(top) = self.board.clone() else { return };
        let projects = fs::read_dir(&top).into_iter().flatten().flatten().map(|e| e.path());
        for dir in projects.chain([top.clone()]) {
            for name in ["tasks", "completed"] {
                let _ = self.watch_as(&dir.join("backlog").join(name), &top.join("backlog"));
            }
        }
    }

    /// The events of one read: the watch and file name of each, the watch -1 after an overflow.
    fn events(&mut self) -> std::io::Result<Vec<(i32, OsString)>> {
        let mut buf = vec![0u8; 16 << 10];
        let n = self.fd.read(&mut buf)?;
        let word = |at: usize| <[u8; 4]>::try_from(&buf[at..at + 4]).unwrap_or_default();
        let (mut seen, mut at) = (Vec::new(), 0);
        while at + 16 <= n {
            let (wd, mask, len) = (i32::from_ne_bytes(word(at)), u32::from_ne_bytes(word(at + 4)), u32::from_ne_bytes(word(at + 12)) as usize);
            let name = &buf[(at + 16).min(n)..(at + 16 + len).min(n)];
            let name = name.split(|b| *b == 0).next().unwrap_or_default();
            seen.push((if mask & libc::IN_Q_OVERFLOW != 0 { -1 } else { wd }, OsString::from_vec(name.to_vec())));
            at += 16 + len;
        }
        Ok(seen)
    }

    /// Block on the events; the documents they touch are rebuilt. Runs until the watch fails.
    fn run(mut self) -> std::io::Result<()> {
        loop {
            let seen = self.events()?;
            self.look_again();
            for source in &self.docs {
                let hit = |(wd, name): &(i32, OsString)| {
                    *wd < 0
                        || source.triggers.iter().any(|(dir, only)| {
                            self.dirs.get(wd) == Some(dir) && only.as_ref().map_or(!name.as_bytes().starts_with(b"."), |o| o == name)
                        })
                };
                if seen.iter().any(hit) {
                    (source.rebuild)();
                }
            }
        }
    }
}

/// The `tasks` document: every task record by id.
pub fn tasks_doc(store: &crate::task::Store) -> Value {
    let by_id: BTreeMap<String, Value> = store
        .list()
        .into_iter()
        .map(|r| (r.id.clone(), serde_json::to_value(&r).unwrap_or_default()))
        .collect();
    json!({"tasks": by_id})
}

/// The `inbox` document: unfinished reviews and permission requests that can still be answered.
pub fn inbox_doc(
    reviews: &Path,
    requests: &Path,
    at: f64,
) -> Value {
    let mut items = Map::new();
    for line in read_source(reviews).unwrap_or_default().lines() {
        let Ok(Value::Object(mut e)) = serde_json::from_str::<Value>(line) else { continue };
        let Some(id) = e.get("id").and_then(Value::as_str).map(str::to_owned) else { continue };
        if e.get("status").and_then(Value::as_str) == Some("done") {
            items.remove(&id);
            continue;
        }
        e.insert("source".into(), "review".into());
        items.insert(id, Value::Object(e));
    }
    let files = fs::read_dir(requests).into_iter().flatten().flatten().map(|e| e.path());
    for path in files.filter(|p| p.extension().is_some_and(|x| x == "json")) {
        let Ok(Value::Object(mut e)) = read_source(&path).ok_or(()).and_then(|t| serde_json::from_str(&t).map_err(drop)) else {
            continue;
        };
        let Some(id) = e.get("id").and_then(Value::as_str).map(str::to_owned) else { continue };
        let since = e.get("since").and_then(Value::as_f64).unwrap_or(0.0);
        let timeout = e.get("timeout").and_then(Value::as_f64).unwrap_or(0.0);
        if since + timeout < at {
            continue; // nobody waits for it any more
        }
        e.remove("input"); // what the tool would run is not the inbox's to carry
        e.insert("source".into(), "permission".into());
        items.insert(id, Value::Object(e));
    }
    json!({"items": items})
}

/// What `tracker list` says of every item in the file `tracker`, or on the board beside it.
fn tracker_list(tracker: &Path) -> Result<Vec<Value>, String> {
    let mut list = std::process::Command::new("tracker");
    list.arg("list").env("TRACKER_FILE", tracker);
    // One thread makes all documents: a list that hangs must not stop the questions and the tasks
    let (told, out) = std::sync::mpsc::channel();
    thread::spawn(move || told.send(list.output()));
    let out = out.recv_timeout(LIST_WAIT).map_err(|_| format!("no answer in {LIST_WAIT:?}"))?.map_err(|e| e.to_string())?;
    if !out.status.success() {
        return Err(String::from_utf8_lossy(&out.stderr).trim().to_owned());
    }
    serde_json::from_slice(&out.stdout).map_err(|e| e.to_string())
}

/// The `items` that `pick` gives a value for, by id.
fn by_id(
    items: &[Value],
    pick: impl Fn(&Value) -> Option<Value>,
) -> Value {
    Value::Object(items.iter().filter_map(|i| Some((id_of(i)?, pick(i)?))).collect())
}

/// The id of `item` as text: a number, or of a card of another project `WOW-99`.
fn id_of(item: &Value) -> Option<String> {
    item["id"].as_str().map(str::to_owned).or_else(|| Some(item["id"].as_u64()?.to_string()))
}

/// The fields `keys` of `item`, without those it has no value for.
fn fields(
    item: &Value,
    keys: &[&str],
) -> Map<String, Value> {
    let set = |key: &&str| Some(((*key).to_owned(), item.get(key).filter(|v| !v.is_null())?.clone()));
    keys.iter().filter_map(set).collect()
}

/// The `queue` document: the `NEXT` ones of the tracker's `items`.
fn queue_doc(items: &[Value]) -> Value {
    let entry = |item: &Value| {
        let mut entry = fields(item, &["title", "repo", "agent", "model", "owner"]);
        for (key, text) in [("id", id_of(item)), ("order", item["order"].as_i64().map(|n| n.to_string()))] {
            entry.extend(text.map(|t| (key.to_owned(), t.into())));
        }
        if item["go"] == true {
            entry.insert("go".to_owned(), true.into());
        }
        (item["state"] == "NEXT").then_some(Value::Object(entry))
    };
    json!({"queue": by_id(items, entry)})
}

/// The `tracker` document: all `items` of the tracker.
fn tracker_doc(items: &[Value]) -> Value {
    let entry = |item: &Value| Some(Value::Object(fields(item, &["state", "title", "tags", "repo", "milestone", "closed"])));
    json!({"tracker": by_id(items, entry)})
}

/// The `questions` document: the JSON files of `dir`, by their `id` (the file's name without `.json`
/// when a record has none), in file-name order. A file that is not an object is left out.
pub fn questions_doc(dir: &Path) -> Value {
    let mut files: Vec<_> = fs::read_dir(dir).into_iter().flatten().flatten().map(|e| e.path()).collect();
    files.sort();
    let questions: Map<String, Value> = files
        .into_iter()
        .filter(|p| p.extension().is_some_and(|x| x == "json"))
        .filter_map(|p| {
            let v: Value = serde_json::from_str(&read_source(&p)?).ok()?;
            let id = v.get("id").and_then(Value::as_str).map(str::to_owned).or_else(|| p.file_stem()?.to_str().map(str::to_owned))?;
            v.is_object().then_some((id, v))
        })
        .collect();
    json!({"questions": questions})
}

/// The `doctor` document from the output of `neomoon-doctor json`, or None when it is not one.
pub fn doctor_doc(out: &str) -> Option<Value> {
    let v: Value = serde_json::from_str(out).ok()?;
    let checks: Map<String, Value> = v
        .get("checks")?
        .as_array()?
        .iter()
        .filter_map(|c| Some((c.get("id")?.as_str()?.to_owned(), c.clone())))
        .collect();
    let state = json!({"where": v.get("where").cloned().unwrap_or(Value::Null)});
    Some(json!({"info": {"state": state}, "checks": checks}))
}

/// The `look` document from the file `file`: its sections, each an object, or empty.
pub fn look_doc(file: &Path) -> Value {
    let sections = read_source(file)
        .and_then(|t| serde_json::from_str::<Map<String, Value>>(&t).ok())
        .unwrap_or_default();
    Value::Object(sections.into_iter().filter(|(_, v)| v.is_object()).collect())
}

/// `{"colours": {<role>: "#rrggbb"}}` from the role registry file: the roles' own colours, for a
/// remote client that has no registry. A role without a three-number colour is left out.
pub fn role_colours_doc(file: &Path) -> Value {
    let roles = read_source(file)
        .and_then(|t| serde_json::from_str::<Map<String, Value>>(&t).ok())
        .unwrap_or_default();
    let colours: Map<String, Value> = roles
        .into_iter()
        .filter_map(|(key, role)| {
            let rgb: Vec<u8> = role.get("colour")?.as_array()?.iter().filter_map(|v| u8::try_from(v.as_u64()?).ok()).collect();
            (rgb.len() == 3).then(|| (key, Value::String(format!("#{:02x}{:02x}{:02x}", rgb[0], rgb[1], rgb[2]))))
        })
        .collect();
    json!({"colours": colours})
}

fn roles_file() -> PathBuf {
    std::env::var_os("ROLES_FILE").filter(|v| !v.is_empty()).map_or_else(|| PathBuf::from("/dev/shm/neomoon/roles.json"), PathBuf::from)
}

fn dir_of(args: &[String]) -> PathBuf {
    args.first().map_or_else(|| home().join("claude/.services/docs"), PathBuf::from)
}

fn env_path(
    name: &str,
    fallback: &str,
) -> PathBuf {
    std::env::var_os(name).filter(|v| !v.is_empty()).map_or_else(|| home().join(fallback), PathBuf::from)
}

/// `session docs [<dir>]`: serve `tasks` and `inbox` until killed.
pub fn main(args: &[String]) -> ExitCode {
    let dir = dir_of(args);
    if let Err(e) = fs::create_dir_all(&dir) {
        eprintln!("session docs: {}: {e}", dir.display());
        return ExitCode::FAILURE;
    }
    let store = crate::task::Store::from_env();
    let reviews = env_path("REVIEWS_FILE", "claude/.services/reviews/reviews.jsonl");
    let approve = env_path("APPROVE_DIR", "claude/.services/approve").join("requests");
    let tracker = env_path("TRACKER_FILE", "claude/context/tracker.org");
    let look_file = env_path("LOOK_FILE", "claude/.services/look/look.json");
    let resolved_file = env_path("RESOLVED_FILE", "claude/.services/warnings/resolved.json");
    let repairs_file = env_path("WIDGET_REPAIRS_FILE", "claude/.services/emacs/widget-repairs.json");
    let roles_file = roles_file();
    let ask_dir = env_path("ASK_DIR", "claude/.services/ask/pending");
    let doctor = Doc::new(json!({"info": {}, "checks": {}}));
    let built = (|| -> std::io::Result<(Vec<(&str, Arc<Doc>)>, Arc<Doc>)> {
        let mut src = Sources::new()?;
        let tasks_dir = store.dir.clone();
        let (l, r, c) = (look_file.clone(), resolved_file.clone(), roles_file.clone());
        let (rv, ap) = (reviews.clone(), approve.clone());
        let tasks = src.add(&[(&tasks_dir, None)], move || tasks_doc(&store))?;
        let inbox = src.add(&[file_of(&reviews), (&approve, None)], move || inbox_doc(&rv, &ap, now()))?;
        let t = tracker.clone();
        let [queue, tracked] = src.items(&tracker, move || tracker_list(&t))?;
        let ask = ask_dir.clone();
        let questions = src.add(&[(&ask_dir, None)], move || questions_doc(&ask))?;
        let look = src.add(&[file_of(&look_file)], move || look_doc(&l))?;
        let resolved = src.add(&[file_of(&resolved_file)], move || look_doc(&r))?;
        let w = repairs_file.clone();
        let repairs = src.add(&[file_of(&repairs_file)], move || look_doc(&w))?;
        let colours = src.add(&[file_of(&roles_file)], move || role_colours_doc(&c))?;
        thread::spawn(move || eprintln!("session docs: watch ended: {:?}", src.run()));
        Ok((vec![("tasks", tasks), ("inbox", Arc::clone(&inbox)), ("queue", queue), ("tracker", tracked), ("questions", questions), ("look", look), ("resolved", resolved), ("widget-repairs", repairs), ("role-colours", colours)], inbox))
    })();
    let (mut docs, inbox) = match built {
        Ok(docs) => docs,
        Err(e) => {
            eprintln!("session docs: watch: {e}");
            return ExitCode::FAILURE;
        }
    };
    docs.push(("doctor", Arc::clone(&doctor)));
    for (name, doc) in docs {
        if let Err(e) = serve(doc, &dir.join(format!("{name}.sock"))) {
            eprintln!("session docs: {name}: {e}");
            return ExitCode::FAILURE;
        }
    }
    loop {
        let out = std::process::Command::new("neomoon-doctor").arg("json").output();
        if let Some(doc) = out.ok().and_then(|o| doctor_doc(&String::from_utf8_lossy(&o.stdout))) {
            doctor.update(doc);
        }
        // A permission request whose hook died expires by time, with no file change to watch.
        inbox.update(inbox_doc(&reviews, &approve, now()));
        thread::sleep(DOCTOR_EVERY);
    }
}

/// A watch trigger for the one file `file`: its directory, and its name.
fn file_of(file: &Path) -> (&Path, Option<&str>) {
    (file.parent().unwrap_or(Path::new(".")), file.file_name().and_then(|n| n.to_str()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::BufRead;
    use std::io::BufReader;
    use std::io::Write;

    fn tmp(name: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("docs-{}-{name}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(&d).unwrap();
        d
    }

    fn lines(sock: &Path, hello: Value, n: usize) -> Vec<Value> {
        let s = UnixStream::connect(sock).unwrap();
        s.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
        writeln!(&s, "{hello}").unwrap();
        let mut r = BufReader::new(s);
        (0..n)
            .map(|_| {
                let mut l = String::new();
                r.read_line(&mut l).unwrap();
                serde_json::from_str(&l).unwrap()
            })
            .collect()
    }

    #[test]
    fn the_look_is_the_files_sections_and_nothing_else() {
        let d = tmp("look");
        let f = d.join("look.json");
        assert_eq!(look_doc(&f), json!({}));
        fs::write(&f, r#"{"theme":{"a":{"order":0}},"faces":{},"bad":3}"#).unwrap();
        assert_eq!(look_doc(&f), json!({"theme": {"a": {"order": 0}}, "faces": {}}));
        fs::write(&f, "[1]").unwrap();
        assert_eq!(look_doc(&f), json!({}));
    }

    #[test]
    fn the_role_colours_are_hex_and_a_bad_role_is_left_out() {
        let d = tmp("colours");
        let f = d.join("roles.json");
        assert_eq!(role_colours_doc(&f), json!({"colours": {}}));
        fs::write(&f, r#"{"a":{"colour":[255,0,16]},"b":{"colour":[1,2]},"c":{}}"#).unwrap();
        assert_eq!(role_colours_doc(&f), json!({"colours": {"a": "#ff0010"}}));
    }

    #[test]
    fn a_change_is_deltas_with_a_cursor_and_a_snapshot_for_a_stranger() {
        let hub = Doc::new(json!({"tasks": {"a": {"n": 1}, "b": {"n": 1}}}));
        let dir = tmp("deltas");
        let sock = dir.join("t.sock");
        serve(Arc::clone(&hub), &sock).unwrap();
        let snap = &lines(&sock, json!({"op": "hello", "v": [1]}), 1)[0];
        assert_eq!(snap["type"], "snapshot");
        assert_eq!(snap["seq"], 0);
        let cursor = format!("{}-0", snap["epoch"].as_str().unwrap());
        hub.update(json!({"tasks": {"a": {"n": 2}, "c/x": {"n": 1}}}));
        let got = lines(&sock, json!({"op": "hello", "v": [1], "since": cursor}), 3);
        let shown: Vec<(&str, &str)> = got.iter().map(|d| (d["op"].as_str().unwrap(), d["path"].as_str().unwrap())).collect();
        assert_eq!(shown, [("set", "/tasks/a"), ("set", "/tasks/c~1x"), ("remove", "/tasks/b")]);
        assert_eq!(got[2]["seq"], 3);
        // another epoch, or a cursor past the end, is a snapshot
        for since in ["other-0", &format!("{}-99", snap["epoch"].as_str().unwrap())] {
            assert_eq!(lines(&sock, json!({"op": "hello", "v": [1], "since": since}), 1)[0]["type"], "snapshot");
        }
        // a higher version is refused, an input op is not taken
        assert_eq!(lines(&sock, json!({"op": "hello", "v": [2]}), 1)[0]["type"], "error");
        let s = UnixStream::connect(&sock).unwrap();
        s.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
        writeln!(&s, "{}", json!({"op": "hello", "v": [1]})).unwrap();
        writeln!(&s, "{}", json!({"op": "say", "id": "x", "text": "hi"})).unwrap();
        let mut r = BufReader::new(s);
        let mut l = String::new();
        r.read_line(&mut l).unwrap();
        l.clear();
        r.read_line(&mut l).unwrap();
        assert!(l.contains("unknown op"), "{l}");
        assert_eq!(fs::metadata(&sock).unwrap().permissions().mode() & 0o777, 0o600);
    }

    use std::os::unix::fs::PermissionsExt;

    #[test]
    fn a_file_write_reaches_a_follower_without_polling() {
        let dir = tmp("watch");
        let file = dir.join("look.json");
        let mut src = Sources::new().unwrap();
        let look = {
            let f = file.clone();
            src.add(&[file_of(&file)], move || look_doc(&f)).unwrap()
        };
        thread::spawn(move || src.run());
        let sock = dir.join("l.sock");
        serve(look, &sock).unwrap();
        let s = UnixStream::connect(&sock).unwrap();
        s.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
        writeln!(&s, "{}", json!({"op": "hello", "v": [1]})).unwrap();
        let mut r = BufReader::new(s);
        let mut l = String::new();
        r.read_line(&mut l).unwrap();
        // an atomic replace (a rename into place) and a write beside it, which is not the file
        fs::write(dir.join("other.json"), r#"{"x":{"a":1}}"#).unwrap();
        fs::write(dir.join(".look.tmp"), r#"{"theme":{"a":{"n":1}}}"#).unwrap();
        fs::rename(dir.join(".look.tmp"), &file).unwrap();
        l.clear();
        r.read_line(&mut l).unwrap();
        assert!(l.contains(r#""path":"/theme/a""#), "{l}");
    }

    #[test]
    fn a_followed_client_gets_the_next_delta_as_it_happens() {
        let hub = Doc::new(json!({"items": {}}));
        let dir = tmp("live");
        let sock = dir.join("i.sock");
        serve(Arc::clone(&hub), &sock).unwrap();
        let s = UnixStream::connect(&sock).unwrap();
        s.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
        writeln!(&s, "{}", json!({"op": "hello", "v": [1]})).unwrap();
        let mut r = BufReader::new(s);
        let mut l = String::new();
        r.read_line(&mut l).unwrap();
        hub.update(json!({"items": {"r1": {"title": "t"}}}));
        l.clear();
        r.read_line(&mut l).unwrap();
        assert!(l.contains(r#""path":"/items/r1""#), "{l}");
    }

    #[test]
    fn the_queue_is_the_next_entries_by_id_and_the_doctor_its_checks() {
        let q = queue_doc(&[
            json!({"id": 1, "state": "TODO", "title": "later", "repo": "launcher", "go": false}),
            json!({"id": 7, "state": "NEXT", "title": "Do it", "repo": "launcher", "order": 3, "go": true, "owner": "mechanic", "agent": null}),
            json!({"id": 9, "state": "NEXT", "title": "Plain", "repo": "other", "go": false, "agent": "reviewer"}),
        ]);
        assert_eq!(
            q["queue"],
            json!({
                "7": {"title": "Do it", "repo": "launcher", "id": "7", "order": "3", "go": true, "owner": "mechanic"},
                "9": {"title": "Plain", "repo": "other", "id": "9", "agent": "reviewer"},
            })
        );
        let d = doctor_doc(r#"{"where":"m","checks":[{"id":"a.b","status":"ok"},{"status":"x"}]}"#).unwrap();
        assert_eq!(d["checks"]["a.b"]["status"], "ok");
        assert_eq!(d["info"]["state"]["where"], "m");
        assert!(doctor_doc("nope").is_none());
    }

    #[test]
    fn a_link_or_a_pipe_in_place_of_a_file_is_an_empty_document() {
        let dir = tmp("planted");
        let real = dir.join("real");
        fs::write(&real, r#"{"a":{"b":1}}"#).unwrap();
        let link = dir.join("look.json");
        std::os::unix::fs::symlink(&real, &link).unwrap();
        assert_eq!(look_doc(&link), json!({}));
        let pipe = dir.join("pipe");
        let c = CString::new(pipe.as_os_str().as_bytes()).unwrap();
        // SAFETY: a NUL-terminated path.
        assert_eq!(unsafe { libc::mkfifo(c.as_ptr(), 0o600) }, 0);
        let (tx, rx) = std::sync::mpsc::channel();
        thread::spawn(move || tx.send(look_doc(&pipe)));
        assert_eq!(rx.recv_timeout(Duration::from_secs(5)).expect("a pipe blocks the reader"), json!({}));
    }

    #[test]
    fn the_inbox_is_unfinished_reviews_and_open_permission_requests() {
        let dir = tmp("inbox");
        let reviews = dir.join("reviews.jsonl");
        fs::write(
            &reviews,
            concat!(
                r#"{"id":"r1","title":"one","status":"unread"}"#, "\n",
                r#"{"id":"r2","title":"two","status":"done"}"#, "\n",
                "not json\n",
            ),
        )
        .unwrap();
        let requests = dir.join("requests");
        fs::create_dir_all(&requests).unwrap();
        fs::write(requests.join("p1.json"), r#"{"id":"p1","tool":"Bash","summary":"ls","input":{"command":"secret"},"since":100,"timeout":60}"#).unwrap();
        fs::write(requests.join("p2.json"), r#"{"id":"p2","tool":"Bash","since":1,"timeout":60}"#).unwrap();
        let doc = inbox_doc(&reviews, &requests, 120.0);
        let items = doc["items"].as_object().unwrap();
        assert_eq!(items.keys().collect::<Vec<_>>(), ["r1", "p1"]);
        assert_eq!(items["r1"]["source"], "review");
        assert_eq!(items["p1"]["source"], "permission");
        assert!(items["p1"].get("input").is_none(), "the tool's input stays out of the inbox");
    }

    #[test]
    fn the_tracker_follows_the_boards_cards_and_the_questions_are_the_pending_files() {
        let dir = tmp("tracker");
        let (tracker, tasks, said) = (dir.join("tracker.org"), dir.join("backlog/tasks"), dir.join("said.json"));
        let mut src = Sources::new().unwrap();
        let from = said.clone();
        let list = move || {
            let text = fs::read_to_string(&from).map_err(|e| e.to_string())?;
            serde_json::from_str(&text).map_err(|e| e.to_string())
        };
        let [_, all] = src.items(&tracker, list).unwrap();
        thread::spawn(move || src.run());
        let sock = dir.join("t.sock");
        serve(all, &sock).unwrap();
        let s = UnixStream::connect(&sock).unwrap();
        s.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
        writeln!(&s, "{}", json!({"op": "hello", "v": [1]})).unwrap();
        let mut told = BufReader::new(s).lines().map(|l| serde_json::from_str::<Value>(&l.unwrap()).unwrap());
        assert_eq!(told.next().unwrap()["state"], json!({"tracker": {}}), "no list, no items");
        // the board comes, then the link in the place of the list, by which its folders are found
        fs::create_dir_all(&tasks).unwrap();
        fs::write(&said, r#"[{"id":9,"state":"NEXT","title":"Plain","repo":"r","tags":[],"milestone":null,"closed":null}]"#).unwrap();
        std::os::unix::fs::symlink("history", &tracker).unwrap();
        assert_eq!(told.next().unwrap()["value"], json!({"state": "NEXT", "title": "Plain", "repo": "r", "tags": []}));
        let done = json!({"state": "DONE", "title": "Plain", "repo": "r", "tags": ["ui"], "milestone": "m1", "closed": "[2026-01-02 Fri 03:04]"});
        let mut item = done.clone();
        item["id"] = 9.into();
        fs::write(&said, json!([item]).to_string()).unwrap();
        fs::write(tasks.join("task-9 - Plain.md"), "").unwrap();
        assert_eq!(told.next().unwrap()["value"], done);
        // a project with cards of its own
        let theirs = dir.join("wow/backlog/tasks");
        fs::create_dir_all(&theirs).unwrap();
        fs::write(&said, json!([item, {"id": "WOW-9", "state": "TODO"}]).to_string()).unwrap();
        // the folder is found with the next event
        fs::write(dir.join("other"), "").unwrap();
        thread::sleep(Duration::from_millis(200));
        fs::write(theirs.join("wow-9 - a.md"), "").unwrap();
        let new = told.next().unwrap();
        assert_eq!((&new["path"], &new["value"]), (&json!("/tracker/WOW-9"), &json!({"state": "TODO"})));
        let q = dir.join("pending");
        fs::create_dir_all(&q).unwrap();
        fs::write(q.join("a1.json"), r#"{"id":"a1","text":"?"}"#).unwrap();
        fs::write(q.join("b2.json"), r#"{"text":"no id"}"#).unwrap();
        fs::write(q.join("c3.json"), "[1]").unwrap();
        let d = questions_doc(&q);
        assert_eq!(d["questions"].as_object().unwrap().keys().collect::<Vec<_>>(), ["a1", "b2"]);
        assert_eq!(d["questions"]["a1"]["text"], "?");
    }
}
