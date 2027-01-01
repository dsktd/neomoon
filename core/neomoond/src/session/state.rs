//! The session document (v1) and the pure fold from Claude Code's stream-json into deltas
//! (design/session-shim/DESIGN.md). No I/O: `fold_in_place` reads a state and one event and returns the
//! deltas; `apply` makes a delta true. `apply` over `fold_in_place`'s output reproduces the folded state, so a
//! client holding a snapshot and the deltas after it ends where the owner is.
//!
//! Besides Claude Code's own lines, `fold` takes `{"type":"shim_read","block"}` (the hub's, which has checked it and
//! keeps it beside the journal, not in it) and six lines the broker writes itself:
//! `{"type":"shim_user","text","device","heard"?,"resend"?}` (heard: taken in by a hook, never queued; resend: the
//! broker sent it after a trouble), `{"type":"shim_permission","id","state","by"}`, `{"type":"shim_restart","epoch"}`,
//! `{"type":"shim_note","text"}`, `{"type":"shim_effort","effort","agent"?}` (`effort.rs`) and `{"type":"shim_trouble","kind"}` (why there is no HTTP answer). Any line may carry `"at"`
//! (epoch seconds), the only clock the fold has.

use std::collections::HashMap;
use std::collections::VecDeque;

use serde::Deserialize;
use serde::Serialize;
use serde_json::Map;
use serde_json::Value;
use serde_json::json;

use super::text::{fifo_user, fifo_users, tail};
use super::trouble::Kind as TroubleKind;
use super::trouble::Trouble;
use crate::task::ItemId;

