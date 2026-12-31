//! The session shim socket (design/session-shim/DESIGN.md, step 2): the broker's `Hub` holds the
//! session document, folds every stream line through `state::fold_in_place`, numbers the deltas and
//! serves them as JSON lines on `<stream dir>/shim.sock` (mode 0600).
//!
//! - `{"op":"hello","v":[1],"since":"<epoch>-<seq>"}` answers `{"type":"snapshot","v","epoch","seq",
//!   "blocks_base","state"}`, or the `{"type":"delta","epoch","seq","op","path","value"}` lines after
//!   `since` when the ring (2048) still holds them and the epoch is the same. A delta of another epoch
//!   than the client's snapshot is not for its document: it resyncs.
//! - The snapshot holds the last 20 turns in full: `state.turns` lists every turn, `state.blocks`
//!   starts at block index `blocks_base` (delta paths keep the absolute index, `Replica` shifts them).
//!   `{"op":"get","what":"turn","id":"t3"}` answers `{"type":"turn","id","turn","blocks":[{"i","block"}]}`.
//! - `{"op":"get","what":"result","id":"<tool_use id>"}` answers `{"type":"result","id","ok","text"}`: the
//!   whole text of that tool's result (the document keeps its last 4000 characters), from the journal
//!   (the rotated file, then the current one; the newest match wins). Past `RESULT_CAP` characters it is
//!   their last ones, with `"capped":true`. Not there: `{"type":"result","id","error":"not in the journal"}`.
//!   Neither `get` needs a `hello`: a one-off client connects, asks, reads one line and closes.
//! - `hello` may also carry `"kinds": [...]` and `"schema": n`: the client is then sent only the kinds
//!   of line it listed (`caps.rs`, where every line is made and filtered); without them, everything.
//! - `hello` and `snapshot` may carry `"window": n` (1 to 20): the snapshot's blocks then cover only the
//!   last n turns, so a client on a slow link draws at once and asks for a plain snapshot after; without
//!   it the snapshot is as it always was (an older client gets all 20 turns).
//! - `{"op":"snapshot"}` asks for a new snapshot at any time. A restart of claude changes the epoch and
//!   every client gets a snapshot.
//! - Input ops carry an `id` and answer `{"type":"ack","id","ok","error"?}`; the effect arrives as deltas:
//!   `{"op":"say","id","text","device"?}` (a user turn), `{"op":"heard","id","device"}` (record only:
//!   the user block of a message a hook handed claude as context; the text is read from the user's bus
//!   box `<bus>/<role>/user/<device>/<id>`, never from the caller; nothing is sent to claude, and it
//!   works with input off), `{"op":"read","id","block"}` (the user has read up to that reply:
//!   `session.read` moves there, never back; it works with input off, and the mark is kept in the
//!   file `read` beside the journal), `{"op":"interrupt","id"}`,
//!   `{"op":"background","id"}` (move the running foreground commands to the background),
//!   `{"op":"stop","id","agent"}` (one running agent or background command of the document, else `unknown agent` / `not running`),
//!   `{"op":"rewind","id","block"}` (go back to just before that user block: the role's start script
//!   pins a copy of the session cut there and restarts claude on it; else `unknown block`,
//!   `not a user message`, or `no session entry for that message yet` until claude has replayed it),
//!   `{"op":"approve","id","permission","updated_input"?}` and `{"op":"deny","id","permission","message"?}`.
//!   An id acts once: the same id again gets the first ack back (the last `ACKS` = 4096 are kept, in memory
//!   and in `acks.jsonl` beside the journal, which a restarted broker reads back, so an op sent again
//!   after a restart gets its first ack and never acts twice). An op may carry `"replay":true` (the
//!   client sent it again after a lost link or a restart): for `interrupt`, `background`, `stop` and
//!   `rewind`, whose late effect would surprise the user, an id the hub never saw is answered
//!   `ok:false, error:"not taken: sent again after the link was lost"` and not acted on (the refusal
//!   is that id's ack from then on); a seen id gets its stored ack; every other op, and an op without
//!   the flag, is judged as before. A permission
//!   that is not asked any more answers `error:"answered"`, one the document does not know
//!   `error:"unknown permission"`. The `Actor` the broker sets does the work; the hub only checks.
//!   Input ops answer `error:"input disabled"` unless the role's `session.shim_input` is true: the
//!   socket file is reachable from every container that mounts ~/claude (design/session-shim).
//!
//! Memory: blocks older than the snapshot window are dropped from the owner's state (turn headers stay);
//! `get turn` of such a turn folds the journal on demand. A broker that starts on an existing journal
//! folds it first (`Hub::restore`), so the open block's text so far and the last turns come back.
//!
//! Durability: the broker writes a stream line to its journal (`stream.jsonl`) before it feeds the
//! hub, so a closed block or a turn end is on disk before its delta leaves.

use std::collections::HashMap;
use std::collections::VecDeque;
use std::fs;
use std::fs::File;
use std::io::BufRead;
use std::io::BufReader;
use std::io::Seek;
use std::io::Write;
use std::os::unix::fs::DirBuilderExt;
use std::os::unix::fs::MetadataExt;
use std::os::unix::fs::PermissionsExt;
use std::os::unix::net::UnixListener;
use std::os::unix::net::UnixStream;
use std::path::Path;
use std::path::PathBuf;
use std::sync::Arc;
use std::sync::Weak;
use std::sync::atomic::AtomicBool;
use std::sync::atomic::Ordering;
use std::panic::AssertUnwindSafe;
use std::panic::catch_unwind;
use std::sync::Mutex;
use std::sync::MutexGuard;
use std::sync::PoisonError;
use std::sync::mpsc::sync_channel;
use std::thread;
use std::time::Duration;

use serde_json::Value;
use serde_json::json;

use super::text::tail;
use super::caps;
use super::caps::Kind;
use super::caps::Line;
use super::caps::Out;
use super::now;
use super::safe;
use super::state::Delta;
use super::state::Mode;
use super::state::PermissionState;
use super::state::State;
use super::state::TurnState;
use super::state::VERSION;
use super::state::apply;
use super::state::fold_in_place;
use super::state::text_of;
use super::uuid4;

pub const RING: usize = 2048;
pub const WINDOW: usize = 20;
const QUEUE: usize = 8192;
/// Acks kept for ids that were acted on, and the longest id or device name taken.
const ACKS: usize = 4096;

/// Ops whose effect arriving late would surprise the user: a replay (`"replay":true`) of one the hub
/// never saw is refused, not acted on.
const NO_LATE: [&str; 4] = ["interrupt", "background", "stop", "rewind"];
const NAME_MAX: usize = 128;
/// The read mark's file, beside the journal: the journal's rotation would lose it.
const READ: &str = "read";
#[cfg(not(test))]
const WRITE_TIMEOUT: Duration = Duration::from_secs(10);
#[cfg(test)]
const WRITE_TIMEOUT: Duration = Duration::from_secs(1);
/// Blocks older than the window are dropped in batches of at least this many.
const SLACK: usize = 64;

/// A joined client: its queue behind its filter (`caps::Out`), and its socket so the hub can close
/// it when the queue is full.
struct Conn {
    out: Out,
    sock: UnixStream,
}

/// What every served document keeps: the numbered deltas of the epoch (a ring of lines) and the
/// clients that follow them. The shim's `Hub` and the shared documents (`docs.rs`) both hold one.
pub(super) struct Log {
    pub(super) seq: u64,
    ring: VecDeque<(u64, Line)>,
    size: usize,
    clients: Vec<Conn>,
}

impl Log {
    pub(super) fn new(size: usize) -> Log {
        Log { seq: 0, ring: VecDeque::new(), size, clients: Vec::new() }
    }

    /// A new epoch: the numbers start again and no old delta can be asked for.
    fn reset(&mut self) {
        self.seq = 0;
        self.ring.clear();
    }

    /// Send `line` to every client; one whose queue is full is closed, it must resync.
    fn broadcast(
        &mut self,
        line: &Line,
    ) {
        self.clients.retain(|c| {
            let sent = c.out.send(line);
            if !sent {
                let _ = c.sock.shutdown(std::net::Shutdown::Both);
            }
            sent
        });
    }

    /// The next delta, numbered by `make`, kept in the ring and sent to every client.
    pub(super) fn push(
        &mut self,
        make: impl FnOnce(u64) -> Line,
    ) {
        self.seq += 1;
        let line = make(self.seq);
        self.ring.push_back((self.seq, line.clone()));
        if self.ring.len() > self.size {
            self.ring.pop_front();
        }
        self.broadcast(&line);
    }

    /// The deltas after the cursor `since` (`<epoch>-<seq>`), or None when it is not of this epoch or
    /// the ring no longer reaches back to it: the client takes a snapshot.
    pub(super) fn after(
        &self,
        epoch: &str,
        since: Option<&str>,
    ) -> Option<Vec<Line>> {
        let n = since
            .and_then(|s| s.rsplit_once('-'))
            .filter(|(e, _)| *e == epoch)
            .and_then(|(_, n)| n.parse::<u64>().ok())
            .filter(|n| *n <= self.seq)
            .filter(|n| *n == self.seq || self.ring.front().is_some_and(|(first, _)| *first <= n + 1))?;
        Some(self.ring.iter().filter(|(s, _)| *s > n).map(|(_, l)| l.clone()).collect())
    }

    /// Follow the document from now on (once per connection).
    pub(super) fn join(
        &mut self,
        out: &Out,
        sock: &UnixStream,
        joined: &mut bool,
    ) {
        if !*joined {
            self.clients.retain(|c| !c.out.is_gone());
            if let Ok(sock) = sock.try_clone() {
                self.clients.push(Conn { out: out.clone(), sock });
            }
            *joined = true;
        }
    }
}

/// What a socket serves: the owner of a document that answers one request line of a client.
pub(super) trait Speaker: Send + Sync + 'static {
    /// False ends the connection.
    fn request(
        &self,
        op: &Value,
        out: &Out,
        sock: &UnixStream,
        joined: &mut bool,
    ) -> bool;
}

/// What the owner does for an input op. The hub checks the op; the actor acts (it may feed the hub).
pub trait Actor: Send + Sync {
    fn say(&self, text: &str, device: &str) -> Result<(), String>;
    fn interrupt(&self) -> Result<(), String>;
    /// Move the running foreground commands to the background (a `background_tasks` control request).
    fn background(&self) -> Result<(), String>;
    /// Stop one running subagent or background command by its task id (a `stop_task` control request).
    fn stop(&self, task: &str) -> Result<(), String>;
    fn answer(&self, permission: &str, decision: Decision, device: &str) -> Result<(), String>;
    /// Go back to just before the user message whose entry in the session file is `entry`.
    fn rewind(&self, entry: &str) -> Result<(), String>;
}

/// The most text of one `heard` message (as a `say` is capped).
const HEARD_MAX: u64 = 64 << 10;

fn result_failed(ack: &Value) -> bool {
    ack.get("ok") != Some(&Value::Bool(true))
}

/// The file a role's start script watches for a rewind: `~/claude/.services/<role>/rewind`.
pub fn rewind_file(role: &str) -> Result<PathBuf, String> {
    let plain = |c: char| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-' || c == '_';
    if role.is_empty() || role.len() > 32 || !role.chars().all(plain) {
        return Err("no role".into());
    }
    Ok(super::home().join("claude/.services").join(role).join("rewind"))
}

/// Ask for a rewind: `file` gets `{"uuid": entry}`. The role's start script hands it to
/// `session-fork`, which pins a copy of the session cut before that entry, and restarts claude on
/// the copy. The session file is only read, and files the session changed stay changed.
pub fn ask_rewind(
    file: &Path,
    entry: &str,
) -> Result<(), String> {
    super::write_atomic(file, &json!({"uuid": entry}).to_string()).map_err(|e| e.to_string())
}

/// Allow (with the input to run instead, if given) or deny (with its message).
pub enum Decision {
    Allow(Option<Value>),
    Deny(Option<String>),
}

struct Inner {
    acks: HashMap<String, Value>,
    ack_order: VecDeque<String>,
    /// `acks.jsonl` beside the journal, and the lines it holds (it is compacted at twice `ACKS`).
    ack_file: Option<(PathBuf, usize)>,
    state: State,
    log: Log,
    journal: Option<PathBuf>,
    restored: bool,
}

impl Inner {
    /// Keep an ack by its id, the oldest beyond `ACKS` forgotten.
    fn remember(
        &mut self,
        id: String,
        ack: Value,
    ) {
        if self.acks.insert(id.clone(), ack).is_none() {
            self.ack_order.push_back(id);
        }
        while self.ack_order.len() > ACKS {
            if let Some(old) = self.ack_order.pop_front() {
                self.acks.remove(&old);
            }
        }
    }

    /// Append the ack to `acks.jsonl` (best effort: a failed write only loses the id across a restart);
    /// at twice `ACKS` lines the file is rewritten from the acks kept.
    fn persist(
        &mut self,
        ack: &Value,
    ) {
        let Some((path, lines)) = self.ack_file.clone() else { return };
        if lines >= 2 * ACKS {
            let text: String = self.ack_order.iter().filter_map(|i| self.acks.get(i)).map(|a| format!("{a}\n")).collect();
            if safe::write_atomic(&path, &text).is_ok() {
                self.ack_file = Some((path, self.ack_order.len()));
            }
            return;
        }
        if safe::open_append(&path).and_then(|mut f| writeln!(f, "{ack}")).is_ok() {
            self.ack_file = Some((path, lines + 1));
        }
    }
}

pub struct Hub {
    inner: Mutex<Inner>,
    actor: Mutex<Option<Weak<dyn Actor>>>,
    /// Input ops run one at a time, so the same id sent twice at once still acts once.
    acting: Mutex<()>,
    input_on: AtomicBool,
}

/// A delta names the epoch its `seq` counts in: after a restart the numbers start again, so the
/// `seq` alone does not tell a client that its document is the old one (tracker 325).
fn delta_line(
    epoch: &str,
    seq: u64,
    delta: &Delta,
) -> Line {
    caps::line(Kind::delta(delta.op), json!({"epoch": epoch, "seq": seq, "path": delta.path, "value": delta.value}))
}

impl Inner {
    fn snapshot(&self) -> Line {
        self.snapshot_window(WINDOW)
    }