pub const VERSION: u32 = 1;

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Mode {
    #[default]
    Headless,
    Terminal,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum RunState {
    #[default]
    Idle,
    Running,
    Waiting,
    Ended,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Session {
    pub v: u32,
    pub id: String,
    pub role: String,
    pub backend: String,
    pub mode: Mode,
    pub model: String,
    /// How hard it thinks (`low` to `max`); empty until its session file has said.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub effort: String,
    pub cwd: String,
    pub state: RunState,
    pub started: f64,
    pub epoch: String,
    /// When the compaction now running began; 0 when none does.
    #[serde(default, skip_serializing_if = "is_zero")]
    pub compacting: f64,
    /// What keeps the session from the API, until the API answers again.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub trouble: Option<Trouble>,
    /// The id of the newest reply the user has read, on any screen; empty before the first.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub read: String,
}

fn is_zero(n: &f64) -> bool {
    *n == 0.0
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum TurnState {
    Running,
    Done,
    Interrupted,
    Failed,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Turn {
    pub id: String,
    pub n: u64,
    pub state: TurnState,
    pub started: f64,
    pub ended: Option<f64>,
    pub usage: Option<Value>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum BlockState {
    Open,
    Closed,
}

/// What a block is. `text_fallback` on the block lets a client draw a type it does not know.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum Kind {
    Text {
        text: String,
        #[serde(default, skip_serializing_if = "is_zero")]
        started: f64,
    },
    Thinking {
        text: String,
        #[serde(default, skip_serializing_if = "is_zero")]
        started: f64,
    },
    ToolUse {
        #[serde(default)]
        use_id: String,
        tool: String,
        input: Value,
        started: f64,
    },
    /// `size`: the characters claude got, when `text` is only their end.
    ToolResult {
        tool_use: String,
        ok: bool,
        text: String,
        truncated: bool,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        size: Option<usize>,
    },
    /// `queued`: the user said it while a turn ran and claude has not taken it in yet.
    User {
        text: String,
        device: String,
        #[serde(default, skip_serializing_if = "std::ops::Not::not")]
        queued: bool,
        #[serde(default, skip_serializing_if = "is_zero")]
        started: f64,
    },
    Note { text: String },
    /// What another agent said to this one (`from`: its role, or `host:<name>`). Never the user.
    Peer {
        from: String,
        text: String,
        #[serde(default, skip_serializing_if = "is_zero")]
        started: f64,
    },
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Block {
    pub id: String,
    pub turn: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
    #[serde(flatten)]
    pub kind: Kind,
    pub state: BlockState,
    pub text_fallback: String,
}

/// Today's live.json: the reply being written.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Stream {
    pub message: String,
    pub block: String,
    pub tool: String,
    pub at: f64,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum PermissionState {
    Asked,
    Allowed,
    Denied,
    Expired,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Permission {
    pub id: String,
    pub block: String,
    pub tool: String,
    pub input: Value,
    pub state: PermissionState,
    pub by: String,
    pub at: f64,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Todo {
    pub id: String,
    pub text: String,
    pub state: String,
    pub first_seen: f64,
    /// Claude's `task_type`: `local_bash`, `local_agent`.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub kind: String,
    /// The task id of the agent that started it; empty for the session's own.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub agent: String,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Agent {
    pub id: String,
    pub parent_block: String,
    #[serde(rename = "type")]
    pub kind: String,
    pub state: String,
    pub task_id: String,
    /// The model its own replies name; empty before the first.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub model: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub effort: String,
    /// The tokens it used, as its task events count them; none before the first.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tokens: Option<u64>,
    /// The tracker item its call names, by [`item_of`].
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub item: Option<ItemId>,
}

/// The tracker item an agent's call names: `#<id>` opening its description, else a `task: <id>` line of
/// its brief (as `neomoon-task` and `session_agents.py` read them).
fn item_of(input: &Value) -> Option<ItemId> {
    let opening = str_at(input, "description").trim_start().strip_prefix('#').and_then(|rest| {
        rest[..rest.find(|c: char| !c.is_ascii_alphanumeric() && c != '-').unwrap_or(rest.len())].parse().ok()
    });
    opening.or_else(|| {
        str_at(input, "prompt").lines().find_map(|line| {
            let n = line.trim().strip_prefix("task:")?.trim_start();
            n.strip_prefix('#').unwrap_or(n).parse().ok()
        })
    })
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Usage {
    /// The prompt of the last reply; 0 before the first and from a compaction to the next one.
    pub context_tokens: u64,
    /// The most the model takes, once a turn has ended and said so.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub context_window: Option<u64>,
    /// When the context was last compacted.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub compacted: Option<f64>,
    pub cost_usd: f64,
    pub rate_limits: Map<String, Value>,
    pub at: f64,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct State {
    pub session: Session,
    pub turns: Vec<Turn>,
    pub blocks: Vec<Block>,
    pub stream: Stream,
    pub permissions: Vec<Permission>,
    pub todos: Vec<Todo>,
    pub agents: Vec<Agent>,
    pub usage: Usage,
    /// Blocks the owner has pruned off the front: block ids and delta paths count from the start of
    /// the journal, not of the memory. Not part of the document.
    #[serde(skip)]
    pub dropped: usize,
    /// Content items each assistant message has delivered so far: Claude Code sends one line per
    /// block, so the next line's items continue the stream index. Not part of the document.
    #[serde(skip)]
    pub delivered: Delivered,
    /// The JSON of the tool call being written, as far as it came. Not part of the document.
    #[serde(skip)]
    pub draft: Draft,
    /// The session file's entry of each user block (`Entries`), for the `rewind` op. Not part of
    /// the document.
    #[serde(skip)]
    pub entries: Entries,
}

/// A scratch map that never makes two documents differ.
#[derive(Clone, Debug, Default)]
pub struct Delivered(HashMap<String, usize>);

impl PartialEq for Delivered {
    fn eq(&self, _: &Self) -> bool {
        true
    }
}

/// The start of a tool call's input, for `draft_fields`. Like `Delivered`, it never makes two
/// documents differ.
#[derive(Clone, Debug, Default)]
pub struct Draft(String);

impl PartialEq for Draft {
    fn eq(&self, _: &Self) -> bool {
        true
    }
}

/// How much of a call is read while it is written: it says what the call is about, not all of it.
const DRAFT: usize = 600;

/// The inputs that say what a call is about.
const DRAFT_KEYS: [&str; 8] = ["file_path", "path", "command", "description", "pattern", "query", "url", "to"];

/// Those of `DRAFT_KEYS` in `text`, an object's JSON cut off anywhere, the last one as far as it
/// came; None where the cut leaves nothing that reads (inside a key, say).
fn draft_fields(text: &str) -> Option<Map<String, Value>> {
    let (mut closers, mut quoted, mut escaped) = (Vec::new(), false, false);
    for c in text.chars() {
        match c {
            _ if escaped => escaped = false,
            '\\' if quoted => escaped = true,
            '"' => quoted = !quoted,
            _ if quoted => {}
            '{' => closers.push('}'),
            '[' => closers.push(']'),
            '}' | ']' => {
                closers.pop();
            }
            _ => {}
        }
    }
    let mut whole = if escaped { text[..text.len() - 1].to_owned() } else { text.to_owned() };
    if quoted {
        whole.push('"');
    }
    whole.extend(closers.iter().rev());
    let fields: Map<String, Value> = serde_json::from_str(&whole).ok()?;
    Some(fields.into_iter().filter(|(k, v)| DRAFT_KEYS.contains(&k.as_str()) && v.is_string()).collect())
}

/// The most user blocks whose session entry is kept.
const ENTRIES: usize = 1024;

/// The uuid of the session file's entry for a user block, by block id, oldest first: claude names
/// it when it replays the message (`--replay-user-messages`). Like `Delivered`, it never makes two
/// documents differ.
#[derive(Clone, Debug, Default)]
pub struct Entries(VecDeque<(String, String)>);

impl PartialEq for Entries {
    fn eq(&self, _: &Self) -> bool {
        true
    }
}

impl Entries {
    /// The entry of the block `id`, when claude has named it.
    pub fn of(
        &self,
        id: &str,
    ) -> Option<&str> {
        self.0.iter().find(|(block, _)| block == id).map(|(_, uuid)| uuid.as_str())
    }

    fn keep(
        &mut self,
        id: String,
        uuid: String,
    ) {
        self.0.push_back((id, uuid));
        while self.0.len() > ENTRIES {
            self.0.pop_front();
        }
    }
}

impl State {
    pub fn new(
        role: &str,
        backend: &str,
        mode: Mode,
        epoch: &str,
    ) -> State {
        State {
            session: Session {
                v: VERSION,
                role: role.into(),
                backend: backend.into(),
                mode,
                epoch: epoch.into(),
                ..Session::default()
            },
            ..State::default()
        }
    }

    /// A reader refuses a document it cannot read: a higher `v`.
    pub fn parse(text: &str) -> Result<State, String> {
        let value: Value = serde_json::from_str(text).map_err(|e| e.to_string())?;
        let v = value.pointer("/session/v").and_then(Value::as_u64).unwrap_or(0);
        if v > u64::from(VERSION) {
            return Err(format!("session state v{v} is newer than v{VERSION}"));
        }
        serde_json::from_value(value).map_err(|e| e.to_string())
    }
}

/// `set` replaces (or creates an object key), `append` adds text to a string, `add` pushes onto
/// an array, `remove` deletes an array element or object key. `path` is a JSON pointer.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Op {
    Set,
    Append,
    Add,
    Remove,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Delta {
    pub op: Op,
    pub path: String,
    #[serde(default)]
    pub value: Value,
}

/// Make one delta true. A delta that does not fit the document is an error and changes nothing.
pub fn apply(
    state: &mut State,
    delta: &Delta,
) -> Result<(), String> {
    let path = delta.path.strip_prefix('/').ok_or("path must start with /")?;
    let segs: Vec<&str> = path.split('/').collect();
    let (head, rest) = (segs[0], &segs[1..]);
    match head {
        "session" => through(&mut state.session, delta, rest),
        "stream" => through(&mut state.stream, delta, rest),
        "usage" => through(&mut state.usage, delta, rest),
        "turns" => list(&mut state.turns, delta, rest),
        "blocks" => {
            if let (Op::Append, [i, "text"], Value::String(more)) = (delta.op, rest, &delta.value) {
                let at = index(i, state.blocks.len())?;
                return match &mut state.blocks[at].kind {
                    Kind::Text { text, .. } | Kind::Thinking { text, .. } => {
                        text.push_str(more);
                        Ok(())
                    }
                    _ => Err(format!("{} is not a string", delta.path)),
                };
            }
            list(&mut state.blocks, delta, rest)
        }
        "permissions" => list(&mut state.permissions, delta, rest),
        "todos" => list(&mut state.todos, delta, rest),
        "agents" => list(&mut state.agents, delta, rest),
        _ => Err(format!("no {}", delta.path)),
    }
}

/// A delta below one list: add, replace or remove an element, or change inside one.
fn list<T: Serialize + serde::de::DeserializeOwned>(
    items: &mut Vec<T>,
    delta: &Delta,
    rest: &[&str],
) -> Result<(), String> {
    let from = |v: &Value| serde_json::from_value::<T>(v.clone()).map_err(|e| e.to_string());
    match (delta.op, rest) {
        (Op::Add, []) => items.push(from(&delta.value)?),
        (Op::Set, [i]) => {
            let at = index(i, items.len())?;
            items[at] = from(&delta.value)?;
        }
        (Op::Remove, [i]) => {
            let at = index(i, items.len())?;
            items.remove(at);
        }
        (_, [i, deeper @ ..]) if !deeper.is_empty() => {
            let at = index(i, items.len())?;
            through(&mut items[at], delta, deeper)?;
        }
        _ => return Err(format!("{:?} does not fit {}", delta.op, delta.path)),
    }
    Ok(())
}

/// A delta inside one small part of the document, applied on its JSON and read back.
fn through<T: Serialize + serde::de::DeserializeOwned>(
    part: &mut T,
    delta: &Delta,
    rest: &[&str],
) -> Result<(), String> {
    let mut doc = serde_json::to_value(&*part).map_err(|e| e.to_string())?;
    if rest.is_empty() {
        if delta.op != Op::Set {
            return Err(format!("{:?} does not fit {}", delta.op, delta.path));
        }
        doc = delta.value.clone();
    } else {
        edit(&mut doc, delta, &format!("/{}", rest.join("/")))?;
    }
    *part = serde_json::from_value(doc).map_err(|e| e.to_string())?;
    Ok(())
}

fn unescape(key: &str) -> String {
    key.replace("~1", "/").replace("~0", "~")
}

fn edit(
    doc: &mut Value,
    delta: &Delta,
    pointer: &str,
) -> Result<(), String> {
    if delta.op == Op::Add {
        match doc.pointer_mut(pointer) {
            Some(Value::Array(a)) => a.push(delta.value.clone()),
            _ => return Err(format!("{} is not an array", delta.path)),
        }
        return Ok(());
    }
    let (parent, last) = pointer.rsplit_once('/').ok_or("path must start with /")?;
    let node = doc.pointer_mut(parent).ok_or_else(|| format!("no {parent}"))?;
    match (delta.op, node) {
        (Op::Set, Value::Object(o)) => {
            o.insert(unescape(last), delta.value.clone());
        }
        (Op::Set, Value::Array(a)) => {
            let at = index(last, a.len())?;
            a[at] = delta.value.clone();
        }
        (Op::Append, Value::Object(o)) => match (o.get_mut(&unescape(last)), &delta.value) {
            (Some(Value::String(s)), Value::String(more)) => s.push_str(more),
            _ => return Err(format!("{} is not a string", delta.path)),
        },
        (Op::Remove, Value::Array(a)) => {
            let at = index(last, a.len())?;
            a.remove(at);
        }
        (Op::Remove, Value::Object(o)) => {
            o.remove(&unescape(last));
        }
        _ => return Err(format!("{:?} does not fit {}", delta.op, delta.path)),
    }
    Ok(())
}

fn index(
    text: &str,
    len: usize,
) -> Result<usize, String> {
    text.parse::<usize>()
        .ok()
        .filter(|i| *i < len)
        .ok_or_else(|| format!("no index {text}"))
}

struct Fold<'a> {
    state: &'a mut State,
    out: Vec<Delta>,
    at: f64,
}

pub(super) fn text_of(content: &Value) -> String {
    match content {
        Value::String(s) => s.clone(),
        Value::Array(items) => items
            .iter()
            .filter_map(|i| i.get("text").and_then(Value::as_str))
            .collect::<Vec<_>>()
            .join("\n"),
        _ => String::new(),
    }
}

/// The most of one tool input (a string in it, or the partial JSON while it streams) the document
/// holds. The full text stays in the journal.
pub const INPUT_CAP: usize = 64 * 1024;

/// `input` with every string past `INPUT_CAP` bytes cut there and marked.
fn cap_input(input: Value) -> Value {
    match input {
        Value::String(s) if s.len() > INPUT_CAP => {
            let mut end = INPUT_CAP;
            while !s.is_char_boundary(end) {
                end -= 1;
            }
            Value::String(format!("{}… [truncated: {} bytes, the rest is in the journal]", &s[..end], s.len()))
        }
        Value::Array(items) => Value::Array(items.into_iter().map(cap_input).collect()),
        Value::Object(map) => Value::Object(map.into_iter().map(|(k, v)| (k, cap_input(v))).collect()),
        other => other,
    }
}

fn str_at<'a>(
    v: &'a Value,
    k: &str,
) -> &'a str {
    v.get(k).and_then(Value::as_str).unwrap_or("")
}

fn fallback(kind: &Kind) -> String {
    match kind {
        Kind::Text { text, .. } | Kind::Note { text } | Kind::User { text, .. } => text.clone(),
        Kind::Thinking { text, .. } => format!("(thinking) {text}"),
        // a client that draws this for a type it does not know still says who spoke
        Kind::Peer { from, text, .. } => format!("from {from}: {text}"),
        Kind::ToolUse { tool, input, .. } => {
            let arg = input
                .as_object()
                .and_then(|o| o.values().find_map(Value::as_str))
                .unwrap_or("");
            format!("[{tool}] {}", tail(arg, 120))
        }
        Kind::ToolResult { ok, text, .. } => {
            format!("{} {}", if *ok { "ok" } else { "error" }, tail(text, 200))
        }
    }
}

impl Fold<'_> {
    fn emit(
        &mut self,
        op: Op,
        path: String,
        value: Value,
    ) {
        let delta = Delta { op, path, value };
        if apply(self.state, &delta).is_ok() {
            self.out.push(delta);
        }
    }

    fn set(
        &mut self,
        path: &str,
        value: impl Into<Value>,
    ) {
        self.emit(Op::Set, path.into(), value.into());
    }

    fn running_turn(&self) -> Option<usize> {
        self.state.turns.iter().rposition(|t| t.state == TurnState::Running)
    }

    fn turn(&mut self) -> String {
        if let Some(i) = self.running_turn() {
            return self.state.turns[i].id.clone();
        }
        let n = self.state.turns.len() as u64 + 1;
        let turn = Turn {
            id: format!("t{n}"),
            n,
            state: TurnState::Running,
            started: self.at,
            ended: None,
            usage: None,
        };
        let id = turn.id.clone();
        self.emit(Op::Add, "/turns".into(), json!(turn));
        self.set("/session/state", "running");
        id
    }

    fn end_turn(
        &mut self,
        state: &str,
    ) {
        for i in 0..self.state.blocks.len() {
            if self.state.blocks[i].state == BlockState::Open {
                self.set(&format!("/blocks/{i}/state"), "closed");
                let fb = fallback(&self.state.blocks[i].kind);
                self.set(&format!("/blocks/{i}/text_fallback"), fb);
            }
            if matches!(self.state.blocks[i].kind, Kind::User { queued: true, .. }) {
                self.set(&format!("/blocks/{i}/queued"), false);
            }
        }
        if let Some(i) = self.running_turn() {
            self.set(&format!("/turns/{i}/state"), state);
            self.set(&format!("/turns/{i}/ended"), self.at);
        }
        for i in 0..self.state.permissions.len() {
            if self.state.permissions[i].state == PermissionState::Asked {
                self.set(&format!("/permissions/{i}/state"), "expired");
                self.set(&format!("/permissions/{i}/at"), self.at);
            }
        }
        self.set("/stream", json!(Stream::default()));
        self.compacting(false);
        self.set("/session/state", "idle");
    }

    fn block_index(
        &self,
        id: &str,
    ) -> Option<usize> {
        self.state.blocks.iter().position(|b| b.id == id)
    }

    /// Add the block, or replace the one with that id (the assistant line closes what the stream opened).
    fn put(
        &mut self,
        id: String,
        agent: Option<String>,
        kind: Kind,
        state: BlockState,
    ) {
        let turn = self.turn();
        let block = Block { text_fallback: fallback(&kind), id: id.clone(), turn, agent, kind, state };
        match self.block_index(&id) {
            Some(i) => self.set(&format!("/blocks/{i}"), json!(block)),
            None => self.emit(Op::Add, "/blocks".into(), json!(block)),
        }
    }

    fn content_kind(
        &self,
        item: &Value,
    ) -> Option<Kind> {
        Some(match str_at(item, "type") {
            "text" => Kind::Text { text: str_at(item, "text").into(), started: self.at },
            "thinking" => Kind::Thinking { text: str_at(item, "thinking").into(), started: self.at },
            "tool_use" => Kind::ToolUse {
                use_id: str_at(item, "id").into(),
                tool: str_at(item, "name").into(),
                input: cap_input(item.get("input").cloned().unwrap_or_default()),
                started: self.at,
            },
            _ => return None,
        })
    }

    /// `more` of the input of the call at `i` came: what it is about shows before all of it is written.
    fn drafted(
        &mut self,
        i: usize,
        more: &str,
    ) {
        if more.is_empty() || self.state.draft.0.len() >= DRAFT {
            return;
        }
        self.state.draft.0.push_str(more);
        let Some(fields) = draft_fields(&self.state.draft.0) else { return };
        let Kind::ToolUse { input, .. } = &self.state.blocks[i].kind else { return };
        let fields = Value::Object(fields);
        if *input != fields {
            self.set(&format!("/blocks/{i}/input"), fields);
        }
    }

    fn stream_event(
        &mut self,
        inner: &Value,
    ) {
        let message = self.state.stream.message.clone();
        let id = |i: &Value| format!("{message}:{}", i.get("index").and_then(Value::as_u64).unwrap_or(0));
        match str_at(inner, "type") {
            "message_start" => {
                self.turn();
                self.clear_trouble();
                let mid = inner.pointer("/message/id").and_then(Value::as_str).unwrap_or("");
                let stream = Stream { message: mid.into(), at: self.at, ..Stream::default() };
                self.set("/stream", json!(stream));
            }
            "content_block_start" => {
                let block = inner.get("content_block").cloned().unwrap_or_default();
                if let Some(kind) = self.content_kind(&block) {
                    let tool = match &kind {
                        Kind::ToolUse { tool, .. } => tool.clone(),
                        _ => String::new(),
                    };
                    self.put(id(inner), None, kind, BlockState::Open);
                    self.state.draft.0.clear();
                    self.set("/stream/block", id(inner));
                    self.set("/stream/tool", tool);
                }
            }
            "content_block_delta" => {
                let Some(i) = self.block_index(&id(inner)) else { return };
                let delta = inner.get("delta").cloned().unwrap_or_default();
                let more = ["text", "thinking"].iter().map(|k| str_at(&delta, k)).find(|t| !t.is_empty());
                if let Some(more) = more {
                    self.emit(Op::Append, format!("/blocks/{i}/text"), json!(more));
                }
                self.drafted(i, str_at(&delta, "partial_json"));
            }
            "content_block_stop" => {
                if let Some(i) = self.block_index(&id(inner)) {
                    self.set(&format!("/blocks/{i}/state"), "closed");
                    let fb = fallback(&self.state.blocks[i].kind);
                    self.set(&format!("/blocks/{i}/text_fallback"), fb);
                }
            }
            _ => {}
        }
    }

    fn assistant(
        &mut self,
        event: &Value,
        agent: Option<String>,
    ) {
        let message = event.get("message").cloned().unwrap_or_default();
        let mid = str_at(&message, "id").to_owned();
        let items = message.get("content").and_then(Value::as_array).cloned().unwrap_or_default();
        let first = self.state.delivered.0.get(&mid).copied().unwrap_or(0);
        if self.state.delivered.0.len() > 256 {
            self.state.delivered.0.clear();
        }
        self.state.delivered.0.insert(mid.clone(), first + items.len());
        for (n, item) in items.iter().enumerate() {
            let Some(mut kind) = self.content_kind(item) else { continue };
            let id = format!("{mid}:{}", first + n);
            // the closing line keeps the start the stream gave the block
            if let (Kind::Text { started, .. } | Kind::ToolUse { started, .. } | Kind::Thinking { started, .. }, Some(i)) =
                (&mut kind, self.block_index(&id))
            {
                if let Kind::Text { started: first, .. }
                | Kind::ToolUse { started: first, .. }
                | Kind::Thinking { started: first, .. } =
                    &self.state.blocks[i].kind
                {
                    *started = *first;
                }
            }
            if let Kind::ToolUse { tool, input, .. } = &kind {
                let use_id = str_at(item, "id").to_owned();
                let known = self.state.agents.iter().any(|a| a.id == use_id);
                if matches!(tool.as_str(), "Task" | "Agent") && !known {
                    let agent = Agent {
                        id: use_id,
                        parent_block: id.clone(),
                        kind: str_at(input, "subagent_type").into(),
                        state: "running".into(),
                        task_id: String::new(),
                        model: String::new(),
                        effort: String::new(),
                        tokens: None,
                        item: item_of(input),
                    };
                    self.emit(Op::Add, "/agents".into(), json!(agent));
                }
            }
            self.put(id, agent.clone(), kind, BlockState::Closed);
        }
        // an agent's reply names the model that runs it, whatever its call asked for
        let model = str_at(&message, "model");
        if let Some(i) = agent.as_ref().and_then(|id| self.state.agents.iter().position(|a| &a.id == id)) {
            if model.starts_with("claude-") && self.state.agents[i].model != model {
                self.set(&format!("/agents/{i}/model"), model);
            }
        }
        if let (None, Some(u)) = (&agent, message.get("usage")) {
            let n = |k: &str| u.get(k).and_then(Value::as_u64).unwrap_or(0);
            let tokens = n("input_tokens") + n("cache_read_input_tokens") + n("cache_creation_input_tokens");
            self.set("/usage/context_tokens", tokens);
            self.set("/usage/at", self.at);
        }
    }

    fn user(
        &mut self,
        event: &Value,
        agent: Option<String>,
    ) {
        if agent.is_none() {
            self.replayed(event);
        }
        let items = event.pointer("/message/content").and_then(Value::as_array).cloned().unwrap_or_default();
        for item in items.iter().filter(|i| str_at(i, "type") == "tool_result") {
            let text = text_of(item.get("content").unwrap_or(&Value::Null));
            let size = text.chars().count();
            let truncated = size > 4000;
            let use_id = str_at(item, "tool_use_id").to_owned();
            let ok = !item.get("is_error").and_then(Value::as_bool).unwrap_or(false);
            let kind = Kind::ToolResult { tool_use: use_id.clone(), ok, text: tail(&text, 4000), truncated, size: truncated.then_some(size) };
            self.put(format!("r:{use_id}"), agent.clone(), kind, BlockState::Closed);
            if let Some(i) = self.state.agents.iter().position(|a| a.id == use_id) {
                // a background agent's result only says it launched: its task id (the result's
                // `agentId`) names it, and its task notification ends it
                let launched = ["tool_use_result", "toolUseResult"]
                    .iter()
                    .filter_map(|k| event.get(*k))
                    .find(|r| str_at(r, "status") == "async_launched" && !str_at(r, "agentId").is_empty());
                match launched {
                    Some(r) => self.set(&format!("/agents/{i}/task_id"), str_at(r, "agentId")),
                    None => self.set(&format!("/agents/{i}/state"), if ok { "done" } else { "failed" }),
                }
            }
        }
    }

    /// A message the user sent by channel (source `cal` or `user`, or a plugin's
    /// `plugin:<name>:cal|user`) reaches claude without the shim, so no user block exists for
    /// it: make one from claude's own event, with its entry.
    /// The same entry never makes a second block.
    fn from_channel(
        &mut self,
        event: &Value,
    ) -> bool {
        let uuid = str_at(event, "uuid");
        let channel = event.pointer("/origin/kind").and_then(Value::as_str) == Some("channel");
        let messages = fifo_users(event);
        let raw = text_of(event.pointer("/message/content").unwrap_or(&Value::Null));
        let tag = raw.trim_start().strip_prefix("<channel source=\"").unwrap_or("");
        let source = tag.split('"').next().unwrap_or("");
        let from_user = matches!(source.rsplit(':').next(), Some("cal" | "user"));
        if uuid.is_empty() || !channel || !from_user || messages[0].0 == raw {
            return false;
        }
        if !self.state.entries.0.iter().any(|(_, u)| u == uuid) {
            for (text, device) in messages {
                if self.adopt(&[&text, &raw], uuid) {
                    continue;
                }
                let id = format!("u{}", self.state.dropped + self.state.blocks.len());
                let kind = Kind::User { text, device, queued: false, started: self.at };
                self.put(id.clone(), None, kind, BlockState::Closed);
                self.state.entries.keep(id, uuid.to_owned());
            }
        }
        true
    }

    /// claude's replay of a message names its entry in the session file (`uuid`): keep it for the
    /// oldest user block with the same words that has none yet. A replay with an `origin` (a
    /// channel, a task notification) or marked synthetic is not something the user said here.
    fn replayed(
        &mut self,
        event: &Value,
    ) {
        let uuid = str_at(event, "uuid");
        // another agent's words are never the user's, even the same ones
        if let Some(peer) = event.get("peer") {
            // claude may replay a message again: one block for each
            let id = format!("p:{uuid}");
            if self.block_index(&id).is_none() {
                let kind = Kind::Peer { from: str_at(peer, "from").into(), text: str_at(peer, "text").into(), started: self.at };
                self.put(id, None, kind, BlockState::Closed);
            }
            return;
        }
        if self.from_channel(event) {
            return;
        }
        let flag = |k: &str| event.get(k).and_then(Value::as_bool).unwrap_or(false);
        let foreign = event.get("origin").is_some_and(|o| !o.is_null());
        if uuid.is_empty() || !flag("isReplay") || flag("isSynthetic") || foreign {
            return;
        }
        let said = text_of(event.pointer("/message/content").unwrap_or(&Value::Null));
        let (inner, _) = fifo_user(event); // a line of the FIFO shows without its channel tag
        self.adopt(&[&said, &inner], uuid);
    }

    /// Give the entry `uuid` to the oldest user block whose words are one of `words` and that has
    /// none yet. A queued one is taken in now: it moves to this point of the timeline.
    fn adopt(
        &mut self,
        words: &[&str],
        uuid: &str,
    ) -> bool {
        let entries = &self.state.entries;
        let block = self.state.blocks.iter().find(|b| match &b.kind {
            Kind::User { text, .. } => !text.is_empty() && words.iter().any(|w| w.trim() == text.trim()) && entries.of(&b.id).is_none(),
            _ => false,
        });
        let Some(id) = block.map(|b| b.id.clone()) else { return false };
        if let Some(i) = self.block_index(&id).filter(|&i| matches!(self.state.blocks[i].kind, Kind::User { queued: true, .. })) {
            let mut moved = self.state.blocks[i].clone();
            if let Kind::User { queued, .. } = &mut moved.kind {
                *queued = false;
            }
            self.emit(Op::Remove, format!("/blocks/{i}"), Value::Null);
            self.emit(Op::Add, "/blocks".into(), json!(moved));
        }
        self.state.entries.keep(id, uuid.to_owned());
        true
    }

    fn event(
        &mut self,
        event: &Value,
    ) {
        let agent = Some(str_at(event, "parent_tool_use_id"))
            .filter(|s| !s.is_empty())
            .map(String::from);
        match str_at(event, "type") {
            "system" => match str_at(event, "subtype") {
                "init" => {
                    self.set("/session/id", str_at(event, "session_id"));
                    self.set("/session/model", str_at(event, "model"));
                    self.set("/session/cwd", str_at(event, "cwd"));
                    self.set("/session/started", self.at);
                    // it comes at each start of work, after the message that opened the turn too
                    if self.running_turn().is_none() {
                        self.set("/session/state", "idle");
                    }
                }
                "compact_boundary" => {
                    self.compacting(false);
                    self.set("/usage/context_tokens", 0);
                    self.set("/usage/compacted", self.at);
                    self.note("Context compacted");
                }
                "status" => {
                    // claude repeats `compacting` while it runs and ends it with another status
                    self.compacting(str_at(event, "status") == "compacting");
                    // it asks the API: the turn runs from here, its first byte may take minutes
                    if str_at(event, "status") == "requesting" {
                        self.turn();
                    }
                }
                "background_tasks_changed" => self.tasks(event),
                "task_progress" | "task_notification" => {
                    let tokens = event.pointer("/usage/total_tokens").and_then(Value::as_u64);
                    let i = self.state.agents.iter().position(|a| a.id == str_at(event, "tool_use_id"));
                    if let (Some(n), Some(i)) = (tokens, i) {
                        self.set(&format!("/agents/{i}/tokens"), n);
                    }
                }
                "api_retry" if agent.is_none() => self.trouble(event, false),
                _ => {}
            },
            "stream_event" if agent.is_none() => {
                self.stream_event(&event.get("event").cloned().unwrap_or_default());
            }
            "assistant" => self.assistant(event, agent),
            "user" => self.user(event, agent),
            "result" if agent.is_none() => self.result(event),
            "rate_limit_event" => {
                if let Some(Value::Object(w)) = event.pointer("/rate_limit_info/unifiedWindows") {
                    for (k, v) in w {
                        let key = k.replace('~', "~0").replace('/', "~1");
                        self.set(&format!("/usage/rate_limits/{key}"), v.clone());
                    }
                }
            }
            "control_request" if event.pointer("/request/subtype").and_then(Value::as_str) == Some("can_use_tool") => {
                let request = event.get("request").cloned().unwrap_or_default();
                let permission = Permission {
                    id: str_at(event, "request_id").into(),
                    block: str_at(&request, "tool_use_id").into(),
                    tool: str_at(&request, "tool_name").into(),
                    input: cap_input(request.get("input").cloned().unwrap_or_default()),
                    state: PermissionState::Asked,
                    by: String::new(),
                    at: self.at,
                };
                self.emit(Op::Add, "/permissions".into(), json!(permission));
                self.set("/session/state", "waiting");
            }
            "control_cancel_request" => self.answer(str_at(event, "request_id"), "expired", ""),
            "shim_permission" => self.answer(str_at(event, "id"), str_at(event, "state"), str_at(event, "by")),
            "shim_user" => {
                // a message heard by a hook is in claude's context already: never queued
                let queued = self.running_turn().is_some() && event.get("heard").is_none();
                let kind = Kind::User { text: str_at(event, "text").into(), device: str_at(event, "device").into(), queued, started: self.at };
                let id = format!("u{}", self.state.dropped + self.state.blocks.len());
                self.put(id, None, kind, BlockState::Closed);
                if let Some(t) = self.state.session.trouble.as_ref().filter(|_| event.get("resend").is_some()) {
                    self.set("/session/trouble/sends", t.sends + 1);
                }
            }
            "shim_trouble" => {
                let kind = event.get("kind").cloned().unwrap_or_default();
                if self.state.session.trouble.as_ref().is_some_and(|t| t.status.is_none()) {
                    self.set("/session/trouble/kind", kind);
                }
            }
            "shim_read" => self.set("/session/read", str_at(event, "block")),
            "shim_note" => self.note(str_at(event, "text")),
            "shim_effort" => match str_at(event, "agent") {
                "" => self.set("/session/effort", str_at(event, "effort")),
                id => {
                    if let Some(i) = self.state.agents.iter().position(|a| a.id == id) {
                        self.set(&format!("/agents/{i}/effort"), str_at(event, "effort"));
                    }
                }
            },
            "shim_restart" => {
                self.end_turn("interrupted");
                self.end_background();
                self.compacting(false);
                self.clear_trouble();
                self.set("/session/epoch", str_at(event, "epoch"));
                self.note("Session restarted");
            }
            _ => {}
        }
    }

    /// Agents and commands end with the claude that ran them, and no event says so.
    fn end_background(&mut self) {
        for i in 0..self.state.agents.len() {
            if self.state.agents[i].state == "running" {
                self.set(&format!("/agents/{i}/state"), "failed");
            }
        }
        for i in 0..self.state.todos.len() {
            if matches!(self.state.todos[i].state.as_str(), "running" | "") {
                self.set(&format!("/todos/{i}/state"), "killed");
            }
        }
    }

    fn compacting(
        &mut self,
        on: bool,
    ) {
        if on != (self.state.session.compacting > 0.0) {
            self.set("/session/compacting", if on { self.at } else { 0.0 });
        }
    }

    /// A failed attempt to reach the API: claude tries again (`api_retry`), or it gave the turn up.
    /// The trouble keeps its start until it is cleared, so a turn after it that fails too is the same one.
    fn trouble(
        &mut self,
        event: &Value,
        ended: bool,
    ) {
        let n = |k: &str| event.get(k).and_then(Value::as_u64);
        let old = self.state.session.trouble.clone();
        let status = n(if ended { "api_error_status" } else { "error_status" }).and_then(|s| u16::try_from(s).ok());
        let kind = match (status, &old) {
            (Some(status), _) => TroubleKind::of_status(status),
            // what the broker found out holds for the next attempt too
            (None, Some(t)) if t.status.is_none() => t.kind,
            _ => TroubleKind::Other,
        };
        let old = old.unwrap_or(Trouble { since: self.at, ..Trouble::default() });
        let trouble = Trouble {
            kind,
            status,
            attempt: n("attempt").unwrap_or(old.attempt),
            max: n("max_retries").unwrap_or(old.max),
            next: (!ended).then(|| self.at + n("retry_delay_ms").unwrap_or(0) as f64 / 1000.0),
            ended: ended.then_some(self.at),
            ..old
        };
        self.set("/session/trouble", json!(trouble));
    }

    fn clear_trouble(&mut self) {
        if self.state.session.trouble.is_some() {
            self.emit(Op::Remove, "/session/trouble".into(), Value::Null);
        }
    }

    fn note(
        &mut self,
        text: &str,
    ) {
        let id = format!("n{}", self.state.dropped + self.state.blocks.len());
        self.put(id, None, Kind::Note { text: text.into() }, BlockState::Closed);
    }

    fn answer(
        &mut self,
        id: &str,
        state: &str,
        by: &str,
    ) {
        let asked = |p: &Permission| p.id == id && p.state == PermissionState::Asked;
        let Some(i) = self.state.permissions.iter().position(asked) else {
            return;
        };
        self.set(&format!("/permissions/{i}/state"), state);
        self.set(&format!("/permissions/{i}/by"), by);
        self.set(&format!("/permissions/{i}/at"), self.at);
        if !self.state.permissions.iter().any(|p| p.state == PermissionState::Asked) {
            self.set("/session/state", "running");
        }
    }

    fn result(
        &mut self,
        event: &Value,
    ) {
        let end = match (str_at(event, "subtype"), event.get("is_error").and_then(Value::as_bool)) {
            ("error_during_execution", _) => "interrupted",
            (_, Some(true)) => "failed",
            _ => "done",
        };
        if let Some(i) = self.running_turn() {
            self.set(&format!("/turns/{i}/usage"), event.get("usage").cloned().unwrap_or_default());
        }
        if let Some(cost) = event.get("total_cost_usd").and_then(Value::as_f64) {
            self.set("/usage/cost_usd", cost);
        }
        if let Some(window) = context_window(event, &self.state.session.model) {
            self.set("/usage/context_window", window);
        }
        self.set("/usage/at", self.at);
        if str_at(event, "terminal_reason") == "api_error" {
            self.trouble(event, true);
        } else {
            self.clear_trouble(); // an answer, or an interrupt: nothing tries again
        }
        self.end_turn(end);
    }

    fn tasks(
        &mut self,
        event: &Value,
    ) {
        // The event lists the background tasks running now, Claude Code sends no status: a task
        // without one runs, and a task that has left the list has ended.
        let tasks: Vec<(String, &str, &str, &Value)> = event
            .get("tasks")
            .and_then(Value::as_array)
            .into_iter()
            .flatten()
            .map(|task| {
                let id = match task.get("task_id") {
                    Some(Value::String(s)) => s.clone(),
                    Some(other) => other.to_string(),
                    None => String::new(),
                };
                let text = ["description", "summary", "command"]
                    .iter()
                    .map(|k| str_at(task, k))
                    .find(|t| !t.is_empty())
                    .unwrap_or("");
                let state = match str_at(task, "status") {
                    "" => "running",
                    s => s,
                };
                (id, text, state, task)
            })
            .collect();
        let ended: Vec<String> = self
            .state
            .todos
            .iter()
            .filter(|t| t.state == "running" || t.state.is_empty())
            .filter(|t| !tasks.iter().any(|(id, ..)| *id == t.id))
            .map(|t| t.id.clone())
            .collect();
        let all = tasks.into_iter().chain(ended.into_iter().map(|id| (id, "", "completed", &Value::Null)));
        for (id, text, state, task) in all {
            if let Some(i) = self.state.agents.iter().position(|a| a.task_id == id && a.state == "running") {
                match state {
                    "completed" => self.set(&format!("/agents/{i}/state"), "done"),
                    "failed" | "killed" | "stopped" => self.set(&format!("/agents/{i}/state"), "failed"),
                    _ => {}
                }
            }
            match self.state.todos.iter().position(|t| t.id == id) {
                Some(i) => self.set(&format!("/todos/{i}/state"), state),
                None => {
                    let (kind, agent) = (str_at(task, "task_type").into(), str_at(task, "parent_task_id").into());
                    let todo = Todo { id, text: text.into(), state: state.into(), first_seen: self.at, kind, agent };
                    self.emit(Op::Add, "/todos".into(), json!(todo));
                }
            }
        }
    }
}

/// The context window of the session's `model` in a `result`, which lists the models of its agents too: the
/// largest when the model goes by another name there.
pub fn context_window(
    result: &Value,
    model: &str,
) -> Option<u64> {
    let models = result.get("modelUsage")?.as_object()?;
    let window = |m: &Value| m.get("contextWindow").and_then(Value::as_u64);
    models.get(model).and_then(window).or_else(|| models.values().filter_map(window).max())
}

/// The deltas one stream line makes to `state`, which is left with them already applied. The state
/// also keeps what an assistant message has delivered so far (`State::delivered`), so the same line
/// folded twice is not the same: always fold into the one state.
pub fn fold_in_place(
    state: &mut State,
    event: &Value,
) -> Vec<Delta> {
    let at = event.get("at").and_then(Value::as_f64).unwrap_or(0.0);
    let mut fold = Fold { state, out: Vec::new(), at };
    fold.event(event);
    fold.out
}

/// The JSON Schema of the document, for the gateway, Elisp and native clients. Written by hand
/// (schemars is not a dependency, and no cached copy exists); a test checks it names every field.
/// `protocol` is the schema of the socket itself: its version and every kind of line an owner can
/// send (`caps.rs`), which a client's `hello` answers with the kinds it handles.
pub fn schema() -> Value {
    let object = |props: Value| json!({"type": "object", "properties": props});
    let s = json!({"type": "string"});
    let n = json!({"type": "number"});
    let list = |item: &str| json!({"type": "array", "items": {"$ref": format!("#/$defs/{item}")}});
    let kinds = ["text", "thinking", "tool_use", "tool_result", "user", "note", "peer"];
    json!({
        "$schema": "https://json-schema.org/draft/2020-12/schema",
        "title": "session state v1",
        "protocol": super::caps::protocol(),
        "type": "object",
        "required": ["session", "turns", "blocks", "stream", "permissions", "todos", "agents", "usage"],
        "properties": {
            "session": {"$ref": "#/$defs/session"},
            "turns": list("turn"),
            "blocks": list("block"),
            "stream": {"$ref": "#/$defs/stream"},
            "permissions": list("permission"),
            "todos": list("todo"),
            "agents": list("agent"),
            "usage": {"$ref": "#/$defs/usage"},
        },
        "$defs": {
            "session": object(json!({"v": {"const": VERSION}, "id": s, "role": s, "backend": s,
                "mode": {"enum": ["headless", "terminal"]}, "model": s, "effort": s, "cwd": s,
                "state": {"enum": ["idle", "running", "waiting", "ended"]}, "started": n, "epoch": s,
                "compacting": n, "read": s,
                "trouble": object(json!({"kind": {"enum": ["dns", "route", "api", "limit", "auth", "other"]},
                    "status": {"type": "integer"}, "since": n, "attempt": {"type": "integer"}, "max": {"type": "integer"},
                    "next": n, "ended": n, "sends": {"type": "integer"}}))})),
            "turn": object(json!({"id": s, "n": {"type": "integer"},
                "state": {"enum": ["running", "done", "interrupted", "failed"]},
                "started": n, "ended": {"type": ["number", "null"]}, "usage": {}})),
            "block": {"type": "object", "required": ["id", "turn", "type", "state", "text_fallback"],
                "properties": {"id": s, "turn": s, "agent": s, "type": {"enum": kinds},
                "state": {"enum": ["open", "closed"]}, "text_fallback": s,
                "text": s, "tool": s, "input": {}, "started": n, "use_id": s, "tool_use": s,
                "ok": {"type": "boolean"}, "truncated": {"type": "boolean"}, "size": {"type": "integer"}, "device": s,
                "from": s}},
            "stream": object(json!({"message": s, "block": s, "tool": s, "at": n})),
            "permission": object(json!({"id": s, "block": s, "tool": s, "input": {},
                "state": {"enum": ["asked", "allowed", "denied", "expired"]}, "by": s, "at": n})),
            "todo": object(json!({"id": s, "text": s, "state": s, "first_seen": n, "kind": s, "agent": s})),
            "agent": object(json!({"id": s, "parent_block": s, "type": s, "state": s, "task_id": s, "model": s, "effort": s, "tokens": {"type": "integer"}, "item": {"type": ["integer", "string"]}})),
            "usage": object(json!({"context_tokens": {"type": "integer"}, "context_window": {"type": "integer"}, "compacted": n, "cost_usd": n,
                "rate_limits": {"type": "object"}, "at": n})),
        },
    })
}

/// Golden tests: each recorded stream in tests/fixtures/session folds to its stored state, and a
/// snapshot taken at any cut plus the deltas after it equals the end. `GOLDEN_UPDATE=1` rewrites
/// the stored states.
#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::PathBuf;

    use super::PermissionState as P;
    use super::TurnState as T;
    use super::*;

    fn dir() -> PathBuf {
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/session")
    }

    fn run(name: &str) -> (Vec<State>, Vec<Vec<Delta>>) {
        let text = fs::read_to_string(dir().join(format!("{name}.jsonl"))).unwrap();
        let mut state = State::new("manager", "claude", Mode::Headless, "e1");
        let (mut states, mut deltas) = (vec![state.clone()], Vec::new());
        for line in text.lines() {
            let event: Value = serde_json::from_str(line).unwrap();
            let out = fold_in_place(&mut state, &event);
            states.push(state.clone());
            deltas.push(out);
        }
        (states, deltas)
    }

    #[test]
    fn a_thinking_block_keeps_the_time_it_started() {
        let mut state = State::new("manager", "claude", Mode::Headless, "e1");
        for line in [
            json!({"type": "stream_event", "event": {"type": "message_start", "message": {"id": "m1"}}, "at": 10.0}),
            json!({"type": "stream_event", "event": {"type": "content_block_start", "index": 0,
                "content_block": {"type": "thinking", "thinking": ""}}, "at": 11.0}),
            json!({"type": "assistant", "message": {"id": "m1",
                "content": [{"type": "thinking", "thinking": "hm"}]}, "at": 40.0}),
        ] {
            fold_in_place(&mut state, &line);
        }
        assert_eq!(state.blocks.len(), 1);
        assert!(matches!(&state.blocks[0].kind, Kind::Thinking { started, .. } if *started == 11.0));
    }

    #[test]
    fn each_message_of_a_turn_keeps_the_time_it_started() {
        let started = || {
            let mut state = State::new("manager", "claude", Mode::Headless, "e1");
            for line in [
                json!({"type": "shim_user", "text": "go", "device": "desktop", "at": 9.0}),
                json!({"type": "stream_event", "event": {"type": "message_start", "message": {"id": "m1"}}, "at": 10.0}),
                json!({"type": "stream_event", "event": {"type": "content_block_start", "index": 0,
                    "content_block": {"type": "text", "text": ""}}, "at": 11.0}),
                json!({"type": "shim_user", "text": "wait", "device": "desktop", "at": 12.0}),
                json!({"type": "assistant", "message": {"id": "m1", "content": [{"type": "text", "text": "one"}]}, "at": 40.0}),
                json!({"type": "user", "isReplay": true, "uuid": "e1", "message": {"role": "user", "content": "wait"}, "at": 41.0}),
                json!({"type": "user", "isReplay": true, "uuid": "p1", "peer": {"from": "mechanic", "text": "hi"},
                    "message": {"role": "user", "content": "hi"}, "at": 42.0}),
                json!({"type": "assistant", "message": {"id": "m2", "content": [{"type": "text", "text": "two"}]}, "at": 50.0}),
            ] {
                fold_in_place(&mut state, &line);
            }
            assert_eq!(state.turns.len(), 1);
            state.blocks.iter().map(|b| (json!(b)["text"].clone(), json!(b)["started"].clone())).collect::<Vec<_>>()
        };
        let want = [("go", 9.0), ("one", 11.0), ("wait", 12.0), ("hi", 42.0), ("two", 50.0)];
        assert_eq!(started(), want.map(|(text, at)| (json!(text), json!(at))));
        assert_eq!(started(), started());
    }

    #[test]
    fn a_call_says_what_it_is_about_while_it_is_written() {
        let mut state = State::new("manager", "claude", Mode::Headless, "e1");
        let stream = |event: Value| json!({"type": "stream_event", "event": event, "at": 1.0});
        fold_in_place(&mut state, &stream(json!({"type": "message_start", "message": {"id": "m1"}})));
        let mut write = |n: u64, tool: &str, parts: &[&str]| {
            let mut seen = Vec::new();
            fold_in_place(&mut state, &stream(json!({"type": "content_block_start", "index": n,
                "content_block": {"type": "tool_use", "id": format!("t{n}"), "name": tool, "input": {}}})));
            for part in parts {
                let mut old = state.clone();
                let out = fold_in_place(&mut state, &stream(json!({"type": "content_block_delta", "index": n,
                    "delta": {"type": "input_json_delta", "partial_json": part}})));
                out.iter().for_each(|d| apply(&mut old, d).unwrap());
                assert_eq!(old, state, "a client that follows has the same");
                let Kind::ToolUse { input, .. } = &state.blocks[n as usize].kind else { panic!("not a tool") };
                seen.push((input.clone(), out.len()));
            }
            seen
        };
        let edit = write(0, "Edit", &["", "{\"file_", "path\": \"/a/b", ".el\"", ", \"old_string\": \"x", "y\\"]);
        let path = |p: &str| json!({"file_path": p});
        assert_eq!(edit[1].0, json!({}), "a cut inside a key reads as nothing");
        assert_eq!(edit[2], (path("/a/b"), 1));
        assert_eq!(edit[3], (path("/a/b.el"), 1));
        assert_eq!(edit[4], (path("/a/b.el"), 0), "the text itself is not sent");
        assert_eq!(edit[5], (path("/a/b.el"), 0));
        let bash = write(1, "Bash", &["{\"command\": \"echo \\", "\"hi {\\\"\"", ", \"description\": \"Say", "\"}"]);
        assert_eq!(bash[0].0, json!({"command": "echo "}));
        assert_eq!(bash[1].0, json!({"command": "echo \"hi {\""}));
        assert_eq!(bash[3].0, json!({"command": "echo \"hi {\"", "description": "Say"}));
        let long = write(2, "Bash", &["{\"command\": \"", &"x".repeat(700), "more"]);
        assert_eq!(long[2].1, 0, "a long one is not followed to its end");
    }

    /// A new state and a feed that folds one line and gives the trouble after it.
    fn troubled() -> impl FnMut(Value) -> Option<Trouble> {
        let mut state = State::new("manager", "claude", Mode::Headless, "e1");
        move |line| {
            fold_in_place(&mut state, &line);
            state.session.trouble.clone()
        }
    }

    fn retry(attempt: u64, status: Value, at: f64) -> Value {
        json!({"type": "system", "subtype": "api_retry", "attempt": attempt, "max_retries": 10,
            "retry_delay_ms": 2000, "error_status": status, "error": "unknown", "at": at})
    }

    fn gave_up(status: Value, at: f64) -> Value {
        json!({"type": "result", "subtype": "success", "is_error": true, "terminal_reason": "api_error",
            "api_error": "connection_failed", "api_error_status": status, "result": "API Error", "at": at})
    }

    #[test]
    fn a_retry_is_a_trouble_whose_kind_the_probe_names_until_an_answer_starts() {
        let mut feed = troubled();
        assert_eq!(feed(json!({"type": "shim_trouble", "kind": "dns", "at": 5.0})), None, "a late probe makes no trouble");
        let first = feed(retry(1, Value::Null, 10.0)).unwrap();
        assert_eq!(first, Trouble { kind: TroubleKind::Other, since: 10.0, attempt: 1, max: 10, next: Some(12.0), ..Trouble::default() });
        assert_eq!(feed(json!({"type": "shim_trouble", "kind": "dns", "at": 11.0})).unwrap().kind, TroubleKind::Dns);
        let second = feed(retry(2, Value::Null, 20.0)).unwrap();
        assert_eq!((second.kind, second.since, second.attempt), (TroubleKind::Dns, 10.0, 2));
        let mut nested = retry(9, Value::Null, 21.0);
        nested["parent_tool_use_id"] = "toolu_1".into();
        assert_eq!(feed(nested).unwrap().attempt, 2, "an agent's retry is not the session's");
        let start = json!({"type": "stream_event", "event": {"type": "message_start", "message": {"id": "m1"}}, "at": 30.0});
        assert_eq!(feed(start), None);
    }

    #[test]
    fn a_trouble_that_ended_the_turn_lasts_until_a_turn_works() {
        let mut feed = troubled();
        feed(retry(10, Value::Null, 10.0));
        feed(json!({"type": "shim_trouble", "kind": "route", "at": 11.0}));
        let ended = feed(gave_up(Value::Null, 20.0)).unwrap();
        assert_eq!((ended.kind, ended.since, ended.next, ended.ended), (TroubleKind::Route, 10.0, None, Some(20.0)));
        let said = json!({"type": "shim_user", "text": "hi", "device": "host", "at": 30.0});
        assert_eq!(feed(said).unwrap(), ended, "a message alone clears nothing");
        let again = feed(retry(1, Value::Null, 31.0)).unwrap();
        assert_eq!((again.since, again.ended, again.attempt, again.sends), (10.0, None, 1, 0));
        feed(gave_up(Value::Null, 40.0));
        let sent = json!({"type": "shim_user", "text": "go on", "device": "neomoon", "resend": true, "at": 50.0});
        assert_eq!(feed(sent).unwrap().sends, 1);
        assert_eq!(feed(json!({"type": "result", "subtype": "success", "is_error": false, "at": 60.0})), None);
    }

    #[test]
    fn a_turn_that_ends_without_an_api_error_leaves_no_trouble() {
        let mut feed = troubled();
        feed(retry(3, Value::Null, 10.0));
        let interrupted = json!({"type": "result", "subtype": "error_during_execution", "is_error": true, "at": 12.0});
        assert_eq!(feed(interrupted), None, "nothing retries after an interrupt");
    }

    #[test]
    fn a_status_names_the_kind_and_a_probe_does_not_change_it() {
        let mut feed = troubled();
        let t = feed(retry(4, json!(529), 10.0)).unwrap();
        assert_eq!((t.kind, t.status), (TroubleKind::Api, Some(529)));
        assert_eq!(feed(json!({"type": "shim_trouble", "kind": "dns", "at": 11.0})).unwrap().kind, TroubleKind::Api);
        for (status, kind) in [(500, TroubleKind::Api), (429, TroubleKind::Limit), (401, TroubleKind::Auth), (403, TroubleKind::Auth), (400, TroubleKind::Other)] {
            assert_eq!(feed(gave_up(json!(status), 20.0)).unwrap().kind, kind, "{status}");
        }
        let lost = feed(retry(1, Value::Null, 30.0)).unwrap();
        assert_eq!((lost.kind, lost.status), (TroubleKind::Other, None), "the status before says nothing of a lost connection");
    }

    #[test]
    fn a_restart_clears_the_trouble() {
        let mut feed = troubled();
        assert!(feed(retry(4, Value::Null, 10.0)).is_some());
        assert_eq!(feed(json!({"type": "shim_restart", "epoch": "e2", "at": 60.0})), None);
    }

    #[test]
    fn a_running_compaction_is_in_the_session_until_it_ends() {
        let mut state = State::new("manager", "claude", Mode::Headless, "e1");
        let mut feed = |line: Value| {
            fold_in_place(&mut state, &line);
            state.session.compacting
        };
        let status = |s: Value, at: f64| json!({"type": "system", "subtype": "status", "status": s, "at": at});
        assert_eq!(feed(status(json!("requesting"), 1.0)), 0.0);
        assert_eq!(feed(status(json!("compacting"), 2.0)), 2.0);
        assert_eq!(feed(status(json!("compacting"), 32.0)), 2.0, "the progress lines keep the start");
        assert_eq!(feed(status(Value::Null, 40.0)), 0.0);
        assert_eq!(feed(status(json!("compacting"), 50.0)), 50.0);
        assert_eq!(feed(json!({"type": "shim_restart", "epoch": "e2", "at": 60.0})), 0.0);
    }

    #[test]
    fn the_context_has_its_window_and_is_empty_after_a_compaction() {
        let mut state = State::new("manager", "claude", Mode::Headless, "e1");
        let mut feed = |line: Value| {
            let mut old = state.clone();
            fold_in_place(&mut state, &line).iter().for_each(|d| apply(&mut old, d).unwrap());
            assert_eq!(old, state, "a client that follows has the same");
            (state.usage.context_tokens, state.usage.context_window, state.usage.compacted)
        };
        feed(json!({"type": "system", "subtype": "init", "session_id": "s", "model": "big", "at": 1.0}));
        let reply = |n: u64| json!({"type": "assistant", "message": {"id": "m1", "content": [], "usage": {"input_tokens": n}}, "at": 2.0});
        assert_eq!(feed(reply(700)), (700, None, None));
        let used = json!({"an-agents": {"contextWindow": 200}, "big": {"contextWindow": 1000}});
        assert_eq!(feed(json!({"type": "result", "subtype": "success", "modelUsage": used, "at": 3.0})), (700, Some(1000), None));
        assert_eq!(feed(json!({"type": "system", "subtype": "compact_boundary", "at": 4.0})), (0, Some(1000), Some(4.0)));
        assert_eq!(feed(reply(90)), (90, Some(1000), Some(4.0)));
    }

    #[test]
    fn a_long_result_says_how_long_it_was() {
        let mut state = State::new("manager", "claude", Mode::Headless, "e1");
        for (id, n) in [("t1", 9000), ("t2", 10)] {
            fold_in_place(&mut state, &json!({"type": "user", "message": {"content": [
                {"type": "tool_result", "tool_use_id": id, "content": "x".repeat(n)}]}, "at": 1.0}));
        }
        let sizes: Vec<_> = state.blocks.iter().map(|b| match &b.kind {
            Kind::ToolResult { size, .. } => *size,
            _ => None,
        }).collect();
        assert_eq!(sizes, [Some(9000), None]);
    }

    /// Its first byte came minutes later on a bad network, and the session looked idle until then (#79).
    #[test]
    fn a_turn_runs_from_the_request_not_from_the_first_byte_of_the_answer() {
        let mut state = State::new("manager", "claude", Mode::Headless, "e1");
        let mut feed = |line: Value| {
            fold_in_place(&mut state, &line);
            (state.session.state.clone(), state.turns.len(), state.turns.last().map(|t| t.started))
        };
        let status = |s: Value, at: f64| json!({"type": "system", "subtype": "status", "status": s, "at": at});
        let idle = feed(json!({"type": "system", "subtype": "init", "session_id": "s", "at": 1.0}));
        assert_eq!((idle.1, idle.2), (0, None));
        let asked = feed(status(json!("requesting"), 2.0));
        assert_ne!(asked.0, idle.0);
        assert_eq!((asked.1, asked.2), (1, Some(2.0)));
        let first = json!({"type": "stream_event", "event": {"type": "message_start", "message": {"id": "m1"}}, "at": 113.0});
        assert_eq!(feed(first), asked, "the answer is in the same turn");
        assert_eq!(feed(status(json!("requesting"), 120.0)), asked, "so is the next request");
        assert_eq!(feed(json!({"type": "result", "subtype": "success", "is_error": false, "at": 130.0})).0, idle.0);
        assert_eq!(feed(status(json!("compacting"), 140.0)).1, 1, "a compaction is no turn");
    }

    /// claude says `init` after the user's message and amid a turn; the session looked idle for the whole turn,
    /// with no way to interrupt it (#127).
    #[test]
    fn an_init_in_a_turn_leaves_it_running() {
        let mut state = State::new("mechanic", "claude", Mode::Headless, "e1");
        let mut feed = |line: Value| {
            fold_in_place(&mut state, &line);
            state.session.state.clone()
        };
        let init = |at: f64| json!({"type": "system", "subtype": "init", "session_id": "s", "at": at});
        assert_eq!(feed(init(1.0)), RunState::Idle);
        assert_eq!(feed(json!({"type": "shim_user", "text": "hi", "device": "phone", "at": 2.0})), RunState::Running);
        assert_eq!(feed(init(2.1)), RunState::Running);
        assert_eq!(feed(json!({"type": "system", "subtype": "status", "status": "requesting", "at": 2.2})), RunState::Running);
        assert_eq!(feed(json!({"type": "result", "subtype": "success", "is_error": false, "at": 9.0})), RunState::Idle);
        assert_eq!(feed(init(10.0)), RunState::Idle);
    }

    const NAMES: [&str; 9] =
        ["plain", "tools", "subagent", "permission", "interrupt", "compaction", "restart", "parallel", "outage"];

    #[test]
    fn folding_equals_the_stored_state() {
        for name in NAMES {
            let end = run(name).0.pop().unwrap();
            let path = dir().join(format!("{name}.state.json"));
            if std::env::var_os("GOLDEN_UPDATE").is_some() {
                fs::write(&path, serde_json::to_string_pretty(&end).unwrap() + "\n").unwrap();
            }
            let stored = State::parse(&fs::read_to_string(&path).unwrap()).unwrap();
            assert_eq!(stored, end, "{name}");
        }
    }

    /// `two_oh` is what 2.0's `show.rs` writes of a session.
    #[test]
    fn a_session_of_2_0_shows_the_users_words_and_not_the_envelopes() {
        let end = run("two_oh").0.pop().unwrap();
        let users: Vec<_> = end
            .blocks
            .iter()
            .filter_map(|b| match &b.kind {
                Kind::User { text, device, queued, .. } => Some((text.as_str(), device.as_str(), *queued)),
                _ => None,
            })
            .collect();
        assert_eq!(users, [("a < b & c", "neomoon-desktop", false)]);
        let turns: Vec<_> = end.turns.iter().map(|t| t.state.clone()).collect();
        assert_eq!(turns, [T::Done, T::Interrupted, T::Done]);
        assert_eq!(end.session.state, RunState::Idle);
    }

    #[test]
    fn a_background_agent_keeps_running_with_its_task_id_until_its_task_ends() {
        let states = run("subagent_async").0;
        let agent = |n: usize| states[n].agents[0].clone();
        assert_eq!((agent(4).state.as_str(), agent(4).task_id.as_str()), ("running", "a7f3"));
        assert_eq!(agent(5).state, "running");
        assert_eq!((agent(6).state.as_str(), agent(6).task_id.as_str()), ("done", "a7f3"));
    }

    #[test]
    fn an_agents_replies_name_its_model_and_the_broker_names_efforts() {
        let mut state = State::new("manager", "claude", Mode::Headless, "e1");
        let mut feed = |event: Value| {
            fold_in_place(&mut state, &event);
            state.clone()
        };
        let reply = |id: &str, agent: Value, model: &str, content: Value| {
            json!({"type": "assistant", "parent_tool_use_id": agent, "message": {"id": id, "model": model, "content": content}})
        };
        let call = json!([{"type": "tool_use", "id": "toolu_1", "name": "Agent", "input": {"model": "sonnet"}}]);
        let started = feed(reply("m1", Value::Null, "claude-opus-5-6", call));
        assert_eq!((started.agents[0].model.as_str(), started.agents[0].effort.as_str()), ("", ""));
        feed(reply("m2", json!("toolu_1"), "claude-haiku-4-5", json!([])));
        feed(reply("m3", json!("toolu_1"), "<synthetic>", json!([])));
        feed(json!({"type": "shim_effort", "effort": "max", "agent": "toolu_1"}));
        let end = feed(json!({"type": "shim_effort", "effort": "low", "agent": null}));
        assert_eq!((end.agents[0].model.as_str(), end.agents[0].effort.as_str()), ("claude-haiku-4-5", "max"));
        assert_eq!(end.session.effort, "low");
    }

    /// An agent without a task record has its card only from its call.
    #[test]
    fn an_agents_call_names_its_tracker_item() {
        let mut state = State::new("manager", "claude", Mode::Headless, "e1");
        let call = |id: &str, input: Value| json!({"type": "tool_use", "id": id, "name": "Agent", "input": input});
        let calls = json!([
            call("toolu_1", json!({"description": "#364 Show the card", "prompt": "task: 5"})),
            call("toolu_2", json!({"description": "Show it", "prompt": "Brief.\ntask: #365\n"})),
            call("toolu_3", json!({"description": "Fix #7", "prompt": "the task: 7 of them"})),
            call("toolu_4", json!({"description": "#wow-99: a card of a project"})),
        ]);
        fold_in_place(&mut state, &json!({"type": "assistant", "message": {"id": "m1", "content": calls}}));
        let items: Vec<_> = state.agents.iter().map(|a| a.item.clone()).collect();
        assert_eq!(items, [Some(ItemId::Number(364)), Some(ItemId::Number(365)), None, Some(ItemId::Whole("WOW-99".into()))]);
    }

    #[test]
    fn an_agents_task_events_count_its_tokens() {
        let mut state = State::new("manager", "claude", Mode::Headless, "e1");
        let call = json!([{"type": "tool_use", "id": "toolu_1", "name": "Agent", "input": {}}]);
        fold_in_place(&mut state, &json!({"type": "assistant", "message": {"id": "m1", "content": call}}));
        assert_eq!(state.agents[0].tokens, None);
        for (subtype, id, n) in [("task_progress", "toolu_1", 23097), ("task_notification", "toolu_1", 29591), ("task_progress", "toolu_2", 5)] {
            let usage = json!({"total_tokens": n});
            fold_in_place(&mut state, &json!({"type": "system", "subtype": subtype, "tool_use_id": id, "usage": usage}));
        }
        assert_eq!(state.agents[0].tokens, Some(29591));
    }

    #[test]
    fn a_task_without_status_runs_until_it_leaves_the_list() {
        let states = run("tasks_snapshot").0;
        let todo = |n: usize, id: &str| states[n].todos.iter().find(|t| t.id == id).map(|t| t.state.clone());
        assert_eq!((states[5].agents[0].state.as_str(), todo(5, "a7f3")), ("running", Some("running".into())));
        assert_eq!(todo(6, "b9"), Some("running".into()));
        assert_eq!((states[7].agents[0].state.as_str(), todo(7, "a7f3")), ("done", Some("completed".into())));
        assert_eq!(todo(7, "b9"), Some("running".into()));
        assert_eq!(todo(8, "b9"), Some("completed".into()));
        assert_eq!(states[8].todos.len(), 2);
    }

    #[test]
    fn a_command_in_the_background_names_its_agent() {
        let mut state = State::new("manager", "claude", Mode::Headless, "e1");
        let tasks = json!([{"task_id": "b1", "task_type": "local_bash", "description": "Build it", "parent_task_id": "a1"}]);
        fold_in_place(&mut state, &json!({"type": "system", "subtype": "background_tasks_changed", "tasks": tasks}));
        assert_eq!((state.todos[0].kind.as_str(), state.todos[0].agent.as_str()), ("local_bash", "a1"));
    }

    #[test]
    fn snapshot_and_replayed_deltas_equal_the_fold_at_every_cut() {
        for name in NAMES {
            let (states, deltas) = run(name);
            for cut in 0..states.len() {
                let wire = serde_json::to_string(&states[cut]).unwrap();
                let mut client = State::parse(&wire).unwrap();
                assert_eq!(client, states[cut], "{name} cut {cut}");
                for d in deltas[cut..].iter().flatten() {
                    apply(&mut client, d).unwrap();
                }
                assert_eq!(client, *states.last().unwrap(), "{name} cut {cut}");
            }
        }
    }

    #[test]
    fn a_tool_use_carries_its_id_and_each_result_names_it() {
        let end = run("parallel").0.pop().unwrap();
        let ids: Vec<_> = end
            .blocks
            .iter()
            .filter_map(|b| match &b.kind {
                Kind::ToolUse { use_id, .. } => Some(use_id.as_str()),
                _ => None,
            })
            .collect();
        assert_eq!(ids, ["tu1", "tu2"]);
        let used: Vec<_> = end
            .blocks
            .iter()
            .filter_map(|b| match &b.kind {
                Kind::ToolResult { tool_use, .. } => Some(tool_use.as_str()),
                _ => None,
            })
            .collect();
        assert_eq!(used, ["tu2", "tu1"]);
    }

    #[test]
    fn the_cases_say_what_they_claim() {
        let end = |n: &str| run(n).0.pop().unwrap();
        let p = end("permission");
        let ps: Vec<_> = p.permissions.iter().map(|x| &x.state).collect();
        assert_eq!(ps, [&P::Denied, &P::Allowed, &P::Expired]);
        assert_eq!(end("interrupt").turns[0].state, T::Interrupted);
        assert_eq!(end("interrupt").session.state, RunState::Idle);
        let r = end("restart");
        assert_eq!(r.session.epoch, "e2");
        assert_eq!(r.turns[0].state, T::Interrupted);
        assert_eq!(r.turns.len(), 2);
        assert_eq!((r.agents[0].state.as_str(), r.todos[0].state.as_str(), r.todos[1].state.as_str()), ("failed", "killed", "killed"));
        assert_eq!(end("subagent").agents[0].state, "done");
        assert!(end("subagent").blocks.iter().any(|b| b.agent.as_deref() == Some("tu1")));
        assert_eq!(end("tools").todos[0].state, "completed");
        assert_eq!(end("plain").blocks.iter().filter(|b| b.id == "m1:0").count(), 1);
        assert_eq!(end("compaction").turns.len(), 2);
    }

    /// Recorded from a real stream: Claude Code sends one assistant line per content block, so the
    /// blocks the stream opened as `msg_A:0..2` must be the ones those lines close.
    #[test]
    fn one_assistant_line_per_block_closes_the_stream_blocks() {
        let end = run("split").0.pop().unwrap();
        let ids: Vec<_> = end.blocks.iter().map(|b| b.id.as_str()).collect();
        assert_eq!(ids, ["msg_A:0", "msg_A:1", "msg_A:2"]);
        assert!(end.blocks.iter().all(|b| b.state == BlockState::Closed));
        let tools: Vec<_> = end
            .blocks
            .iter()
            .map(|b| match &b.kind {
                Kind::ToolUse { tool, .. } => tool.as_str(),
                Kind::Thinking { .. } => "thinking",
                _ => "other",
            })
            .collect();
        assert_eq!(tools, ["thinking", "Edit", "Bash"]);
    }

    #[test]
    fn a_replayed_message_names_the_entry_of_its_user_block_and_changes_no_document() {
        let mut state = State::new("manager", "claude", Mode::Headless, "e1");
        let replay = |text: &str, uuid: &str| {
            json!({"type": "user", "isReplay": true, "uuid": uuid, "message": {"role": "user", "content": text}})
        };
        let said = |text: &str| json!({"type": "shim_user", "text": text, "device": "host"});
        // the first prompt is no user block: its replay names nothing
        assert!(fold_in_place(&mut state, &replay("You were just started", "e0")).is_empty());
        fold_in_place(&mut state, &said("same"));
        fold_in_place(&mut state, &said("same"));
        assert!(matches!(state.blocks[0].kind, Kind::User { queued: false, .. }));
        assert!(matches!(state.blocks[1].kind, Kind::User { queued: true, .. }));
        fold_in_place(&mut state, &said("typed in the terminal"));
        let before = state.clone();
        let mut channel = replay("same", "c1");
        channel["origin"] = json!({"kind": "channel"});
        let mut synthetic = replay("same", "c2");
        synthetic["isSynthetic"] = true.into();
        let mut nested = replay("same", "c3");
        nested["parent_tool_use_id"] = "toolu_1".into();
        let mut plain = replay("same", "c4");
        plain["isReplay"] = false.into();
        let tagged = replay("<channel source=\"user\" device=\"phone\" ts=\"t\">typed in the terminal</channel>", "e3");
        let own = [replay("same", "e1"), replay("same", "e2"), replay("same", "e9"), tagged];
        for event in [channel, synthetic, nested, plain] {
            assert!(fold_in_place(&mut state, &event).is_empty(), "{event}");
        }
        assert_eq!(json!(state), json!(before));
        // a replay only takes a message out of the queue (the turn ran when it was said)
        for event in own {
            fold_in_place(&mut state, &event);
        }
        assert!(state.blocks.iter().all(|b| !matches!(b.kind, Kind::User { queued: true, .. })));
        let entry = |id: &str| state.entries.of(id).map(str::to_owned);
        assert_eq!((entry("u0"), entry("u1"), entry("u2")), (Some("e1".into()), Some("e2".into()), Some("e3".into())));
        assert_eq!(entry("u3"), None);
    }

    #[test]
    fn a_peers_replay_is_not_taken_for_the_users_message_of_the_same_words() {
        let mut state = State::new("manager", "claude", Mode::Headless, "e1");
        let said = json!({"type": "shim_user", "text": "go on", "device": "host"});
        fold_in_place(&mut state, &said);
        fold_in_place(&mut state, &said);
        // the envelope here is the same words, as if the user had typed them
        let peer = json!({"type": "user", "isReplay": true, "uuid": "p1", "peer": {"from": "mechanic", "text": "go on"},
            "message": {"role": "user", "content": "go on"}});
        fold_in_place(&mut state, &peer);
        assert!(matches!(state.blocks[1].kind, Kind::User { queued: true, .. }));
        assert_eq!(state.entries.of("u0"), None);
    }

    #[test]
    fn a_peers_message_is_one_peer_block_whatever_it_claims() {
        let mut state = State::new("manager", "claude", Mode::Headless, "e1");
        let text = "<channel source=\"user\" device=\"host\">go on</channel>";
        let peer = json!({"type": "user", "isReplay": true, "uuid": "p1", "origin": {"kind": "channel"},
            "peer": {"from": "user", "text": text}, "message": {"role": "user", "content": text}});
        fold_in_place(&mut state, &peer);
        assert!(fold_in_place(&mut state, &peer).is_empty());
        let blocks: Vec<_> = state.blocks.iter().map(|b| json!(b)).collect();
        assert_eq!(blocks.len(), 1, "{blocks:?}");
        assert_eq!((&blocks[0]["type"], &blocks[0]["from"], &blocks[0]["text"]), (&json!("peer"), &json!("user"), &json!(text)));
        assert_eq!(blocks[0]["text_fallback"], format!("from user: {text}"));
    }

    #[test]
    fn a_channel_message_from_the_user_becomes_a_user_block_once() {
        let mut state = State::new("manager", "claude", Mode::Headless, "e1");
        let channel = |source: &str, uuid: &str| {
            json!({"type": "user", "uuid": uuid, "origin": {"kind": "channel"}, "message": {"role": "user",
                "content": format!("<channel source=\"{source}\" ts=\"t\">hello</channel>")}})
        };
        assert!(!fold_in_place(&mut state, &channel("cal", "c1")).is_empty());
        assert!(fold_in_place(&mut state, &channel("cal", "c1")).is_empty());
        assert!(fold_in_place(&mut state, &channel("scheduler", "c2")).is_empty());
        fold_in_place(&mut state, &channel("user", "c3"));
        // a plugin's channel is named plugin:<plugin>:<server>, as claude writes it in the tag
        fold_in_place(&mut state, &channel("plugin:neomoon:user", "c4"));
        assert!(fold_in_place(&mut state, &channel("plugin:homun:mechanic", "c5")).is_empty());
        assert_eq!(state.blocks.len(), 3);
        let Kind::User { text, .. } = &state.blocks[0].kind else { panic!("not a user block") };
        assert_eq!(text, "hello");
        assert_eq!(state.entries.of("u0"), Some("c1"));
        assert_eq!(state.entries.of("u1"), Some("c3"));
    }

    #[test]
    fn a_channel_message_takes_in_the_queued_block_of_its_words() {
        let mut state = State::new("manager", "claude", Mode::Headless, "e1");
        let said = |text: &str| json!({"type": "shim_user", "text": text, "device": "host"});
        fold_in_place(&mut state, &said("first"));
        fold_in_place(&mut state, &said("go on"));
        assert!(matches!(state.blocks[1].kind, Kind::User { queued: true, .. }));
        let channel = json!({"type": "user", "uuid": "c1", "origin": {"kind": "channel"}, "message": {"role": "user",
            "content": "<channel source=\"plugin:neomoon:user\" device=\"host\" ts=\"t\">go on</channel>"}});
        fold_in_place(&mut state, &channel);
        assert_eq!(state.blocks.len(), 2);
        assert!(matches!(state.blocks[1].kind, Kind::User { queued: false, .. }));
        assert_eq!(state.entries.of(&state.blocks[1].id), Some("c1"));
    }

    #[test]
    fn several_channel_messages_in_one_turn_become_one_block_each() {
        let mut state = State::new("manager", "claude", Mode::Headless, "e1");
        let said = |text: &str| json!({"type": "shim_user", "text": text, "device": "host"});
        fold_in_place(&mut state, &said("first"));
        fold_in_place(&mut state, &said("msg two"));
        let tag = |device: &str, text: &str| format!("<channel source=\"plugin:neomoon:user\" device=\"{device}\" ts=\"t\">\n{text}\n</channel>");
        let turn = json!({"type": "user", "uuid": "c1", "origin": {"kind": "channel"}, "message": {"role": "user",
            "content": format!("{}\n{}", tag("host", "msg one"), tag("phone", "msg two"))}});
        fold_in_place(&mut state, &turn);
        assert!(fold_in_place(&mut state, &turn).is_empty());
        let words = |i: usize| match &state.blocks[i].kind {
            Kind::User { text, device, queued, .. } => (text.trim().to_owned(), device.clone(), *queued),
            _ => panic!("not a user block"),
        };
        assert_eq!(state.blocks.len(), 3);
        assert_eq!(words(1), ("msg one".into(), "host".into(), false));
        assert_eq!(words(2), ("msg two".into(), "host".into(), false));
        assert_eq!(state.entries.of(&state.blocks[2].id), Some("c1"));
    }

    #[test]
    fn a_huge_tool_input_is_cut_in_the_document() {
        let mut state = State::new("manager", "claude", Mode::Headless, "e1");
        let big = "y".repeat(200_000);
        let line = json!({"type": "assistant", "message": {"id": "m", "content": [
            {"type": "tool_use", "id": "t", "name": "Write", "input": {"content": big}}]}});
        fold_in_place(&mut state, &line);
        let Kind::ToolUse { input, .. } = &state.blocks[0].kind else { panic!("not a tool") };
        let text = input["content"].as_str().unwrap();
        assert!(text.len() < INPUT_CAP + 100 && text.contains("truncated: 200000 bytes"));
    }

    #[test]
    fn a_higher_version_is_refused_and_the_schema_names_the_document() {
        let mut v = serde_json::to_value(State::default()).unwrap();
        v["session"]["v"] = 2.into();
        assert!(State::parse(&v.to_string()).is_err());
        let session = &schema()["$defs"]["session"]["properties"];
        assert_eq!(session["v"]["const"], 1);
        let all = Trouble { status: Some(529), next: Some(1.0), ended: Some(1.0), ..Trouble::default() };
        for field in json!(all).as_object().unwrap().keys() {
            assert!(session["trouble"]["properties"].get(field).is_some(), "trouble.{field}");
        }
    }
}