    /// A snapshot whose blocks are those of the last `window` turns (at most `WINDOW`), for a client
    /// that wants to draw at once and asks for the rest with a plain snapshot after.
    fn snapshot_window(
        &self,
        window: usize,
    ) -> Line {
        let base = base_of(&self.state, window.clamp(1, WINDOW));
        let mut state = self.state.clone();
        state.blocks.drain(..base);
        let fields = json!({"v": VERSION, "epoch": self.state.session.epoch, "seq": self.log.seq,
            "blocks_base": self.state.dropped + base, "state": state});
        caps::line(Kind::Snapshot, fields)
    }

    /// The lines that bring a client holding `since` up to date, or a snapshot.
    fn catch_up(
        &self,
        since: Option<&str>,
        window: usize,
    ) -> Vec<Line> {
        self.log.after(&self.state.session.epoch, since).unwrap_or_else(|| vec![self.snapshot_window(window)])
    }
}

/// The `window` of a `hello` or `snapshot` op: the turns the snapshot's blocks cover, `WINDOW` without one.
fn window_of(op: &Value) -> usize {
    op.get("window").and_then(Value::as_u64).map_or(WINDOW, |n| usize::try_from(n).unwrap_or(WINDOW))
}

/// The lines of `reader` as bytes, up to a read error. A line that is not UTF-8 is still one line
/// (`BufRead::lines` would stop there), so a caller can skip it and go on.
pub(super) fn raw_lines(
    mut reader: impl BufRead,
    max: usize,
) -> impl Iterator<Item = Vec<u8>> {
    std::iter::from_fn(move || {
        loop {
            match safe::next_line(&mut reader, max) {
                Ok(safe::Line::Eof) | Err(_) => return None,
                Ok(safe::Line::Long) => continue, // too long to be ours: skipped, not held
                Ok(safe::Line::Text(mut line)) => {
                    while line.last().is_some_and(|b| matches!(b, b'\n' | b'\r')) {
                        line.pop();
                    }
                    return Some(line);
                }
            }
        }
    })
}

/// Index in memory of the first block of the last `window` turns.
fn base_of(
    state: &State,
    window: usize,
) -> usize {
    let from = state.turns.len().saturating_sub(window);
    let recent: Vec<&str> = state.turns[from..].iter().map(|t| t.id.as_str()).collect();
    state.blocks.iter().position(|b| recent.contains(&b.turn.as_str())).unwrap_or(state.blocks.len())
}

/// Drop the blocks older than the window, in batches; the turns stay as headers.
fn prune(state: &mut State) {
    let base = base_of(state, WINDOW);
    if base >= SLACK {
        state.blocks.drain(..base);
        state.dropped += base;
    }
}

/// The longest line of the journal kept (a tool result of Claude can be large) and of a client's request.
const JOURNAL_LINE: usize = 16 << 20;
pub(super) const REQUEST_LINE: usize = 64 << 10;

/// The `turn` reply for `id` from `state`; block indices are absolute.
fn turn_of(
    state: &State,
    id: &str,
) -> Value {
    match state.turns.iter().find(|t| t.id == id) {
        Some(turn) => {
            let blocks: Vec<Value> = state
                .blocks
                .iter()
                .enumerate()
                .filter(|(_, b)| b.turn == id)
                .map(|(i, b)| json!({"i": i + state.dropped, "block": b}))
                .collect();
            json!({"type": "turn", "id": id, "turn": turn, "blocks": blocks})
        }
        None => no_such_turn(id),
    }
}

/// The most characters of one tool result `get result` answers (the last ones).
const RESULT_CAP: usize = 2 << 20;

/// `get result`: the newest tool_result for the tool_use `id` in the journal at `path`, its text as
/// the document makes it (`state::text_of`) but whole, up to `RESULT_CAP`.
fn result_from_journal(
    path: Option<&Path>,
    id: &str,
) -> Value {
    let needle = serde_json::to_string(id).unwrap_or_default();
    let mut found = None;
    for line in path.into_iter().filter(|_| !id.is_empty()).flat_map(journal_lines) {
        if !line.windows(needle.len()).any(|w| w == needle.as_bytes()) {
            continue;
        }
        let Ok(event) = serde_json::from_slice::<Value>(&line) else { continue };
        let items = event.pointer("/message/content").and_then(Value::as_array).into_iter().flatten();
        if let Some(item) = items.filter(|i| i["type"] == "tool_result" && i["tool_use_id"] == id).last() {
            found = Some(item.clone());
        }
    }
    let Some(item) = found else {
        return json!({"type": "result", "id": id, "error": "not in the journal"});
    };
    let text = text_of(item.get("content").unwrap_or(&Value::Null));
    let ok = !item.get("is_error").and_then(Value::as_bool).unwrap_or(false);
    let mut answer = json!({"type": "result", "id": id, "ok": ok});
    if text.chars().count() > RESULT_CAP {
        answer["text"] = tail(&text, RESULT_CAP).into();
        answer["capped"] = true.into();
    } else {
        answer["text"] = text.into();
    }
    answer
}

/// Where an old turn is in the journal. A rotation drops the journal's oldest file, so its fold
/// numbers turns and blocks lower than the live document does: a turn is known by its start, and the
/// first block still held gives the distance.
struct Sought {
    id: String,
    started: f64,
    /// The start of the first held block's turn, and that block's index in the document.
    held: (f64, usize),
}

impl Sought {
    fn new(
        state: &State,
        id: &str,
    ) -> Option<Sought> {
        let started = |id: &str| state.turns.iter().find(|t| t.id == id).map(|t| t.started);
        let held = (started(&state.blocks.first()?.turn)?, state.dropped);
        Some(Sought { id: id.into(), started: started(id)?, held })
    }
}

/// An old turn: fold the journal up to the first block the live document holds, pruned as that is.
/// An event for a block already dropped adds it again, which numbers every later block one higher:
/// unpruned, it would change the old block, and the turn's indices would not meet the document's.
fn turn_from_journal(
    path: &Path,
    sought: &Sought,
) -> Value {
    let mut state = State::default();
    let mut found = None;
    for line in journal_lines(path) {
        let Ok(event) = serde_json::from_slice::<Value>(&line) else { continue };
        fold_in_place(&mut state, &event);
        prune(&mut state);
        let Some(last) = state.turns.last() else { continue };
        if found.is_none() && last.started == sought.started && last.state != TurnState::Running {
            found = Some(turn_of(&state, &last.id));
        }
        if last.started != sought.held.0 {
            continue;
        }
        let Some(first) = state.blocks.iter().position(|b| b.turn == last.id) else { continue };
        let Some(mut answer) = found else { break };
        answer["id"] = sought.id.as_str().into();
        answer["turn"]["id"] = sought.id.as_str().into();
        answer["turn"]["n"] = sought.id.trim_start_matches('t').parse::<u64>().unwrap_or(0).into();
        for row in answer["blocks"].as_array_mut().into_iter().flatten() {
            let i = row["i"].as_u64().unwrap_or(0) as usize;
            row["i"] = (i + sought.held.1).saturating_sub(first + state.dropped).into();
            row["block"]["turn"] = sought.id.as_str().into();
        }
        return answer;
    }
    no_such_turn(&sought.id)
}

fn no_such_turn(id: &str) -> Value {
    json!({"type": "turn", "id": id, "error": "no such turn"})
}

/// The journal's lines in order: the rotated `<name>.1` (when there is one), then the file itself.
fn journal_lines(path: &Path) -> impl Iterator<Item = Vec<u8>> {
    [rotated(path), path.to_owned()]
        .into_iter()
        .filter_map(|p| safe::open_read(&p).ok())
        .flat_map(|f| raw_lines(BufReader::new(f), JOURNAL_LINE))
}

fn rotated(path: &Path) -> PathBuf {
    let mut rotated = path.as_os_str().to_owned();
    rotated.push(".1");
    PathBuf::from(rotated)
}

impl Hub {
    pub fn new(role: &str) -> Arc<Hub> {
        Self::with_ring(role, RING)
    }

    pub fn with_ring(
        role: &str,
        ring_size: usize,
    ) -> Arc<Hub> {
        Arc::new(Hub {
            actor: Mutex::new(None),
            acting: Mutex::new(()),
            input_on: AtomicBool::new(false),
            inner: Mutex::new(Inner {
                acks: HashMap::new(),
                ack_order: VecDeque::new(),
                ack_file: None,
                state: State::new(role, "claude", Mode::Headless, &uuid4()),
                log: Log::new(ring_size),
                journal: None,
                restored: false,
            }),
        })
    }

    /// A hub that starts from the journal at `path` (a crash or restart of the broker): the document is
    /// the fold of its lines under a new epoch, so every client takes a snapshot. A missing journal
    /// gives an empty hub. The journal is bounded by its rotation; pruning bounds memory as it folds.
    pub fn restore(
        role: &str,
        path: &Path,
    ) -> Arc<Hub> {
        Self::restore_tail(role, path).0
    }

    /// `restore`, and the tail that goes on where its fold ended.
    fn restore_tail(
        role: &str,
        path: &Path,
    ) -> (Arc<Hub>, Tail) {
        let hub = Self::with_ring(role, RING);
        hub.lock().journal = Some(path.to_owned());
        hub.load_acks(&path.with_file_name("acks.jsonl"));
        let feed = |line: &[u8]| {
            if let Ok(event) = serde_json::from_slice::<Value>(line) {
                hub.feed(&event);
            }
        };
        // the file is held before the older one is read, which takes a while
        let mut tail = Tail::new(path);
        let ino = |f: &File| f.metadata().map(|m| m.ino()).ok();
        // after a rotation just now, the older one is the file held
        let older = safe::open_read(&rotated(path)).ok().filter(|f| tail.file.as_ref().and_then(|t| ino(t.get_ref())) != ino(f));
        for line in older.into_iter().flat_map(|f| raw_lines(BufReader::new(f), JOURNAL_LINE)) {
            feed(&line);
        }
        tail.read(feed);
        if let Some(block) = safe::read_bounded(&path.with_file_name(READ), 256).ok().and_then(|b| String::from_utf8(b).ok()) {
            hub.feed(&json!({"type": "shim_read", "block": block}));
        }
        let mut inner = hub.lock();
        inner.log.reset();
        inner.restored = !inner.state.turns.is_empty();
        drop(inner);
        (hub, tail)
    }

    /// Read back the acks kept across a restart (the last `ACKS`) and keep writing to `file`.
    fn load_acks(
        &self,
        file: &Path,
    ) {
        let mut inner = self.lock();
        let mut lines = 0;
        for line in safe::open_read(file).into_iter().flat_map(|f| raw_lines(BufReader::new(f), 1 << 16)) {
            lines += 1;
            if let Some((id, ack)) = serde_json::from_slice::<Value>(&line).ok().and_then(|v| Some((v.get("id")?.as_str()?.to_owned(), v))) {
                inner.remember(id, ack);
            }
        }
        inner.ack_file = Some((file.to_owned(), lines));
    }

    /// What keeps the session from the API now.
    pub fn trouble(&self) -> Option<super::trouble::Trouble> {
        self.lock().state.session.trouble.clone()
    }

    #[cfg(test)]
    pub fn document(&self) -> Value {
        json!(self.lock().state)
    }

    /// Let clients of the socket send input ops (the role's `session.shim_input`); off, they answer
    /// `input disabled`, because every process that reaches the socket file can write to it.
    pub fn enable_input(&self) {
        self.input_on.store(true, Ordering::SeqCst);
    }

    /// Who acts on input ops; without one every input op answers `no session`.
    pub fn set_actor(
        &self,
        actor: Weak<dyn Actor>,
    ) {
        *self.actor.lock().unwrap_or_else(PoisonError::into_inner) = Some(actor);
    }

    /// One input op: its ack. Never called with the document lock held (the actor feeds the hub).
    fn input(
        &self,
        name: &str,
        op: &Value,
    ) -> Value {
        let text = |k: &str| op.get(k).and_then(Value::as_str);
        // `heard` and `read` only record, they act on nothing, so they are open even while input is off.
        if !["heard", "read"].contains(&name) &&!self.input_on.load(Ordering::SeqCst) {
            return json!({"type": "ack", "id": text("id"), "ok": false, "error": "input disabled"});
        }
        let _one = self.acting.lock().unwrap_or_else(PoisonError::into_inner);
        let Some(id) = text("id").filter(|i| !i.is_empty() && i.len() <= NAME_MAX) else {
            return json!({"type": "ack", "id": null, "ok": false, "error": "id required"});
        };
        if name == "read" {
            // the same twice changes nothing, so its ack need not be kept
            return match self.read(text("block").unwrap_or("")) {
                Ok(()) => json!({"type": "ack", "id": id, "ok": true}),
                Err(error) => json!({"type": "ack", "id": id, "ok": false, "error": error}),
            };
        }
        if let Some(done) = self.lock().acks.get(id) {
            return done.clone();
        }
        let refused = op.get("replay") == Some(&Value::Bool(true)) && NO_LATE.contains(&name);
        let device = text("device").unwrap_or("");
        let result = if refused { Err("not taken: sent again after the link was lost".to_owned()) } else if name == "heard" { self.heard(id, device) } else { self.check(name, op, device).and_then(|actor| match name {
            "say" => actor.say(text("text").unwrap_or(""), device),
            "interrupt" => actor.interrupt(),
            "background" => actor.background(),
            "stop" => actor.stop(&self.task_of(text("agent").unwrap_or(""))),
            "rewind" => actor.rewind(&self.entry_of(text("block").unwrap_or(""))?),
            "approve" => actor.answer(text("permission").unwrap_or(""), Decision::Allow(op.get("updated_input").cloned()), device),
            _ => actor.answer(text("permission").unwrap_or(""), Decision::Deny(text("message").map(str::to_owned)), device),
        }) };
        let ack = match result {
            Ok(()) => json!({"type": "ack", "id": id, "ok": true}),
            Err(error) => json!({"type": "ack", "id": id, "ok": false, "error": error}),
        };
        let mut inner = self.lock();
        if name == "heard" && result_failed(&ack) {
            return ack; // a refused probe must not block the real message with the same id
        }
        inner.remember(id.to_owned(), ack.clone());
        inner.persist(&ack);
        ack
    }

    /// A message that reached claude by a hook (`additionalContext`, which claude keeps only in its
    /// session file, never on the stream): the user block it would have had by channel. The text is
    /// read here from the user's bus box (`<bus>/<role>/user/<device>/<id>`, written only by the
    /// user's Emacs), never taken from the caller, so a client of the socket cannot forge a message.
    /// Nothing is sent to claude. The op's id acts once, so a retry makes no second block.
    fn heard(
        &self,
        id: &str,
        device: &str,
    ) -> Result<(), String> {
        let plain = |c: char| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-';
        if device.is_empty() || device.len() > 64 || device.starts_with('-') || !device.chars().all(plain) {
            return Err("bad device".into());
        }
        if !id.starts_with(|c: char| c.is_ascii_digit()) || !id.chars().all(|c| c.is_ascii_alphanumeric() || "._-".contains(c)) {
            return Err("bad id".into());
        }
        let role = self.lock().state.session.role.clone();
        if role.is_empty() || role.len() > 32 || !role.chars().all(plain) {
            return Err("no role".into());
        }
        let root = crate::env("NEOMOON_BUS_DIR")
            .map_or_else(|| super::home().join("claude/.services/bus"), PathBuf::from);
        let file = root.join(role).join("user").join(device).join(id);
        let meta = fs::metadata(&file).map_err(|_| "no such message".to_string())?;
        if !meta.is_file() || meta.len() > HEARD_MAX {
            return Err("not a message".into());
        }
        let mut text = fs::read_to_string(&file).map_err(|_| "unreadable message".to_string())?;
        // words with attributes (`{"meta":{..},"text":..}`, the user channel's envelope): the words alone
        if text.starts_with("{\"meta\":")
            && let Ok(Value::Object(mut envelope)) = serde_json::from_str(&text)
            && let Some(Value::String(words)) = envelope.remove("text")
        {
            text = words;
        }
        if text.trim().is_empty() {
            return Err("text required".into());
        }
        self.feed(&json!({"type": "shim_user", "text": text, "device": device, "heard": true}));
        Ok(())
    }

    /// Move the read mark forward to the reply `block`. One at or before the mark changes nothing: a
    /// client that is behind cannot unread a reply. A mark whose block is pruned is older than any held.
    fn read(
        &self,
        block: &str,
    ) -> Result<(), String> {
        let file = {
            let inner = self.lock();
            let at = |id: &str| inner.state.blocks.iter().position(|b| b.id == id);
            let to = at(block).ok_or("unknown block")?;
            let b = &inner.state.blocks[to];
            if b.agent.is_some() || !matches!(b.kind, super::state::Kind::Text { .. }) {
                return Err("not a reply".into());
            }
            if at(&inner.state.session.read).is_some_and(|was| was >= to) {
                return Ok(());
            }
            inner.journal.as_ref().map(|j| j.with_file_name(READ))
        };
        if let Some(file) = file {
            safe::write_atomic(&file, block).map_err(|e| e.to_string())?;
        }
        self.feed(&json!({"type": "shim_read", "block": block}));
        Ok(())
    }

    /// The op's own fields against the document: the actor to run it, or the reason it is refused.
    fn check(
        &self,
        name: &str,
        op: &Value,
        device: &str,
    ) -> Result<Arc<dyn Actor>, String> {
        let text = |k: &str| op.get(k).and_then(Value::as_str);
        if device.len() > NAME_MAX {
            return Err("device too long".into());
        }
        match name {
            "say" if text("text").is_none_or(str::is_empty) => return Err("text required".into()),
            "stop" => {
                let id = text("agent").filter(|a| !a.is_empty()).ok_or("agent required")?;
                let state = &self.lock().state;
                let agent = state.agents.iter().find(|a| a.id == id).map(|a| &a.state);
                match agent.or_else(|| state.todos.iter().find(|t| t.id == id).map(|t| &t.state)) {
                    None => return Err("unknown agent".into()),
                    Some(s) if s != "running" => return Err("not running".into()),
                    Some(_) => {}
                }
            }
            "rewind" => {
                let id = text("block").filter(|b| !b.is_empty()).ok_or("block required")?;
                self.entry_of(id)?;
            }
            "approve" | "deny" => {
                let id = text("permission").ok_or("permission required")?;
                match self.lock().state.permissions.iter().find(|p| p.id == id) {
                    None => return Err("unknown permission".into()),
                    Some(p) if p.state != PermissionState::Asked => return Err("answered".into()),
                    Some(_) => {}
                }
            }
            _ => {}
        }
        let actor = self.actor.lock().unwrap_or_else(PoisonError::into_inner).clone();
        actor.and_then(|a| a.upgrade()).ok_or_else(|| "no session".into())
    }

    /// The task id to stop for an agent of the document: its `task_id` when known, else its id, as for a command.
    fn task_of(&self, agent: &str) -> String {
        let inner = self.lock();
        match inner.state.agents.iter().find(|a| a.id == agent) {
            Some(a) if !a.task_id.is_empty() => a.task_id.clone(),
            _ => agent.to_owned(),
        }
    }

    /// The session file's entry of the user block `block`, or why it cannot be rewound to: claude
    /// names the entry when it replays the message, so a block it has not replayed has none.
    fn entry_of(
        &self,
        block: &str,
    ) -> Result<String, String> {
        let inner = self.lock();
        if let Some(entry) = inner.state.entries.of(block) {
            return Ok(entry.to_owned());
        }
        Err(match inner.state.blocks.iter().find(|b| b.id == block).map(|b| &b.kind) {
            Some(super::state::Kind::User { .. }) => "no session entry for that message yet",
            Some(_) => "not a user message",
            None => "unknown block",
        }
        .into())
    }

    /// The document, whatever a panicking thread left: a poisoned lock is taken over, never fatal.
    fn lock(&self) -> MutexGuard<'_, Inner> {
        self.inner.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// `get turn`: from the document while it holds the turn's blocks, else from the journal, which is
    /// read without the document lock.
    fn turn(
        &self,
        id: &str,
    ) -> Value {
        let inner = self.lock();
        let kept = inner.state.blocks.iter().any(|b| b.turn == id);
        let Some(path) = inner.journal.clone().filter(|_| !kept && inner.state.dropped > 0) else {
            return turn_of(&inner.state, id);
        };
        let sought = Sought::new(&inner.state, id);
        drop(inner);
        sought.map_or_else(|| no_such_turn(id), |s| turn_from_journal(&path, &s))
    }

    /// True once, when the hub started on a journal that held turns: the claude it described is gone.
    pub fn take_restored(&self) -> bool {
        std::mem::take(&mut self.lock().restored)
    }

    /// Fold one line (claude's own, or one of the broker's `shim_*` lines) and send its deltas.
    pub fn feed(
        &self,
        event: &Value,
    ) {
        let mut event = event.clone();
        if let Value::Object(o) = &mut event {
            o.entry("at").or_insert_with(|| now().into());
        }
        let restart = event.get("type").and_then(Value::as_str) == Some("shim_restart");
        if restart {
            event["epoch"] = uuid4().into();
        }
        let mut inner = self.lock();
        let dropped = inner.state.dropped;
        // One event the fold chokes on must not take the broker's feed down with it.
        let folded = catch_unwind(AssertUnwindSafe(|| {
            #[cfg(test)]
            assert!(event.get("type").and_then(Value::as_str) != Some("shim_test_panic"));
            fold_in_place(&mut inner.state, &event)
        }));
        let Ok(mut deltas) = folded else { return };
        for delta in &mut deltas {
            if let Some(rest) = delta.path.strip_prefix("/blocks/") {
                let (i, tail) = rest.split_once('/').unwrap_or((rest, ""));
                if let Ok(i) = i.parse::<usize>() {
                    let tail = if tail.is_empty() { String::new() } else { format!("/{tail}") };
                    delta.path = format!("/blocks/{}{tail}", i + dropped);
                }
            }
        }
        prune(&mut inner.state);
        if restart {
            inner.log.reset();
            let line = inner.snapshot();
            inner.log.broadcast(&line);
            return;
        }
        for delta in deltas {
            let epoch = inner.state.session.epoch.clone();
            inner.log.push(|seq| delta_line(&epoch, seq, &delta));
        }
    }
}

impl Speaker for Hub {
    /// One request line of a client; replies go through `out`, in order with the deltas.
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
        let name = op.get("op").and_then(Value::as_str).unwrap_or("");
        let mut inner = self.lock();
        match name {
            "hello" => {
                let versions = op.get("v").and_then(Value::as_array).cloned().unwrap_or_default();
                if !versions.iter().any(|v| v.as_u64() == Some(u64::from(VERSION))) {
                    reply(caps::error(&format!("only v{VERSION} is spoken")));
                    return false;
                }
                out.hello(op); // under the document lock: no delta passes between the list and the catch-up
                for l in inner.catch_up(op.get("since").and_then(Value::as_str), window_of(op)) {
                    reply(l);
                }
                inner.log.join(out, sock, joined);
            }
            "get" if op.get("what").and_then(Value::as_str) == Some("result") => {
                let journal = inner.journal.clone();
                drop(inner); // the journal is read without the document lock
                let id = op.get("id").and_then(Value::as_str).unwrap_or("");
                reply(caps::line(Kind::Result, result_from_journal(journal.as_deref(), id)));
            }
            "get" => {
                let id = op.get("id").and_then(Value::as_str).unwrap_or("");
                drop(inner);
                reply(caps::line(Kind::Turn, self.turn(id)));
            }
            _ if !*joined => reply(caps::error("hello first")),
            "snapshot" => reply(inner.snapshot_window(window_of(op))),
            "say" | "heard" | "read" | "interrupt" | "background" | "stop" | "rewind" | "approve" | "deny" => {
                drop(inner); // the actor feeds the hub
                reply(caps::line(Kind::Ack, self.input(name, op)));
            }
            _ => reply(caps::line(Kind::Ack, json!({"id": op.get("id"), "ok": false, "error": "unknown op"}))),
        }
        true
    }
}

/// One client of a socket: its writer thread behind a bounded queue, then its request lines.
fn client(
    hub: &impl Speaker,
    stream: UnixStream,
) {
    let Ok(mut out) = stream.try_clone() else { return };
    let _ = out.set_write_timeout(Some(WRITE_TIMEOUT)); // a client that stops reading is dropped, not waited on
    let (tx, rx) = sync_channel::<String>(QUEUE);
    thread::spawn(move || {
        for line in rx {
            if line.is_empty() || writeln!(out, "{line}").is_err() {
                break;
            }
        }
        let _ = out.shutdown(std::net::Shutdown::Both);
    });
    let out = Out::new(tx);
    let mut joined = false;
    for line in raw_lines(BufReader::new(&stream), REQUEST_LINE) {
        match serde_json::from_slice::<Value>(&line) {
            Ok(op) if !hub.request(&op, &out, &stream, &mut joined) => break,
            Ok(_) => {}
            Err(_) => {
                let _ = out.send(&caps::error("not json"));
            }
        }
    }
    out.close();
}

/// Listen on `path` (mode 0600); the accept loop runs in a thread of its own.
pub(super) fn serve(
    hub: Arc<impl Speaker>,
    path: &Path,
) -> std::io::Result<()> {
    let listener = bind_private(path)?;
    thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            let hub = Arc::clone(&hub);
            thread::spawn(move || client(&*hub, stream));
        }
    });
    Ok(())
}

/// A listener on `path`, mode 0600 from the first moment. A socket that answers belongs to a live
/// owner and is left alone (`AddrInUse`); a stale one is replaced.
pub fn bind_private(path: &Path) -> std::io::Result<UnixListener> {
    // A socket that answers belongs to a live broker: leave it. One that does not is stale.
    if UnixStream::connect(path).is_ok() {
        return Err(std::io::Error::new(std::io::ErrorKind::AddrInUse, format!("{} is served already", path.display())));
    }
    // Bind inside a directory only we can enter, then move the socket into place, so it is never
    // reachable with the default umask's mode.
    let parent = path.parent().unwrap_or(Path::new("."));
    let private = parent.join(format!(".shim-{}", std::process::id()));
    let _ = fs::remove_dir_all(&private);
    fs::DirBuilder::new().mode(0o700).create(&private)?;
    let bound = (|| -> std::io::Result<UnixListener> {
        let listener = UnixListener::bind(private.join("s"))?;
        fs::set_permissions(private.join("s"), fs::Permissions::from_mode(0o600))?;
        fs::rename(private.join("s"), path)?;
        Ok(listener)
    })();
    let _ = fs::remove_dir_all(&private);
    bound
}

/// A client's copy of the document: what `session tap` and the tests follow the owner with.
pub struct Replica {
    pub state: State,
    pub base: usize,
    pub epoch: String,
    pub seq: u64,
}

impl Replica {
    /// Take one line from the owner. `Err` means resync (a gap, or a delta of an epoch whose snapshot
    /// this replica does not hold); other lines are not the document's.
    pub fn take(
        &mut self,
        line: &Value,
    ) -> Result<(), String> {
        match line.get("type").and_then(Value::as_str) {
            Some("snapshot") => {
                self.state = State::parse(&line["state"].to_string())?;
                self.base = line["blocks_base"].as_u64().unwrap_or(0) as usize;
                self.epoch = line["epoch"].as_str().unwrap_or("").into();
                self.seq = line["seq"].as_u64().unwrap_or(0);
            }
            Some("delta") => {
                let epoch = line["epoch"].as_str().unwrap_or("");
                if epoch != self.epoch {
                    return Err(format!("epoch: have {:?}, got {epoch:?}", self.epoch));
                }
                let seq = line["seq"].as_u64().unwrap_or(0);
                if seq <= self.seq {
                    return Ok(());
                }
                if seq != self.seq + 1 {
                    return Err(format!("gap: have {}, got {seq}", self.seq));
                }
                let mut delta: Delta = serde_json::from_value(line.clone()).map_err(|e| e.to_string())?;
                if let Some(rest) = delta.path.strip_prefix("/blocks/") {
                    let (i, tail) = rest.split_once('/').unwrap_or((rest, ""));
                    let i: usize = i.parse().map_err(|_| "bad block index")?;
                    if i < self.base {
                        self.seq = seq;
                        return Ok(());
                    }
                    let tail = if tail.is_empty() { String::new() } else { format!("/{tail}") };
                    delta.path = format!("/blocks/{}{tail}", i - self.base);
                }
                apply(&mut self.state, &delta)?;
                self.seq = seq;
            }
            _ => {}
        }
        Ok(())
    }

    pub fn cursor(&self) -> String {
        format!("{}-{}", self.epoch, self.seq)
    }

    /// The same view of the document as `other`: compared on the blocks both hold.
    pub fn same_as(
        &self,
        other: &Replica,
    ) -> bool {
        let from = self.base.max(other.base);
        let (mut a, mut b) = (self.state.clone(), other.state.clone());
        a.blocks.drain(..(from - self.base).min(a.blocks.len()));
        b.blocks.drain(..(from - other.base).min(b.blocks.len()));
        self.seq == other.seq && a == b
    }
}

impl Default for Replica {
    fn default() -> Self {
        Replica { state: State::default(), base: 0, epoch: String::new(), seq: 0 }
    }
}

fn read_value(reader: &mut impl BufRead) -> std::io::Result<Option<Value>> {
    let mut line = String::new();
    if reader.read_line(&mut line)? == 0 {
        return Ok(None);
    }
    Ok(serde_json::from_str(&line).ok())
}

/// `session op <role|socket> say <text> | heard <id> <device> | read <block> | interrupt | background | stop <agent> | rewind <block> | approve <permission> | deny <permission> [<message>]`:
/// send one input op under a fresh id and print its ack; the exit code says whether it was ok.
pub fn op(args: &[String]) -> std::process::ExitCode {
    use std::process::ExitCode;
    let usage = "session op <role|socket path> say <text> | heard <id> <device> | read <block> | interrupt | background | stop <agent> | rewind <block> | approve <permission> | deny <permission> [<message>]";
    let (Some(target), Some(verb)) = (args.first(), args.get(1)) else {
        eprintln!("{usage}");
        return ExitCode::from(2);
    };
    let rest = args.get(2).map(|first| if verb == "say" { args[2..].join(" ") } else { first.clone() });
    let mut id = uuid4();
    if verb == "heard" {
        id = args.get(2).cloned().unwrap_or_default(); // the message's own id: a retry acts once
    }
    let device = "op-client";
    let line = match (verb.as_str(), rest) {
        ("say", Some(text)) => json!({"op": "say", "id": id, "text": text, "device": device}),
        ("heard", Some(_)) if args.len() == 4 => json!({"op": "heard", "id": id, "device": args[3]}),
        ("interrupt" | "background", _) => json!({"op": verb, "id": id}),
        ("stop", Some(a)) => json!({"op": "stop", "id": id, "agent": a}),
        ("read" | "rewind", Some(b)) => json!({"op": verb, "id": id, "block": b}),
        ("approve", Some(p)) => json!({"op": "approve", "id": id, "permission": p, "device": device}),
        ("deny", Some(p)) => json!({"op": "deny", "id": id, "permission": p, "message": args.get(3), "device": device}),
        _ => {
            eprintln!("{usage}");
            return ExitCode::from(2);
        }
    };
    let path: PathBuf = if target.contains('/') {
        target.into()
    } else {
        super::home().join("claude/.services").join(target).join("stream/shim.sock")
    };
    match exchange(&path, &line) {
        Ok(true) => ExitCode::SUCCESS,
        Ok(false) => ExitCode::FAILURE,
        Err(e) => {
            eprintln!("session op: {e}");
            ExitCode::FAILURE
        }
    }
}

/// Send `hello` and one op line, print the matching ack, and say whether it was ok; an `error`
/// frame, a line that is not JSON and a closed socket are each reported as what they are.
fn exchange(path: &Path, line: &Value) -> Result<bool, String> {
    let stream = UnixStream::connect(path).map_err(|e| format!("{}: {e}", path.display()))?;
    stream.set_read_timeout(Some(Duration::from_secs(10))).map_err(|e| e.to_string())?;
    let mut out = stream.try_clone().map_err(|e| e.to_string())?;
    let mut reader = BufReader::new(stream);
    writeln!(out, "{}", json!({"op": "hello", "v": [VERSION]})).map_err(|e| e.to_string())?;
    writeln!(out, "{line}").map_err(|e| e.to_string())?;
    loop {
        let mut raw = String::new();
        if reader.read_line(&mut raw).map_err(|e| e.to_string())? == 0 {
            return Err("the socket closed before the ack".into());
        }
        let Ok(value) = serde_json::from_str::<Value>(&raw) else {
            return Err(format!("not json from the server: {}", raw.trim_end()));
        };
        if value["type"] == "error" {
            return Err(format!("the server said: {}", value["error"].as_str().unwrap_or("error")));
        }
        if value["type"] == "ack" && value["id"] == line["id"] {
            println!("{value}");
            return Ok(value["ok"] == true);
        }
    }
}

/// Input for a session this process does not own, through the paths the Emacs clients use: one line
/// on its FIFO `in` (a control request: `interrupt`, `background_tasks`, `stop_task`) and `approve/answers/<id>` for a permission prompt, which the
/// broker reads for a deny (and an AskUserQuestion's answers) only.
struct FifoActor {
    fifo: PathBuf,
    journal: PathBuf,
    approve: PathBuf,
}

/// The answer file id of the permission whose request id is `permission`: the broker journals the
/// `can_use_tool` request, then an `asked` note with the id of its card and the tool; the nth
/// request of a tool pairs with the nth note of that tool.
fn card_of(
    journal: &Path,
    permission: &str,
) -> Option<String> {
    let mut waiting: Vec<(String, String)> = Vec::new(); // request id, tool
    let text = |v: &Value| v.as_str().map_or_else(|| v.to_string(), str::to_owned);
    for line in journal_lines(journal) {
        let Ok(event) = serde_json::from_slice::<Value>(&line) else { continue };
        if event["type"] == "control_request" && event.pointer("/request/subtype").and_then(Value::as_str) == Some("can_use_tool") {
            let tool = event.pointer("/request/tool_name").and_then(Value::as_str).unwrap_or("?");
            waiting.push((text(&event["request_id"]), tool.to_owned()));
        } else if event["type"] == "broker" && event["subtype"] == "asked" {
            let tool = event["tool"].as_str().unwrap_or("?");
            let Some(at) = waiting.iter().position(|(_, t)| t == tool) else { continue };
            let (request, _) = waiting.remove(at);
            if request == permission {
                return Some(text(&event["id"]));
            }
        }
    }
    None
}

impl FifoActor {
    fn line(
        &self,
        line: &str,
    ) -> Result<(), String> {
        use std::os::unix::fs::FileTypeExt;
        use std::os::unix::fs::OpenOptionsExt;
        let meta = fs::symlink_metadata(&self.fifo).map_err(|e| e.to_string())?;
        if !meta.file_type().is_fifo() {
            return Err("no broker".into());
        }
        let mut file = fs::OpenOptions::new()
            .write(true)
            .custom_flags(libc::O_NONBLOCK | libc::O_NOFOLLOW | libc::O_CLOEXEC)
            .open(&self.fifo)
            .map_err(|_| "claude is not running".to_string())?;
        file.write_all(format!("{line}\n").as_bytes()).map_err(|e| e.to_string())
    }

    fn control(
        &self,
        request: Value,
    ) -> Result<(), String> {
        self.line(&json!({"type": "control_request", "request_id": uuid4().replace('-', ""), "request": request}).to_string())
    }
}

impl Actor for FifoActor {
    /// Anyone can write the FIFO, so the user's words do not go there: a client told this puts them
    /// into the role's box on the bus.
    fn say(
        &self,
        _text: &str,
        _device: &str,
    ) -> Result<(), String> {
        Err("input disabled".into())
    }

    fn interrupt(&self) -> Result<(), String> {
        self.control(json!({"subtype": "interrupt"}))
    }

    fn background(&self) -> Result<(), String> {
        self.control(json!({"subtype": "background_tasks"}))
    }

    fn stop(
        &self,
        task: &str,
    ) -> Result<(), String> {
        self.control(json!({"subtype": "stop_task", "task_id": task}))
    }

    fn answer(
        &self,
        permission: &str,
        decision: Decision,
        _device: &str,
    ) -> Result<(), String> {
        let id = card_of(&self.journal, permission).ok_or("unknown permission")?;
        let file = self.approve.join("answers").join(&id);
        if !self.approve.join("requests").join(format!("{id}.json")).exists() || file.exists() {
            return Err("answered".into());
        }
        let answer = match decision {
            Decision::Deny(message) => json!({"behavior": "deny",
                "message": message.filter(|m| !m.is_empty()).unwrap_or_else(|| "The user denied this in Neomoon".into())}),
            Decision::Allow(Some(input)) if input.get("answers").is_some_and(Value::is_object) => {
                json!({"behavior": "allow", "answers": input["answers"]})
            }
            Decision::Allow(_) => return Err("allowing works only in the terminal".into()),
        };
        super::write_atomic(&file, &answer.to_string()).map_err(|e| e.to_string())
    }

    /// 2.0 has no rewind yet, and nobody reads the role's file for one.
    fn rewind(
        &self,
        _entry: &str,
    ) -> Result<(), String> {
        Err("this session cannot be rewound yet".into())
    }
}

/// The journal's lines as they are written. The file is held open, so what it got before a rotation
/// is read to its end, and `line` keeps the start of a line until the rest of it is there.
struct Tail {
    path: PathBuf,
    file: Option<BufReader<File>>,
    line: Vec<u8>,
}

impl Tail {
    /// From the start of the file that is there now.
    fn new(path: &Path) -> Tail {
        Tail { path: path.to_owned(), file: safe::open_read(path).ok().map(BufReader::new), line: Vec::new() }
    }

    /// Give every whole line that is new to `take`.
    fn read(
        &mut self,
        mut take: impl FnMut(&[u8]),
    ) {
        loop {
            // looked for before the old one is read: all it got before the rename is then in it
            let next = self.replaced();
            while self.file.as_mut().and_then(|f| f.read_until(b'\n', &mut self.line).ok()).is_some_and(|n| n > 0)
                && self.line.ends_with(b"\n")
            {
                take(&self.line);
                self.line.clear();
            }
            let Some(next) = next else { return };
            self.file = Some(BufReader::new(next));
            self.line.clear();
        }
    }

    /// The file now at the path, when it is not the one held or that one became shorter.
    fn replaced(&mut self) -> Option<File> {
        let now = fs::metadata(&self.path).ok()?;
        let held = self.file.as_mut().is_some_and(|f| {
            f.get_ref().metadata().is_ok_and(|m| m.ino() == now.ino()) && f.stream_position().is_ok_and(|at| at <= now.len())
        });
        if held { None } else { safe::open_read(&self.path).ok() }
    }
}

/// `session follow <role> [<stream dir>]`: serve a role's document read only from its journal, for a
/// session that 2.0 runs. `interrupt`, `background` and `stop` go onto its FIFO `<stream dir>/in`, the
/// line the Emacs clients write.
pub fn follow(args: &[String]) -> std::process::ExitCode {
    use std::process::ExitCode;
    let Some(role) = args.first() else {
        eprintln!("session follow <role> [<stream dir>]");
        return ExitCode::from(2);
    };
    let dir = args
        .get(1)
        .map_or_else(|| super::home().join("claude/.services").join(role).join("stream"), PathBuf::from);
    let journal = dir.join("stream.jsonl");
    let (hub, mut tail) = Hub::restore_tail(role, &journal);
    let sock = dir.join("shim.sock");
    let fifo: Arc<dyn Actor> = Arc::new(FifoActor {
        fifo: dir.join("in"),
        journal: journal.clone(),
        approve: std::env::var_os("APPROVE_DIR")
            .filter(|v| !v.is_empty())
            .map_or_else(|| super::home().join("claude/.services/approve"), PathBuf::from),
    });
    hub.set_actor(Arc::downgrade(&fifo));
    hub.enable_input();
    if let Err(e) = serve(Arc::clone(&hub), &sock) {
        eprintln!("session follow:{}: {e}", sock.display());
        return ExitCode::FAILURE;
    }
    loop {
        thread::sleep(Duration::from_millis(200));
        tail.read(|line| {
            if let Ok(event) = serde_json::from_slice::<Value>(line) {
                hub.feed(&event);
            }
        });
    }
}

/// `session tap <role|socket> [verify [<secs>]]`
pub fn tap(args: &[String]) -> std::process::ExitCode {
    use std::process::ExitCode;
    let Some(target) = args.first() else {
        eprintln!("session tap <role|socket path> [verify [<secs>]]");
        return ExitCode::from(2);
    };
    let path = if target.contains('/') {
        target.into()
    } else {
        super::home().join("claude/.services").join(target).join("stream/shim.sock")
    };
    let verify = args.get(1).is_some_and(|a| a == "verify");
    let secs: u64 = args.get(2).and_then(|s| s.parse().ok()).unwrap_or(5);
    let run = || -> Result<bool, String> {
        let stream = UnixStream::connect(&path).map_err(|e| format!("{}: {e}", path.display()))?;
        let mut out = stream.try_clone().map_err(|e| e.to_string())?;
        let mut reader = BufReader::new(stream);
        let send = |out: &mut UnixStream, v: Value| writeln!(out, "{v}").map_err(|e| e.to_string());
        send(&mut out, json!({"op": "hello", "v": [VERSION]}))?;
        let mut replica = Replica::default();
        let deadline = std::time::Instant::now() + Duration::from_secs(secs);
        reader.get_ref().set_read_timeout(Some(Duration::from_millis(200))).map_err(|e| e.to_string())?;
        let mut asked = false;
        loop {
            let value = match read_value(&mut reader) {
                Ok(Some(v)) => v,
                Ok(None) => return Ok(!verify),
                Err(e) if matches!(e.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut) => {
                    if verify && !asked && std::time::Instant::now() >= deadline {
                        send(&mut out, json!({"op": "snapshot"}))?;
                        asked = true;
                    }
                    continue;
                }
                Err(e) => return Err(e.to_string()),
            };
            println!("{value}");
            if !verify {
                continue;
            }
            if value["type"] == "snapshot" && asked {
                let mut fresh = Replica::default();
                fresh.take(&value)?;
                let same = replica.same_as(&fresh);
                eprintln!("tap verify: {} at {}", if same { "ok" } else { "DIFFERS" }, fresh.cursor());
                return Ok(same);
            }
            if let Err(e) = replica.take(&value) {
                eprintln!("tap: {e}; asking for a snapshot");
                send(&mut out, json!({"op": "snapshot"}))?;
            }
        }
    };
    match run() {
        Ok(true) => ExitCode::SUCCESS,
        Ok(false) => ExitCode::FAILURE,
        Err(e) => {
            eprintln!("session tap: {e}");
            ExitCode::FAILURE
        }
    }
}

#[cfg(test)]
mod traces;

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;

    fn scratch(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("shim-test-{}-{name}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn events(name: &str) -> Vec<Value> {
        let path = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join(format!("tests/fixtures/session/{name}.jsonl"));
        fs::read_to_string(path).unwrap().lines().map(|l| serde_json::from_str(l).unwrap()).collect()
    }

    struct Client {
        reader: BufReader<UnixStream>,
        out: UnixStream,
    }

    impl Client {
        fn connect(path: &Path) -> Client {
            let stream = UnixStream::connect(path).unwrap();
            stream.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
            Client { out: stream.try_clone().unwrap(), reader: BufReader::new(stream) }
        }

        fn send(&mut self, v: Value) {
            writeln!(self.out, "{v}").unwrap();
        }

        fn line(&mut self) -> Value {
            read_value(&mut self.reader).unwrap().unwrap()
        }

        fn catch_up(&mut self, replica: &mut Replica, upto: u64) {
            while replica.seq < upto {
                let v = self.line();
                replica.take(&v).unwrap();
            }
        }
    }

    fn start(name: &str, ring: usize) -> (Arc<Hub>, PathBuf) {
        let sock = scratch(name).join("shim.sock");
        let hub = Hub::with_ring("manager", ring);
        serve(Arc::clone(&hub), &sock).unwrap();
        (hub, sock)
    }

    fn seq(hub: &Hub) -> u64 {
        hub.inner.lock().unwrap().log.seq
    }

    fn contract(name: &str) -> Value {
        let path = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join(format!("../../tests/contract/{name}.json"));
        serde_json::from_str(&fs::read_to_string(path).unwrap()).unwrap()
    }

    /// The name a client lists for a line on the wire.
    fn kind_name(v: &Value) -> String {
        match v["op"].as_str().filter(|_| v["type"] == "delta") {
            Some(op) => format!("delta.{op}"),
            None => v["type"].as_str().unwrap_or("?").to_owned(),
        }
    }

    #[test]
    fn a_recorded_old_client_is_answered_as_before_and_gets_every_delta() {
        let (hub, sock) = start("old-client", RING);
        let mut c = Client::connect(&sock);
        let mut replica = Replica::default();
        for step in contract("shim-old-client")["steps"].as_array().unwrap() {
            c.send(step["send"].clone());
            let got = c.line();
            assert_eq!(got["type"], step["expect"], "{}", step["send"]);
            replica.take(&got).unwrap();
        }
        events("tools").iter().for_each(|e| hub.feed(e));
        while replica.seq < seq(&hub) {
            let v = c.line();
            assert_eq!(v["type"], "delta", "an old client is never sent a notice");
            replica.take(&v).unwrap();
        }
        c.send(json!({"op": "snapshot"}));
        let mut fresh = Replica::default();
        fresh.take(&c.line()).unwrap();
        assert!(replica.same_as(&fresh) && !fresh.state.blocks.is_empty());
    }

    #[test]
    fn the_recorded_new_client_follows_without_a_notice_and_gets_only_what_it_listed() {
        let (hub, sock) = start("new-client", RING);
        let hello = contract("shim-client-hello");
        let listed: Vec<&str> = hello["kinds"].as_array().unwrap().iter().filter_map(Value::as_str).collect();
        let mut c = Client::connect(&sock);
        c.send(json!({"op": "hello", "v": [1], "kinds": hello["kinds"], "schema": hello["schema"]}));
        let mut replica = Replica::default();
        replica.take(&c.line()).unwrap();
        c.send(json!({"op": "get", "what": "turn", "id": "t0"})); // `turn` is listed: answered
        assert_eq!(c.line()["type"], "turn");
        c.send(json!({"op": "say", "id": "n1", "text": "hi"}));
        assert_eq!(c.line()["type"], "ack");
        for name in ["tools", "permission", "subagent"] {
            events(name).iter().for_each(|e| hub.feed(e));
        }
        while replica.seq < seq(&hub) {
            let v = c.line();
            assert!(listed.contains(&kind_name(&v).as_str()) && v["type"] != "notice", "{v}");
            replica.take(&v).unwrap();
        }
        c.send(json!({"op": "snapshot"}));
        let mut fresh = Replica::default();
        fresh.take(&c.line()).unwrap();
        assert!(replica.same_as(&fresh));
    }

    #[test]
    fn a_client_that_lists_no_delta_add_is_told_once_and_resyncs_from_a_snapshot() {
        let (hub, sock) = start("no-add", RING);
        let mut c = Client::connect(&sock);
        c.send(json!({"op": "hello", "v": [1], "kinds": ["snapshot", "delta.set", "delta.append", "delta.remove", "ack"]}));
        let mut replica = Replica::default();
        replica.take(&c.line()).unwrap();
        events("tools").iter().for_each(|e| hub.feed(e));
        let (mut notices, mut gap) = (0, false);
        c.send(json!({"op": "say", "id": "end", "text": "x"})); // its ack marks the end of what was sent
        loop {
            let v = c.line();
            match kind_name(&v).as_str() {
                "ack" => break,
                "notice" => {
                    assert_eq!((v["kind"].as_str(), v["text"].as_str()), (Some("delta.add"), Some(caps::UNSUPPORTED)));
                    notices += 1;
                }
                name => {
                    assert_ne!(name, "delta.add");
                    gap |= replica.take(&v).is_err();
                }
            }
        }
        assert_eq!(notices, 1, "one notice for the kind, however many lines were dropped");
        assert!(gap, "the dropped delta is a gap the client sees");
        c.send(json!({"op": "snapshot"}));
        replica.take(&c.line()).unwrap();
        assert_eq!(replica.seq, seq(&hub));
    }

    #[test]
    fn snapshot_then_deltas_replay_to_the_owner() {
        let (hub, sock) = start("replay", RING);
        assert_eq!(fs::metadata(&sock).unwrap().permissions().mode() & 0o777, 0o600);
        let all = events("tools");
        let (first, rest) = all.split_at(3);
        first.iter().for_each(|e| hub.feed(e));
        let mut c = Client::connect(&sock);
        c.send(json!({"op": "hello", "v": [1]}));
        let mut replica = Replica::default();
        let snap = c.line();
        assert_eq!(snap["type"], "snapshot");
        replica.take(&snap).unwrap();
        rest.iter().for_each(|e| hub.feed(e));
        c.catch_up(&mut replica, seq(&hub));
        c.send(json!({"op": "snapshot"}));
        let mut fresh = Replica::default();
        fresh.take(&c.line()).unwrap();
        assert!(replica.same_as(&fresh));
        assert!(!fresh.state.blocks.is_empty());
    }

    #[test]
    fn reconnect_with_since_gets_only_the_deltas_after_it() {
        let (hub, sock) = start("since", RING);
        let all = events("plain");
        hub.feed(&all[0]);
        hub.feed(&all[1]);
        let mut c = Client::connect(&sock);
        c.send(json!({"op": "hello", "v": [1]}));
        let mut replica = Replica::default();
        replica.take(&c.line()).unwrap();
        let cursor = replica.cursor();
        drop(c);
        all[2..].iter().for_each(|e| hub.feed(e));
        assert!(seq(&hub) > replica.seq);
        let mut c = Client::connect(&sock);
        c.send(json!({"op": "hello", "v": [1], "since": cursor}));
        let first = c.line();
        assert_eq!(first["type"], "delta");
        assert_eq!(first["seq"], replica.seq + 1);
        replica.take(&first).unwrap();
        c.catch_up(&mut replica, seq(&hub));
        c.send(json!({"op": "snapshot"}));
        let mut fresh = Replica::default();
        fresh.take(&c.line()).unwrap();
        assert!(replica.same_as(&fresh));
    }

    #[test]
    fn gap_epoch_and_out_of_ring_get_a_snapshot() {
        let (hub, sock) = start("gap", 3);
        events("plain").iter().for_each(|e| hub.feed(e));
        let epoch = hub.inner.lock().unwrap().state.session.epoch.clone();
        let last = seq(&hub);
        assert!(last > 5);
        for since in [format!("{epoch}-{}", last + 10), "other-epoch-1".to_owned(), format!("{epoch}-1")] {
            let mut c = Client::connect(&sock);
            c.send(json!({"op": "hello", "v": [1], "since": since}));
            assert_eq!(c.line()["type"], "snapshot", "{since}");
        }
        let mut c = Client::connect(&sock);
        c.send(json!({"op": "hello", "v": [1], "since": format!("{epoch}-{last}")}));
        c.send(json!({"op": "get", "what": "turn", "id": "t1"}));
        assert_eq!(c.line()["type"], "turn");
    }

    #[test]
    fn a_restart_changes_the_epoch_and_resyncs_clients() {
        let (hub, sock) = start("restart", RING);
        events("plain").iter().for_each(|e| hub.feed(e));
        let mut c = Client::connect(&sock);
        c.send(json!({"op": "hello", "v": [1]}));
        let old = c.line()["epoch"].as_str().unwrap().to_owned();
        hub.feed(&json!({"type": "shim_restart"}));
        let snap = c.line();
        assert_eq!(snap["type"], "snapshot");
        assert_ne!(snap["epoch"].as_str().unwrap(), old);
        assert_eq!(snap["seq"], 0);
    }

    /// Tracker 325: before a delta carried its epoch, the first delta after the restart was applied to
    /// the old document without an error.
    #[test]
    fn a_client_that_takes_no_snapshot_refuses_the_deltas_of_a_new_epoch() {
        let (hub, sock) = start("no-snapshot", RING);
        let mut c = Client::connect(&sock);
        c.send(json!({"op": "hello", "v": [1]}));
        let mut replica = Replica::default();
        replica.take(&c.line()).unwrap();
        let deltas = ["delta.set", "delta.append", "delta.add", "delta.remove", "ack"];
        c.send(json!({"op": "hello", "v": [1], "kinds": deltas, "since": replica.cursor()}));
        c.send(json!({"op": "say", "id": "listed", "text": "x"}));
        assert_eq!(kind_name(&c.line()), "ack", "the new list is in place before the restart");
        hub.feed(&json!({"type": "shim_restart"}));
        hub.feed(&json!({"type": "shim_note", "text": "after the restart"}));
        c.send(json!({"op": "say", "id": "end", "text": "x"})); // its ack marks the end of what was sent
        let notice = c.line();
        assert_eq!((kind_name(&notice).as_str(), notice["kind"].as_str()), ("notice", Some("snapshot")));
        let delta = c.line();
        assert_eq!((kind_name(&delta).as_str(), delta["seq"].as_u64()), ("delta.add", Some(1)));
        assert_eq!(delta["seq"], replica.seq + 1, "the seq alone does not tell the two epochs apart");
        let before = replica.cursor();
        assert!(replica.take(&delta).unwrap_err().starts_with("epoch"), "refused: the client must resync");
        assert_eq!(replica.cursor(), before);
        assert_eq!(kind_name(&c.line()), "ack");
        assert_eq!(seq(&hub), 1);
    }

    #[test]
    fn a_client_that_never_reads_is_closed_not_stranded() {
        let (hub, sock) = start("slow", RING);
        let mut c = Client::connect(&sock);
        c.send(json!({"op": "hello", "v": [1]}));
        c.line();
        let text = "x".repeat(2048);
        for _ in 0..(QUEUE + 5000) {
            hub.feed(&json!({"type": "shim_note", "text": text}));
        }
        // The queue overflowed: the hub closes the connection, so reading ends instead of waiting.
        c.reader.get_ref().set_read_timeout(Some(Duration::from_secs(10))).unwrap();
        let mut line = String::new();
        loop {
            line.clear();
            match c.reader.read_line(&mut line) {
                Ok(0) => break,
                Ok(_) => {}
                Err(e) => panic!("still open: {e}"),
            }
        }
    }

    #[test]
    fn a_line_that_is_not_utf8_is_skipped_in_the_journal_and_on_the_socket() {
        let dir = scratch("utf8");
        let journal = dir.join("stream.jsonl");
        let mut bytes = Vec::new();
        for line in synthetic(1).iter().take(4) {
            bytes.extend_from_slice(line.as_bytes());
            bytes.push(b'\n');
        }
        bytes.extend_from_slice(b"{\"type\":\"user\",\"x\":\"\xff\xfe\"}\n");
        for line in synthetic(1).iter().skip(4) {
            bytes.extend_from_slice(line.as_bytes());
            bytes.push(b'\n');
        }
        fs::write(&journal, &bytes).unwrap();
        let whole = dir.join("whole.jsonl");
        fs::write(&whole, synthetic(1).join("\n") + "\n").unwrap();
        assert_eq!(doc(&Hub::restore("manager", &journal)), doc(&Hub::restore("manager", &whole)));
        let sock = dir.join("shim.sock");
        serve(Hub::restore("manager", &journal), &sock).unwrap();
        let mut c = Client::connect(&sock);
        c.out.write_all(b"\xff\xfe\n").unwrap();
        c.send(json!({"op": "hello", "v": [1]}));
        assert_eq!(c.line()["type"], "error");
        assert_eq!(c.line()["type"], "snapshot");
    }

    #[test]
    fn an_endless_request_line_is_skipped_and_the_client_goes_on() {
        let dir = scratch("longline");
        let sock = dir.join("shim.sock");
        serve(Hub::new("manager"), &sock).unwrap();
        let mut c = Client::connect(&sock);
        c.out.write_all(&vec![b'x'; REQUEST_LINE * 4]).unwrap();
        c.out.write_all(b"\n").unwrap();
        c.send(json!({"op": "hello", "v": [1]}));
        assert_eq!(c.line()["type"], "snapshot");
    }

    #[test]
    fn a_symlinked_journal_is_not_read() {
        let dir = scratch("journal-link");
        let real = dir.join("real.jsonl");
        fs::write(&real, synthetic(1).join("\n") + "\n").unwrap();
        std::os::unix::fs::symlink(&real, dir.join("stream.jsonl")).unwrap();
        assert!(Hub::restore("manager", &dir.join("stream.jsonl")).document()["turns"].as_array().unwrap().is_empty());
    }

    #[test]
    fn a_rotated_journal_is_read_before_the_current_one() {
        let dir = scratch("rotated");
        let journal = dir.join("stream.jsonl");
        let two = synthetic(2);
        fs::write(dir.join("stream.jsonl.1"), two[..two.len() / 2].join("\n") + "\n").unwrap();
        fs::write(&journal, two[two.len() / 2..].join("\n") + "\n").unwrap();
        let hub = Hub::restore("manager", &journal);
        assert_eq!(hub.inner.lock().unwrap().state.turns.len(), 2);
        let first = turn_from_journal(&journal, &Sought { id: "t1".into(), started: 12.0, held: (22.0, 2) });
        assert_eq!(first["turn"]["id"], "t1");
        assert_eq!(first["blocks"].as_array().unwrap().len(), 2);
        assert_eq!(first["blocks"][0]["i"], 0);
    }

    #[test]
    fn the_tail_reads_a_file_to_its_end_before_the_one_that_replaced_it() {
        let dir = scratch("tail");
        let journal = dir.join("stream.jsonl");
        fs::write(&journal, "old\n").unwrap();
        let mut tail = Tail::new(&journal);
        let append = |text: &str| fs::OpenOptions::new().append(true).open(&journal).unwrap().write_all(text.as_bytes()).unwrap();
        let mut got = Vec::new();
        append("a\nb");
        tail.read(|l| got.push(String::from_utf8_lossy(l).into_owned()));
        assert_eq!(got, ["old\n", "a\n"]);
        append("b\nc\n");
        fs::rename(&journal, dir.join("stream.jsonl.1")).unwrap();
        fs::write(&journal, "d\n").unwrap();
        tail.read(|l| got.push(String::from_utf8_lossy(l).into_owned()));
        assert_eq!(got, ["old\n", "a\n", "bb\n", "c\n", "d\n"]);
    }

    #[test]
    fn a_line_half_written_at_the_restore_is_taken_when_it_is_whole() {
        let dir = scratch("half");
        let journal = dir.join("stream.jsonl");
        let turns = synthetic(2);
        let (last, before) = turns.split_last().unwrap();
        fs::write(&journal, before.join("\n") + "\n" + &last[..9]).unwrap();
        let (_, mut tail) = Hub::restore_tail("manager", &journal);
        fs::OpenOptions::new().append(true).open(&journal).unwrap().write_all(format!("{}\n", &last[9..]).as_bytes()).unwrap();
        let mut got = Vec::new();
        tail.read(|l| got.push(String::from_utf8_lossy(l).into_owned()));
        assert_eq!(got, [format!("{last}\n")]);
    }

    #[test]
    fn a_panic_in_the_hub_does_not_take_the_feed_down() {
        let hub = Hub::new("manager");
        let held = Arc::clone(&hub);
        let _ = thread::spawn(move || {
            let _guard = held.inner.lock().unwrap();
            panic!("poison the lock");
        })
        .join();
        assert!(hub.inner.is_poisoned());
        hub.feed(&json!({"type": "shim_test_panic"})); // one bad event: skipped
        hub.feed(&json!({"type": "shim_note", "text": "still here"}));
        assert_eq!(hub.document()["blocks"].as_array().unwrap().len(), 1);
    }

    #[test]
    fn a_live_socket_is_not_stolen_and_a_stale_one_is_replaced() {
        let (_hub, sock) = start("live", RING);
        let second = Hub::new("manager");
        let err = serve(second, &sock).unwrap_err();
        assert_eq!(err.kind(), std::io::ErrorKind::AddrInUse);
        let mut c = Client::connect(&sock); // the first still answers
        c.send(json!({"op": "hello", "v": [1]}));
        assert_eq!(c.line()["type"], "snapshot");
        let stale = scratch("stale").join("shim.sock");
        drop(UnixListener::bind(&stale).unwrap()); // a dead broker's file
        serve(Hub::new("manager"), &stale).unwrap();
        assert_eq!(fs::metadata(&stale).unwrap().permissions().mode() & 0o777, 0o600);
        assert!(UnixStream::connect(&stale).is_ok());
        assert!(!stale.parent().unwrap().join(format!(".shim-{}", std::process::id())).exists());
    }

    #[test]
    fn a_client_that_stops_reading_is_dropped_by_the_write_timeout() {
        let (hub, sock) = start("stuck", RING);
        let mut c = Client::connect(&sock);
        c.send(json!({"op": "hello", "v": [1]}));
        c.line();
        let text = "x".repeat(60_000);
        for _ in 0..200 {
            hub.feed(&json!({"type": "shim_note", "text": text})); // far more than the socket holds, far fewer than the queue
        }
        thread::sleep(WRITE_TIMEOUT * 3); // not reading: the writer's timeout runs out meanwhile
        c.reader.get_ref().set_read_timeout(Some(Duration::from_secs(10))).unwrap();
        let mut line = String::new();
        loop {
            line.clear();
            match c.reader.read_line(&mut line) {
                Ok(0) => break,
                Ok(_) => {}
                Err(e) => panic!("still open: {e}"),
            }
        }
    }

    #[test]
    fn input_ops_and_a_missing_hello_are_refused() {
        let (hub, sock) = start("input", RING);
        let mut c = Client::connect(&sock);
        c.send(json!({"op": "say", "id": "a", "text": "hi"}));
        assert_eq!(c.line()["type"], "error");
        c.send(json!({"op": "hello", "v": [1]}));
        c.line();
        c.send(json!({"op": "say", "id": "a", "text": "hi"}));
        let ack = c.line();
        assert_eq!((ack["type"].as_str(), ack["ok"].as_bool(), ack["error"].as_str()), (Some("ack"), Some(false), Some("input disabled")));
        assert_eq!(ack["id"], "a");
        hub.enable_input();
        c.send(json!({"op": "say", "id": "b", "text": "hi"}));
        assert_eq!(c.line()["error"], "no session");
        let mut c = Client::connect(&sock);
        c.send(json!({"op": "hello", "v": [2]}));
        assert_eq!(c.line()["type"], "error");
    }

    /// Records what it was asked and answers like the broker: a say becomes a user block.
    struct Fake {
        hub: Mutex<Weak<Hub>>,
        calls: Mutex<Vec<String>>,
    }

    impl Actor for Fake {
        fn say(&self, text: &str, device: &str) -> Result<(), String> {
            self.calls.lock().unwrap().push(format!("say {text} {device}"));
            let hub = self.hub.lock().unwrap().upgrade().unwrap();
            hub.feed(&json!({"type": "shim_user", "text": text, "device": device}));
            Ok(())
        }

        fn interrupt(&self) -> Result<(), String> {
            self.calls.lock().unwrap().push("interrupt".into());
            Ok(())
        }

        fn background(&self) -> Result<(), String> {
            self.calls.lock().unwrap().push("background".into());
            Ok(())
        }

        fn stop(&self, task: &str) -> Result<(), String> {
            self.calls.lock().unwrap().push(format!("stop {task}"));
            Ok(())
        }

        fn rewind(&self, entry: &str) -> Result<(), String> {
            self.calls.lock().unwrap().push(format!("rewind {entry}"));
            Ok(())
        }

        fn answer(&self, permission: &str, decision: Decision, _device: &str) -> Result<(), String> {
            let allow = matches!(decision, Decision::Allow(_));
            self.calls.lock().unwrap().push(format!("answer {permission} {allow}"));
            let hub = self.hub.lock().unwrap().upgrade().unwrap();
            hub.feed(&json!({"type": "shim_permission", "id": permission, "state": if allow { "allowed" } else { "denied" }, "by": "x"}));
            Ok(())
        }
    }

    #[test]
    fn heard_reads_the_bus_box_makes_one_user_block_per_id_and_writes_no_input() {
        let bus = scratch("heard-bus");
        let box_ = bus.join("manager/user/neomoon-desktop");
        fs::create_dir_all(&box_).unwrap();
        fs::write(box_.join("1700000000-a"), "mid turn").unwrap();
        fs::write(box_.join("1700000000-v"), r#"{"meta":{"spoken":"sounds right"},"text":"right it \u003cdown\u003e"}"#).unwrap();
        fs::write(bus.join("manager/secret"), "forged").unwrap();
        // SAFETY: only this test sets the variable, and nothing else reads it while it runs.
        unsafe { std::env::set_var("NEOMOON_BUS_DIR", &bus) };
        let (hub, sock) = start("heard", RING); // input stays off, no actor
        let mut c = Client::connect(&sock);
        c.send(json!({"op": "hello", "v": [1]}));
        let mut replica = Replica::default();
        replica.take(&c.line()).unwrap();
        let sends = [
            json!({"op": "heard", "id": "1700000000-a", "device": "neomoon-desktop"}),
            json!({"op": "heard", "id": "1700000000-a", "device": "neomoon-desktop"}),
            json!({"op": "heard", "id": "1700000000-b", "device": "neomoon-desktop", "text": "forged"}), // no file
            json!({"op": "heard", "id": "../../secret", "device": "neomoon-desktop"}),
            json!({"op": "heard", "id": "1700000000-c", "device": "../x"}),
            json!({"op": "heard", "id": "1700000000-v", "device": "neomoon-desktop"}), // with attributes: its words alone
        ];
        for op in &sends {
            c.send(op.clone());
        }
        let mut acks = Vec::new();
        while acks.len() < sends.len() {
            let v = c.line();
            if v["type"] == "ack" {
                acks.push(v);
            } else {
                replica.take(&v).unwrap();
            }
        }
        assert_eq!(acks[0], json!({"type": "ack", "id": "1700000000-a", "ok": true}));
        assert_eq!(acks[0], acks[1]);
        assert!(acks[2..5].iter().all(|a| a["ok"] == false), "{acks:?}");
        assert!(replica.state.blocks.iter().any(|b| json!(b)["text"] == "right it <down>"), "{:?}", hub.document());
        let users = |r: &Replica| r.state.blocks.iter().filter(|b| json!(b).to_string().contains("mid turn")).count();
        assert_eq!(users(&replica), 1);
        assert!(!hub.document().to_string().contains("forged"));
        assert!(hub.document().to_string().contains("neomoon-desktop"));
    }

    #[test]
    fn input_ops_reach_the_actor_once_per_id_and_show_as_deltas() {
        let (hub, sock) = start("actor", RING);
        let fake = Arc::new(Fake { hub: Mutex::new(Arc::downgrade(&hub)), calls: Mutex::new(Vec::new()) });
        let weak: Weak<Fake> = Arc::downgrade(&fake);
        hub.set_actor(weak);
        hub.enable_input();
        let mut c = Client::connect(&sock);
        c.send(json!({"op": "hello", "v": [1]}));
        let mut replica = Replica::default();
        replica.take(&c.line()).unwrap();
        c.send(json!({"op": "say", "id": "a", "text": "hi", "device": "phone"}));
        c.send(json!({"op": "say", "id": "a", "text": "hi", "device": "phone"}));
        let mut acks = Vec::new();
        while acks.len() < 2 {
            let v = c.line();
            if v["type"] == "ack" {
                acks.push(v);
            } else {
                replica.take(&v).unwrap();
            }
        }
        assert_eq!(acks[0], json!({"type": "ack", "id": "a", "ok": true}));
        assert_eq!(acks[0], acks[1]);
        assert_eq!(fake.calls.lock().unwrap().as_slice(), ["say hi phone"]);
        assert!(replica.state.blocks.iter().any(|b| json!(b).to_string().contains("\"user\"") && json!(b).to_string().contains("hi")));
        c.send(json!({"op": "say", "id": "b", "text": ""}));
        c.send(json!({"op": "say", "text": "x"}));
        c.send(json!({"op": "approve", "id": "c", "permission": "nope"}));
        let errors: Vec<String> = (0..3).map(|_| c.line()["error"].as_str().unwrap().to_owned()).collect();
        assert_eq!(errors, ["text required", "id required", "unknown permission"]);
        // a permission: asked, approved once, then answered
        hub.feed(&json!({"type": "control_request", "request_id": "p1", "request": {"subtype": "can_use_tool", "tool_name": "Bash", "input": {"command": "ls"}}}));
        c.send(json!({"op": "approve", "id": "d", "permission": "p1"}));
        c.send(json!({"op": "deny", "id": "e", "permission": "p1"}));
        let acks: Vec<Value> = std::iter::from_fn(|| Some(c.line())).filter(|v| v["type"] == "ack").take(2).collect();
        assert_eq!(acks[0]["ok"], true);
        assert_eq!((acks[1]["ok"].as_bool(), acks[1]["error"].as_str()), (Some(false), Some("answered")));
        assert_eq!(fake.calls.lock().unwrap().last().unwrap(), "answer p1 true");
    }

    /// A hub on a journal in `dir` with a `Fake` actor and input on, as after a broker start.
    fn restarted(dir: &Path) -> (Arc<Hub>, Arc<Fake>) {
        let hub = Hub::restore("manager", &dir.join("stream.jsonl"));
        let fake = Arc::new(Fake { hub: Mutex::new(Arc::downgrade(&hub)), calls: Mutex::new(Vec::new()) });
        let weak: Weak<Fake> = Arc::downgrade(&fake);
        hub.set_actor(weak);
        hub.enable_input();
        (hub, fake)
    }

    #[test]
    fn the_read_mark_only_goes_forward_and_survives_a_restart() {
        let dir = scratch("read-mark");
        let reply = |m: &str| json!({"type": "assistant", "message": {"id": m, "content": [{"type": "text", "text": m}]}});
        let journal: String = ["m1", "m2", "m3"].iter().map(|m| format!("{}\n", reply(m))).collect();
        fs::write(dir.join("stream.jsonl"), journal).unwrap();
        let hub = Hub::restore("manager", &dir.join("stream.jsonl")); // no actor, input off
        let ids: Vec<String> = hub.lock().state.blocks.iter().map(|b| b.id.clone()).collect();
        assert_eq!(ids.len(), 3);
        let read = |hub: &Hub, block: &str| hub.input("read", &json!({"op": "read", "id": "r", "block": block}));
        let mark = |hub: &Hub| hub.lock().state.session.read.clone();
        assert_eq!(mark(&hub), "");
        assert_eq!(read(&hub, &ids[1])["ok"], true);
        assert_eq!(read(&hub, &ids[0])["ok"], true, "a client that is behind");
        assert_eq!(mark(&hub), ids[1]);
        assert_eq!(read(&hub, "gone")["error"], "unknown block");
        hub.feed(&json!({"type": "shim_user", "text": "hi", "device": "host"}));
        let said = hub.lock().state.blocks.last().unwrap().id.clone();
        assert_eq!(read(&hub, &said)["error"], "not a reply");
        let hub = Hub::restore("manager", &dir.join("stream.jsonl"));
        assert_eq!(mark(&hub), ids[1]);
        assert_eq!(read(&hub, &ids[2])["ok"], true);
        hub.feed(&json!({"type": "shim_restart"}));
        assert_eq!(mark(&hub), ids[2], "a restart of claude keeps it");
        hub.lock().state.session.read = "pruned".into();
        assert_eq!(read(&hub, &ids[0])["ok"], true);
        assert_eq!(mark(&hub), ids[0], "a mark no longer held is older");
    }

    #[test]
    fn a_verdict_survives_a_restart_and_the_op_acts_once() {
        let dir = scratch("acks-restart");
        let (hub, fake) = restarted(&dir);
        let first = hub.input("interrupt", &json!({"op": "interrupt", "id": "o1-1"}));
        let said = hub.input("say", &json!({"op": "say", "id": "o1-2", "text": "hi"}));
        let refused = hub.input("stop", &json!({"op": "stop", "id": "o1-3", "agent": "nope"}));
        assert_eq!(fake.calls.lock().unwrap().len(), 2);
        let (hub, fake) = restarted(&dir);
        assert_eq!(hub.input("interrupt", &json!({"op": "interrupt", "id": "o1-1", "replay": true})), first);
        assert_eq!(hub.input("say", &json!({"op": "say", "id": "o1-2", "text": "hi", "replay": true})), said);
        assert_eq!(hub.input("stop", &json!({"op": "stop", "id": "o1-3", "agent": "nope"})), refused);
        assert!(fake.calls.lock().unwrap().is_empty(), "nothing acted twice");
    }

    #[test]
    fn an_unseen_replayed_interrupt_is_refused_and_a_seen_one_gets_its_verdict() {
        let dir = scratch("acks-replay");
        let (hub, fake) = restarted(&dir);
        let late = "not taken: sent again after the link was lost";
        for (name, extra) in [("interrupt", json!({})), ("background", json!({})), ("stop", json!({"agent": "a"})), ("rewind", json!({"block": "b"}))] {
            let mut op = json!({"op": name, "id": format!("r-{name}"), "replay": true});
            op.as_object_mut().unwrap().extend(extra.as_object().unwrap().clone());
            let ack = hub.input(name, &op);
            assert_eq!((ack["ok"].as_bool(), ack["error"].as_str()), (Some(false), Some(late)), "{name}");
            assert_eq!(hub.input(name, &op), ack, "the refusal is the verdict of that id");
        }
        assert!(fake.calls.lock().unwrap().is_empty());
        // a say or a deny replayed with an unseen id is acted on as before; so is an op without the flag
        assert_eq!(hub.input("say", &json!({"op": "say", "id": "s1", "text": "hi", "replay": true}))["ok"], true);
        assert_eq!(hub.input("interrupt", &json!({"op": "interrupt", "id": "i1"}))["ok"], true);
        assert_eq!(fake.calls.lock().unwrap().as_slice(), ["say hi ", "interrupt"]);
        // seen: a replay gets the stored verdict and nothing runs again
        assert_eq!(hub.input("interrupt", &json!({"op": "interrupt", "id": "i1", "replay": true}))["ok"], true);
        assert_eq!(fake.calls.lock().unwrap().len(), 2);
    }

    #[test]
    fn the_kept_acks_are_bounded_in_memory_and_in_the_file() {
        let dir = scratch("acks-bound");
        let (hub, _fake) = restarted(&dir);
        for n in 0..ACKS * 2 + 10 {
            hub.input("interrupt", &json!({"op": "interrupt", "id": format!("x{n}")}));
        }
        let kept = |h: &Hub| h.lock().acks.len();
        assert_eq!(kept(&hub), ACKS);
        let lines = fs::read_to_string(dir.join("acks.jsonl")).unwrap().lines().count();
        assert!(lines <= ACKS * 2, "{lines}");
        let (hub, fake) = restarted(&dir);
        assert_eq!(kept(&hub), ACKS);
        let last = format!("x{}", ACKS * 2 + 9);
        hub.input("interrupt", &json!({"op": "interrupt", "id": last}));
        assert!(fake.calls.lock().unwrap().is_empty(), "the newest id is still known");
        hub.input("interrupt", &json!({"op": "interrupt", "id": "x0"}));
        assert_eq!(fake.calls.lock().unwrap().len(), 1, "the oldest was forgotten");
    }

    #[test]
    fn the_op_client_sends_one_op_and_reports_its_ack() {
        let (hub, sock) = start("opclient", RING);
        let fake = Arc::new(Fake { hub: Mutex::new(Arc::downgrade(&hub)), calls: Mutex::new(Vec::new()) });
        let weak: Weak<Fake> = Arc::downgrade(&fake);
        hub.set_actor(weak);
        let path = sock.to_string_lossy().into_owned();
        let args = |a: &[&str]| a.iter().map(|s| (*s).to_owned()).collect::<Vec<String>>();
        let code = |c: std::process::ExitCode| format!("{c:?}");
        let failed = code(op(&args(&[&path, "say", "hello"]))); // input is off: refused
        assert_eq!(failed, code(std::process::ExitCode::FAILURE));
        hub.enable_input();
        let ok = code(op(&args(&[&path, "say", "hello"])));
        assert_eq!(ok, code(std::process::ExitCode::SUCCESS));
        assert_eq!(fake.calls.lock().unwrap().as_slice(), ["say hello op-client"]);
    }

    #[test]
    fn background_is_an_input_op_like_interrupt() {
        let (hub, sock) = start("background", RING);
        let fake = Arc::new(Fake { hub: Mutex::new(Arc::downgrade(&hub)), calls: Mutex::new(Vec::new()) });
        let weak: Weak<Fake> = Arc::downgrade(&fake);
        hub.set_actor(weak);
        hub.enable_input();
        let mut c = Client::connect(&sock);
        c.send(json!({"op": "hello", "v": [1]}));
        c.line();
        c.send(json!({"op": "background", "id": "b0"}));
        while c.line()["type"] != "ack" {}
        assert_eq!(fake.calls.lock().unwrap().as_slice(), ["background"]);
    }

    #[test]
    fn stop_acts_once_on_a_running_agent_the_document_lists() {
        let (hub, sock) = start("stop", RING);
        let fake = Arc::new(Fake { hub: Mutex::new(Arc::downgrade(&hub)), calls: Mutex::new(Vec::new()) });
        let weak: Weak<Fake> = Arc::downgrade(&fake);
        hub.set_actor(weak);
        let mut c = Client::connect(&sock);
        c.send(json!({"op": "hello", "v": [1]}));
        c.line();
        c.send(json!({"op": "stop", "id": "s0", "agent": "toolu_1"}));
        assert_eq!(c.line()["error"], "input disabled");
        hub.enable_input();
        hub.feed(&json!({"type": "assistant", "message": {"id": "m1", "role": "assistant", "content": [
            {"type": "tool_use", "id": "toolu_1", "name": "Task", "input": {"subagent_type": "x"}}]}}));
        let ack = |c: &mut Client, op: Value| {
            c.send(op);
            loop {
                let v = c.line();
                if v["type"] == "ack" {
                    return v;
                }
            }
        };
        assert_eq!(ack(&mut c, json!({"op": "stop", "id": "s1"}))["error"], "agent required");
        assert_eq!(ack(&mut c, json!({"op": "stop", "id": "s2", "agent": "nope"}))["error"], "unknown agent");
        assert_eq!(ack(&mut c, json!({"op": "stop", "id": "s3", "agent": "toolu_1"}))["ok"], true);
        assert_eq!(ack(&mut c, json!({"op": "stop", "id": "s3", "agent": "toolu_1"}))["ok"], true);
        assert_eq!(fake.calls.lock().unwrap().as_slice(), ["stop toolu_1"]);
        hub.feed(&json!({"type": "user", "message": {"role": "user", "content": [
            {"type": "tool_result", "tool_use_id": "toolu_1", "content": "done"}]}}));
        assert_eq!(ack(&mut c, json!({"op": "stop", "id": "s4", "agent": "toolu_1"}))["error"], "not running");
        let tasks = |list: Value| json!({"type": "system", "subtype": "background_tasks_changed", "tasks": list});
        hub.feed(&tasks(json!([{"task_id": "b1", "task_type": "local_bash", "description": "Build it"}])));
        assert_eq!(ack(&mut c, json!({"op": "stop", "id": "s5", "agent": "b1"}))["ok"], true);
        assert_eq!(fake.calls.lock().unwrap().as_slice(), ["stop toolu_1", "stop b1"]);
        hub.feed(&tasks(json!([])));
        assert_eq!(ack(&mut c, json!({"op": "stop", "id": "s6", "agent": "b1"}))["error"], "not running");
    }

    #[test]
    fn rewind_takes_a_user_block_claude_has_named_and_hands_the_actor_its_entry() {
        let (hub, sock) = start("rewind", RING);
        let fake = Arc::new(Fake { hub: Mutex::new(Arc::downgrade(&hub)), calls: Mutex::new(Vec::new()) });
        let weak: Weak<Fake> = Arc::downgrade(&fake);
        hub.set_actor(weak);
        hub.feed(&json!({"type": "shim_user", "text": "one", "device": "host"}));
        hub.feed(&json!({"type": "shim_note", "text": "a note"}));
        hub.feed(&json!({"type": "shim_user", "text": "two", "device": "host"}));
        hub.feed(&json!({"type": "user", "isReplay": true, "uuid": "entry-1", "message": {"role": "user", "content": "one"}}));
        let mut c = Client::connect(&sock);
        c.send(json!({"op": "hello", "v": [1]}));
        c.line();
        let ack = |c: &mut Client, op: Value| {
            c.send(op);
            std::iter::from_fn(|| Some(c.line())).find(|v| v["type"] == "ack").unwrap()
        };
        assert_eq!(ack(&mut c, json!({"op": "rewind", "id": "r0", "block": "u0"}))["error"], "input disabled");
        hub.enable_input();
        assert_eq!(ack(&mut c, json!({"op": "rewind", "id": "r1"}))["error"], "block required");
        assert_eq!(ack(&mut c, json!({"op": "rewind", "id": "r2", "block": "u9"}))["error"], "unknown block");
        assert_eq!(ack(&mut c, json!({"op": "rewind", "id": "r3", "block": "n1"}))["error"], "not a user message");
        let unnamed = ack(&mut c, json!({"op": "rewind", "id": "r4", "block": "u2"}));
        assert_eq!(unnamed["error"], "no session entry for that message yet");
        assert_eq!(ack(&mut c, json!({"op": "rewind", "id": "r5", "block": "u0"}))["ok"], true);
        assert_eq!(ack(&mut c, json!({"op": "rewind", "id": "r5", "block": "u0"}))["ok"], true);
        assert_eq!(fake.calls.lock().unwrap().as_slice(), ["rewind entry-1"]);
    }

    #[test]
    fn a_rewind_request_is_the_entry_in_the_roles_file_and_a_strange_role_has_none() {
        let file = scratch("ask-rewind").join("rewind");
        ask_rewind(&file, "entry-1").unwrap();
        let asked: Value = serde_json::from_str(&fs::read_to_string(&file).unwrap()).unwrap();
        assert_eq!(asked, json!({"uuid": "entry-1"}));
        assert!(rewind_file("manager").unwrap().ends_with("claude/.services/manager/rewind"));
        for role in ["", "../x", "a/b", "Manager"] {
            assert_eq!(rewind_file(role), Err("no role".into()), "{role}");
        }
    }

    #[test]
    fn the_op_client_joins_the_words_of_a_say() {
        let (hub, sock) = start("opwords", RING);
        let fake = Arc::new(Fake { hub: Mutex::new(Arc::downgrade(&hub)), calls: Mutex::new(Vec::new()) });
        let weak: Weak<Fake> = Arc::downgrade(&fake);
        hub.set_actor(weak);
        hub.enable_input();
        let path = sock.to_string_lossy().into_owned();
        let words = ["say", "hello", "world"].map(str::to_owned);
        let args: Vec<String> = std::iter::once(path).chain(words).collect();
        op(&args);
        assert_eq!(fake.calls.lock().unwrap().as_slice(), ["say hello world op-client"]);
    }

    #[test]
    fn the_op_client_reports_an_error_frame_and_a_line_that_is_not_json() {
        let dir = std::env::temp_dir().join(format!("opfake-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        for (reply, want) in [(r#"{"type":"error","error":"hello first"}"#, "hello first"), ("nonsense", "not json")] {
            let sock = dir.join("s.sock");
            let _ = fs::remove_file(&sock);
            let listener = UnixListener::bind(&sock).unwrap();
            let server = std::thread::spawn(move || {
                let (stream, _) = listener.accept().unwrap();
                let mut out = stream.try_clone().unwrap();
                let mut reader = BufReader::new(stream);
                for _ in 0..2 {
                    reader.read_line(&mut String::new()).unwrap();
                }
                writeln!(out, "{reply}").unwrap();
            });
            let err = exchange(&sock, &json!({"op": "interrupt", "id": "x"})).unwrap_err();
            server.join().unwrap();
            assert!(err.contains(want), "{err}");
        }
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn old_turns_are_headers_in_the_snapshot() {
        let (hub, _) = start("window", RING);
        for n in 0..25 {
            hub.feed(&json!({"type": "shim_user", "text": format!("hi {n}"), "device": "d"}));
            hub.feed(&json!({"type": "result", "subtype": "success", "usage": {}}));
        }
        let inner = hub.inner.lock().unwrap();
        let snap: Value = serde_json::from_str(&inner.snapshot().text).unwrap();
        assert_eq!(snap["state"]["turns"].as_array().unwrap().len(), 25);
        assert_eq!(snap["blocks_base"], 5);
        assert_eq!(snap["state"]["blocks"].as_array().unwrap().len(), 20);
        // a client that asks for a window gets the blocks of its last turns, never more than 20 turns,
        // and every turn header; an op without one is the old snapshot
        let small: Value = serde_json::from_str(&inner.snapshot_window(window_of(&json!({"window": 6}))).text).unwrap();
        assert_eq!(small["state"]["turns"].as_array().unwrap().len(), 25);
        assert_eq!(small["blocks_base"], 19);
        assert_eq!(small["state"]["blocks"].as_array().unwrap().len(), 6);
        let big: Value = serde_json::from_str(&inner.snapshot_window(window_of(&json!({"window": 99}))).text).unwrap();
        assert_eq!(big["blocks_base"], 5);
        assert_eq!(window_of(&json!({"op": "hello"})), WINDOW);
    }

    #[test]
    fn old_turns_keep_their_ids_and_indices_when_the_journal_loses_its_oldest_file() {
        let dir = scratch("lost");
        let journal = dir.join("stream.jsonl");
        let hub = Hub::restore("manager", &journal);
        let lines = synthetic(300);
        let per = lines.len() / 300;
        journaled(&hub, &journal, &lines);
        // two rotations later the file with turns 1 to 100 is gone
        fs::write(dir.join("stream.jsonl.1"), lines[100 * per..200 * per].join("\n") + "\n").unwrap();
        fs::write(&journal, lines[200 * per..].join("\n") + "\n").unwrap();
        for n in [101, 200, 201, 240, 290] {
            let old = hub.turn(&format!("t{n}"));
            assert_eq!(old["turn"]["id"], format!("t{n}"));
            assert_eq!(old["turn"]["n"], n);
            assert_eq!(old["blocks"][0]["i"], 2 * (n - 1));
            assert_eq!(old["blocks"][1]["i"], 2 * n - 1);
            assert_eq!(old["blocks"][1]["block"]["turn"], format!("t{n}"));
            assert_eq!(old["blocks"][1]["block"]["id"], format!("m{n}:0"));
        }
        assert_eq!(hub.turn("t100")["error"], "no such turn");
    }

    /// Write each line to the journal, then feed the hub: the broker's order.
    fn journaled(hub: &Hub, journal: &Path, lines: &[String]) {
        let mut file = fs::OpenOptions::new().append(true).create(true).open(journal).unwrap();
        for line in lines {
            writeln!(file, "{line}").unwrap();
            hub.feed(&serde_json::from_str(line).unwrap());
        }
    }

    fn synthetic(turns: usize) -> Vec<String> {
        let plain = fs::read_to_string(PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/session/plain.jsonl")).unwrap();
        (1..=turns)
            .flat_map(|n| {
                let own = move |l: &str| l.replace("\"m1\"", &format!("\"m{n}\"")).replace("\"at\":", &format!("\"at\":{n}"));
                plain.lines().map(own).collect::<Vec<_>>()
            })
            .collect()
    }

    fn doc(hub: &Hub) -> (Value, Value) {
        let snap: Value = serde_json::from_str(&hub.inner.lock().unwrap().snapshot().text).unwrap();
        let mut state = snap["state"].clone();
        state["session"]["epoch"] = Value::Null;
        (state, snap["blocks_base"].clone())
    }

    #[test]
    fn a_restart_mid_turn_folds_the_journal_to_the_same_snapshot() {
        let journal = scratch("crash").join("stream.jsonl");
        let before = Hub::with_ring("manager", RING);
        journaled(&before, &journal, &synthetic(1)[..6]); // the open text block holds "Hello" so far
        let after = Hub::restore("manager", &journal);
        assert_eq!(doc(&before), doc(&after));
        let (state, _) = doc(&after);
        assert_eq!(state["blocks"].as_array().unwrap().last().unwrap()["text"], "Hello");
        assert_eq!(state["blocks"].as_array().unwrap().last().unwrap()["state"], "open");
        assert_ne!(before.inner.lock().unwrap().state.session.epoch, after.inner.lock().unwrap().state.session.epoch);
        assert!(after.take_restored());
        assert!(!after.take_restored());
        assert!(!Hub::restore("manager", &journal.with_extension("none")).take_restored());
    }

    #[test]
    fn a_long_stream_keeps_memory_bounded_and_old_turns_come_from_the_journal() {
        let dir = scratch("long");
        let (journal, sock) = (dir.join("stream.jsonl"), dir.join("shim.sock"));
        let hub = Hub::restore("manager", &journal);
        serve(Arc::clone(&hub), &sock).unwrap();
        journaled(&hub, &journal, &synthetic(300));
        {
            let inner = hub.inner.lock().unwrap();
            assert_eq!(inner.state.turns.len(), 300);
            assert!(inner.state.blocks.len() < WINDOW * 3 + SLACK, "{} blocks held", inner.state.blocks.len());
            assert!(inner.state.dropped > 500);
        }
        let mut c = Client::connect(&sock);
        c.send(json!({"op": "hello", "v": [1]}));
        let mut replica = Replica::default();
        replica.take(&c.line()).unwrap();
        c.send(json!({"op": "get", "what": "turn", "id": "t1"}));
        let old = c.line();
        assert_eq!(old["turn"]["id"], "t1");
        let blocks = old["blocks"].as_array().unwrap();
        assert_eq!(blocks.len(), 2);
        assert_eq!(blocks[0]["i"], 0);
        assert_eq!(blocks[1]["block"]["text"], "Hello");
        c.send(json!({"op": "get", "what": "turn", "id": "t300"}));
        let recent = c.line();
        assert_eq!(recent["blocks"].as_array().unwrap().len(), 2);
        assert_eq!(recent["blocks"][0]["i"], 598);
        assert_eq!(doc(&hub), doc(&Hub::restore("manager", &journal)));
    }

    #[test]
    fn old_turns_meet_the_snapshot_after_an_event_for_a_dropped_block() {
        let journal = scratch("late").join("stream.jsonl");
        let hub = Hub::restore("manager", &journal);
        // `late` names the blocks of the first turn again, at a time of its own
        let late: Vec<String> = synthetic(1).iter().map(|l| l.replace("\"at\":", "\"at\":9999")).collect();
        let lines = synthetic(200);
        let half = lines.len() / 2;
        journaled(&hub, &journal, &[&lines[..half], &late, &lines[half..]].concat());
        let (state, base) = doc(&hub);
        let mut below = base.as_u64().unwrap();
        let turns = state["turns"].as_array().unwrap();
        for turn in turns[..turns.len() - WINDOW].iter().rev() {
            let old = hub.turn(turn["id"].as_str().unwrap());
            for block in old["blocks"].as_array().unwrap().iter().rev() {
                below -= 1;
                assert_eq!(block["i"], below, "{}", turn["id"]);
            }
        }
        assert_eq!(below, 0);
    }

    fn tool_result(id: &str, content: Value, error: bool) -> String {
        json!({"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": id, "content": content, "is_error": error}]}}).to_string()
    }

    #[test]
    fn get_result_answers_the_whole_text_from_the_journal_without_a_hello() {
        let dir = scratch("result");
        let (journal, sock) = (dir.join("stream.jsonl"), dir.join("shim.sock"));
        let long = "x".repeat(5000) + "\nend";
        fs::write(dir.join("stream.jsonl.1"), tool_result("tu1", json!("old"), false) + "\n").unwrap();
        let hub = Hub::restore("manager", &journal);
        serve(Arc::clone(&hub), &sock).unwrap();
        journaled(&hub, &journal, &[
            tool_result("tu1", json!(long), true),
            tool_result("tu2", json!([{"type": "text", "text": "a"}, {"type": "image"}, {"type": "text", "text": "b"}]), false),
        ]);
        let cut = hub.document()["blocks"].as_array().unwrap().iter().find(|b| b["tool_use"] == "tu1").unwrap()["text"].clone();
        assert_eq!(cut.as_str().unwrap().chars().count(), 4000, "the document keeps its cut");
        let mut c = Client::connect(&sock);
        c.send(json!({"op": "get", "what": "result", "id": "tu1"}));
        let whole = c.line();
        assert_eq!((whole["type"].as_str(), whole["id"].as_str(), whole["ok"].as_bool()), (Some("result"), Some("tu1"), Some(false)));
        assert_eq!(whole["text"], long.as_str(), "the newest match, untruncated");
        assert!(whole.get("capped").is_none());
        c.send(json!({"op": "get", "what": "result", "id": "tu2"}));
        assert_eq!(c.line()["text"], "a\nb", "the text parts of a content array, as the document joins them");
        c.send(json!({"op": "get", "what": "result", "id": "tu9"}));
        assert_eq!(c.line(), json!({"type": "result", "id": "tu9", "error": "not in the journal"}));
        c.send(json!({"op": "get", "what": "turn", "id": "t1"}));
        assert_eq!(c.line()["type"], "turn", "`get turn` goes without a hello too");
        c.send(json!({"op": "snapshot"}));
        assert_eq!(c.line()["error"], "hello first", "the rest waits for a hello");
    }

    #[test]
    fn get_result_caps_a_huge_text_at_its_last_characters() {
        let dir = scratch("result-cap");
        let journal = dir.join("stream.jsonl");
        let huge = "a".repeat(RESULT_CAP) + "tail";
        fs::write(&journal, tool_result("tu1", json!(huge), false) + "\n").unwrap();
        let answer = result_from_journal(Some(&journal), "tu1");
        assert_eq!(answer["capped"], true);
        let text = answer["text"].as_str().unwrap();
        assert_eq!(text.chars().count(), RESULT_CAP);
        assert!(text.ends_with("tail"));
        assert_eq!(result_from_journal(None, "tu1")["error"], "not in the journal");
        assert_eq!(result_from_journal(Some(&journal), "")["error"], "not in the journal");
    }

    #[test]
    fn broker_lines_in_the_journal_restore_the_same_blocks_and_ids() {
        let dir = scratch("shimlines");
        let journal = dir.join("stream.jsonl");
        let permission = fs::read_to_string(PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/session/permission.jsonl")).unwrap();
        let mut lines: Vec<String> = permission.lines().map(String::from).collect();
        lines.push(json!({"type": "shim_note", "text": "hello note", "at": 11}).to_string());
        lines.push(json!({"type": "shim_restart", "at": 12}).to_string());
        lines.push(json!({"type": "shim_user", "text": "again", "device": "", "at": 13}).to_string());
        lines.extend(synthetic(1).into_iter().skip(2)); // a second turn: assistant text, open at the cut
        let live = Hub::restore("manager", &journal);
        journaled(&live, &journal, &lines[..lines.len() - 3]);
        let ids = |hub: &Hub| -> Vec<String> { hub.inner.lock().unwrap().state.blocks.iter().map(|b| b.id.clone()).collect() };
        let back = Hub::restore("manager", &journal);
        assert_eq!(doc(&live), doc(&back));
        assert_eq!(ids(&live), ids(&back));
        let kinds: Vec<String> = ids(&back).iter().filter(|i| i.starts_with('u') || i.starts_with('n')).cloned().collect();
        assert!(kinds.len() >= 3, "{kinds:?}");
        assert!(back.take_restored());
    }

    fn fifo_actor(name: &str) -> (FifoActor, PathBuf) {
        use std::os::unix::ffi::OsStrExt;
        let dir = scratch(name);
        let fifo = dir.join("in");
        let c = std::ffi::CString::new(fifo.as_os_str().as_bytes()).unwrap();
        assert_eq!(unsafe { libc::mkfifo(c.as_ptr(), 0o600) }, 0);
        fs::create_dir_all(dir.join("approve/requests")).unwrap();
        fs::create_dir_all(dir.join("approve/answers")).unwrap();
        (FifoActor { fifo, journal: dir.join("stream.jsonl"), approve: dir.join("approve") }, dir)
    }

    #[test]
    fn follow_writes_a_stop_to_the_fifo_but_no_words() {
        let (actor, _dir) = fifo_actor("fifostop");
        let reader = fs::OpenOptions::new().read(true).write(true).open(&actor.fifo).unwrap();
        // the answer that sends the editor to the bus
        assert_eq!(actor.say("hi", "laptop"), Err("input disabled".into()));
        assert!(actor.rewind("entry-1").is_err());
        actor.stop("task9").unwrap();
        let mut lines = BufReader::new(reader).lines();
        let stop: Value = serde_json::from_str(&lines.next().unwrap().unwrap()).unwrap();
        assert_eq!(stop["request"], json!({"subtype": "stop_task", "task_id": "task9"}));
        assert!(stop["request_id"].as_str().is_some_and(|i| !i.is_empty()));
    }

    #[test]
    fn follow_answers_a_permission_through_its_card() {
        let (actor, dir) = fifo_actor("fifoanswer");
        let lines = [
            json!({"type": "control_request", "request_id": "r1", "request": {"subtype": "can_use_tool", "tool_name": "Bash", "input": {}}}),
            json!({"type": "control_request", "request_id": "r2", "request": {"subtype": "can_use_tool", "tool_name": "Edit", "input": {}}}),
            json!({"type": "broker", "subtype": "asked", "id": "card-edit", "tool": "Edit"}),
            json!({"type": "broker", "subtype": "asked", "id": "card-bash", "tool": "Bash"}),
        ];
        fs::write(&actor.journal, lines.iter().map(|l| format!("{l}\n")).collect::<String>()).unwrap();
        assert_eq!(card_of(&actor.journal, "r1").as_deref(), Some("card-bash"));
        assert_eq!(card_of(&actor.journal, "r2").as_deref(), Some("card-edit"));
        assert_eq!(actor.answer("nope", Decision::Deny(None), "d"), Err("unknown permission".into()));
        assert_eq!(actor.answer("r1", Decision::Deny(None), "d"), Err("answered".into())); // no card open
        fs::write(dir.join("approve/requests/card-bash.json"), "{}").unwrap();
        assert!(actor.answer("r1", Decision::Allow(None), "d").is_err_and(|e| e.contains("terminal")));
        actor.answer("r1", Decision::Deny(Some("no".into())), "d").unwrap();
        let written: Value = serde_json::from_str(&fs::read_to_string(dir.join("approve/answers/card-bash")).unwrap()).unwrap();
        assert_eq!(written, json!({"behavior": "deny", "message": "no"}));
        assert_eq!(actor.answer("r1", Decision::Deny(None), "d"), Err("answered".into()));
    }
}
