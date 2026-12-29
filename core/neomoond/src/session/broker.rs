//! `neomoond session broker <dir> [claude arguments...]`: one long-lived headless `claude -p` on
//! stream-json, what container/session-broker does, with the same files and environment
//! (BROKER_SESSION_FILE, BROKER_SESSION, BROKER_WORKDIR, BROKER_PROMPT, BROKER_FRESH,
//! BROKER_COMPACT, BROKER_ROLE, BROKER_ROTATE_BYTES, BROKER_PERMIT_TIMEOUT, BROKER_STATUSLINE,
//! APPROVE_DIR, COMPACT_DIR). Every line claude prints goes to <dir>/stream.jsonl; each line of
//! the FIFO <dir>/in is a message for it; <dir>/turns indexes the turn ends, and the stream
//! rotates to stream.jsonl.1 only at a turn end, so a rotation asked for mid-turn waits for the
//! turn and drops nothing. Permission prompts become approve cards, `/compact` is sent for the
//! Emacs request while idle, the status line is fed, tasks.json is kept, and claude is started
//! again (--resume) whenever it exits.

use std::collections::HashMap;
use std::fs;
use std::fs::File;
use std::fs::OpenOptions;
use std::io::BufRead;
use std::io::BufReader;
use std::io::Write;
use std::path::Path;
use std::path::PathBuf;
use std::process::Child;
use std::process::ChildStdin;
use std::process::Command;
use std::process::ExitCode;
use std::process::Stdio;
use std::sync::Arc;
use std::sync::Mutex;
use std::sync::atomic::AtomicBool;
use std::sync::atomic::AtomicI32;
use std::sync::atomic::Ordering;
use std::thread;
use std::time::Duration;
use std::time::Instant;

use serde_json::Map;
use serde_json::Value;
use serde_json::json;

use crate::env;
use super::cut;
use super::home;
use super::now;
use super::safe;
use super::trouble;
use super::uuid4;
use super::write_atomic;

/// A new claude drops channel events until its first turn, so a start without a BROKER_PROMPT
/// still opens with one.
pub const FIRST_TURN: &str = "Session started. Reply with one word: ready.";
/// A resumed process drops channel events until its first turn as well (after a container restart
/// every wake on the bus was marked read and lost), so a resume opens with this short turn.
pub const RESUME_TURN: &str = "Session resumed after a restart of its process. Reply with one word: ready.";
/// What follows a compaction the session asked for: without a turn after it, open work stood still
/// until somebody wrote. The chat does not show it.
const GO_ON_TURN: &str = "Neomoon: your context was compacted, as you asked. Go on with the work that is open. \
     If none is, reply only with the line <!-- status -->";
const METER_EVERY: f64 = 20.0;
const COMPACT_WAIT: f64 = 20.0;
const STREAM_FLAGS: [&str; 12] = [
    "-p",
    "--input-format",
    "stream-json",
    "--output-format",
    "stream-json",
    "--include-partial-messages",
    "--verbose",
    "--replay-user-messages",
    "--forward-subagent-text",
    "--permission-prompt-tool",
    "stdio",
    "",
];

fn env_num(
    key: &str,
    fallback: u64,
) -> u64 {
    env(key).and_then(|v| v.parse().ok()).unwrap_or(fallback)
}

fn services(
    key: &str,
    name: &str,
) -> PathBuf {
    env(key).map_or_else(|| home().join("claude/.services").join(name), PathBuf::from)
}

/// The append-only output file with its index of turn ends, rotated between turns.
pub struct Stream {
    path: PathBuf,
    turns: PathBuf,
    rotate: u64,
    file: Mutex<File>,
}

impl Stream {
    pub fn open(
        dir: &Path,
        rotate: u64,
    ) -> std::io::Result<Self> {
        let path = dir.join("stream.jsonl");
        let mut file = safe::open_append(&path)?;
        // A crash can leave the last line torn: end it, so the next line does not join it.
        if safe::last_byte(&path).is_ok_and(|c| c.is_some_and(|c| c != b'\n')) {
            file.write_all(b"\n")?;
        }
        Ok(Self {
            turns: dir.join("turns"),
            path,
            rotate,
            file: Mutex::new(file),
        })
    }

    pub fn write(
        &self,
        line: &[u8],
        turn_end: bool,
    ) {
        let mut file = self.file.lock().unwrap();
        let _ = file.write_all(line);
        let _ = file.flush();
        if !turn_end {
            return;
        }
        let size = file.metadata().map_or(0, |m| m.len());
        if size > self.rotate {
            let _ = safe::rename_in_dir(&self.path, &self.path.with_file_name("stream.jsonl.1"));
            if let Ok(f) = safe::open_append(&self.path) {
                *file = f;
            }
            let _ = write_atomic(&self.turns, "0\n");
        } else if let Ok(mut index) = safe::open_append(&self.turns) {
            let _ = writeln!(index, "{size}");
        }
    }

    /// A line of the broker's own, told apart by its type.
    pub fn note(
        &self,
        subtype: &str,
        fields: Value,
    ) {
        let mut event = Map::new();
        event.insert("type".into(), "broker".into());
        event.insert("subtype".into(), subtype.into());
        event.insert("ts".into(), now().into());
        if let Value::Object(more) = fields {
            event.extend(more);
        }
        let mut line = Value::Object(event).to_string().into_bytes();
        line.push(b'\n');
        self.write(&line, subtype == "exit");
    }
}

/// Claude's line with `"at":<time>` added as its last key, so a restart of the broker folds the
/// journal with the times the live hub saw. `None` leaves the line as it was: not a JSON object, or
/// one that has an `at` already. Other readers of the journal ignore a key they do not know.
fn stamped(
    line: &[u8],
    parsed: Option<&Value>,
    at: f64,
) -> Option<Vec<u8>> {
    let object = parsed?.as_object().filter(|o| !o.contains_key("at"))?;
    let end = line.iter().rposition(|b| *b == b'}')?;
    let mut out = line[..end].to_vec();
    if !object.is_empty() {
        out.push(b',');
    }
    out.extend_from_slice(format!("\"at\":{at}").as_bytes());
    out.extend_from_slice(&line[end..]);
    Some(out)
}

/// Python's truth of a JSON value.
fn truthy(v: &Value) -> bool {
    match v {
        Value::Null => false,
        Value::Bool(b) => *b,
        Value::Number(n) => n.as_f64() != Some(0.0),
        Value::String(s) => !s.is_empty(),
        Value::Array(a) => !a.is_empty(),
        Value::Object(o) => !o.is_empty(),
    }
}

/// One permission prompt: its card in requests/ and the wait for answers/<id>.
pub struct Permit {
    tool: String,
    input: Map<String, Value>,
    agent: Option<Value>,
    id: String,
    file: PathBuf,
    answer: PathBuf,
    timeout: u64,
    cancelled: AtomicBool,
    /// The decision a shim client gave, set once: the first answer wins.
    shim: Mutex<Option<Value>>,
    /// True when the wait ran out, so the document says `expired` and not `denied`.
    expired: AtomicBool,
}

impl Permit {
    /// The decision of a shim client: deny, or the answers to an AskUserQuestion. Any other allow is
    /// refused, as in answers/: only the terminal allows. A refused decision leaves the prompt open.
    pub fn answer_from_shim(
        &self,
        decision: super::shim::Decision,
    ) -> Result<(), String> {
        let decided = match decision {
            super::shim::Decision::Allow(updated) => {
                let answers = updated.as_ref().and_then(|u| u.get("answers")).filter(|a| a.is_object());
                match answers {
                    Some(answers) if self.tool == "AskUserQuestion" => {
                        let mut merged = self.input.clone();
                        merged.insert("answers".into(), answers.clone());
                        json!({"behavior": "allow", "updatedInput": merged})
                    }
                    _ => return Err("allowing works only in the terminal".into()),
                }
            }
            super::shim::Decision::Deny(message) => {
                json!({"behavior": "deny", "message": message.filter(|m| !m.is_empty()).unwrap_or_else(|| "The user denied this in Neomoon".into())})
            }
        };
        let mut slot = self.shim.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
        if slot.is_some() || self.cancelled.load(Ordering::SeqCst) || self.expired.load(Ordering::SeqCst) {
            return Err("answered".into());
        }
        *slot = Some(decided);
        Ok(())
    }

    pub fn new(
        request: &Value,
        role: &str,
        approve: &Path,
        timeout: u64,
    ) -> Self {
        let tool = request
            .get("tool_name")
            .filter(|v| truthy(v))
            .map_or("?".into(), |v| {
                v.as_str().map_or(v.to_string(), str::to_owned)
            });
        let input = request
            .get("input")
            .and_then(Value::as_object)
            .cloned()
            .unwrap_or_default();
        let agent = request
            .get("agent_id")
            .filter(|v| truthy(v))
            .cloned()
            .or_else(|| (role != "manager").then(|| Value::from(role)));
        let id = format!(
            "{}-{}",
            crate::clock::since_epoch().as_nanos(),
            std::process::id()
        );
        Self {
            tool,
            input,
            agent,
            file: approve.join("requests").join(format!("{id}.json")),
            answer: approve.join("answers").join(&id),
            id,
            timeout,
            cancelled: AtomicBool::new(false),
            shim: Mutex::new(None),
            expired: AtomicBool::new(false),
        }
    }

    pub fn summary(&self) -> String {
        let i = &self.input;
        let found = ["command", "file_path", "url", "pattern"]
            .iter()
            .filter_map(|k| i.get(*k))
            .find(|v| truthy(v));
        let text = match found {
            Some(Value::String(s)) => s.clone(),
            Some(v) => v.to_string(),
            None => Value::Object(i.clone()).to_string(),
        };
        cut(&text, 400).to_owned()
    }

    /// What the approve card reads; long strings cut as the hook cuts them.
    pub fn card(&self) -> Value {
        let shown: Map<String, Value> = self
            .input
            .iter()
            .map(|(k, v)| match v {
                Value::String(s) => (k.clone(), Value::from(cut(s, 4000))),
                _ => (k.clone(), v.clone()),
            })
            .collect();
        let shown = Value::Object(shown);
        let cwd = std::env::current_dir().unwrap_or_default();
        let root = crate::risk::worktree_root(&cwd);
        let input = if shown.to_string().len() <= 6000 {
            shown
        } else {
            json!({})
        };
        json!({
            "id": self.id,
            "tool": self.tool,
            "summary": self.summary(),
            "input": input,
            "agent": self.agent.as_ref().map(|a| json!({"id": a, "type": a})),
            "since": now() as i64,
            "timeout": self.timeout,
            "cwd": cwd,
            "root": root,
            "agent_name": self.agent.as_ref().and_then(Value::as_str).unwrap_or("main"),
            "risk": crate::risk::classify(&self.tool, &input, &cwd, &root).name(),
        })
    }

    /// The decision claude expects. Only an AskUserQuestion can be answered here (a permission is
    /// allowed in no way from the broker), so any other prompt is denied at once, with the way out.
    pub fn decide(&self) -> Value {
        if self.tool != "AskUserQuestion" {
            let message = format!(
                "{} is not on this role's allowlist and a headless session cannot allow a prompt: \
                 add it to permissions.allow of the role's settings, or switch the role to the terminal (neom role mode <role> terminal)",
                self.tool
            );
            return json!({"behavior": "deny", "message": message});
        }
        let made = self
            .file
            .parent()
            .map_or(Ok(()), fs::create_dir_all)
            .and_then(|()| write_atomic(&self.file, &self.card().to_string()));
        if let Err(e) = made {
            return json!({"behavior": "deny", "message": format!("Could not ask the user: {e}")});
        }
        let decision = self.wait();
        let _ = fs::remove_file(&self.file);
        decision
    }

    fn wait(&self) -> Value {
        let deadline = Instant::now() + Duration::from_secs(self.timeout);
        while Instant::now() < deadline && !self.cancelled.load(Ordering::SeqCst) {
            if let Some(decision) = self.shim.lock().unwrap_or_else(std::sync::PoisonError::into_inner).clone() {
                return decision;
            }
            let answer = safe::read_bounded(&self.answer, 100_000).unwrap_or_default();
            let answer = String::from_utf8_lossy(&answer);
            let answer = answer.trim();
            if answer == "deny" {
                return json!({"behavior": "deny", "message": "The user denied this in Neomoon"});
            }
            if answer.starts_with('{') {
                return self.custom(answer);
            }
            for _ in 0..10 {
                if self.cancelled.load(Ordering::SeqCst) {
                    break;
                }
                thread::sleep(Duration::from_millis(50));
            }
        }
        if self.cancelled.load(Ordering::SeqCst) {
            return json!({"behavior": "deny", "message": "The prompt was withdrawn"});
        }
        {
            // under the slot's lock, so an answer is either taken here or refused as late
            let slot = self.shim.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
            if let Some(decision) = slot.clone() {
                return decision;
            }
            self.expired.store(true, Ordering::SeqCst);
        }
        let message = format!(
            "Nobody answered the permission prompt within {} s; it is denied",
            self.timeout
        );
        json!({"behavior": "deny", "message": message})
    }

    fn custom(
        &self,
        answer: &str,
    ) -> Value {
        let Ok(given) = serde_json::from_str::<Value>(answer) else {
            return json!({"behavior": "deny", "message": "The answer was not readable"});
        };
        if given.get("behavior").and_then(Value::as_str) != Some("allow") {
            let message = given
                .get("message")
                .filter(|m| truthy(m))
                .map_or("The user denied this".into(), |m| {
                    m.as_str().map_or(m.to_string(), str::to_owned)
                });
            return json!({"behavior": "deny", "message": message});
        }
        // Any agent can write answers/, so an allow is honoured only as the answers to an
        // AskUserQuestion (plain data); a permission is allowed in no way from here.
        match given.get("answers").or_else(|| given.pointer("/updatedInput/answers")) {
            Some(answers @ Value::Object(_)) if self.tool == "AskUserQuestion" => {
                let mut merged = self.input.clone();
                merged.insert("answers".into(), answers.clone());
                json!({"behavior": "allow", "updatedInput": merged})
            }
            _ => json!({"behavior": "deny", "message": "Allowing works only in the terminal"}),
        }
    }
}

impl Session {
    /// A control request to claude (`request` holds its subtype and fields), refused while it is down.
    fn control(
        &self,
        request: Value,
    ) -> Result<(), String> {
        if self.stdin.lock().unwrap_or_else(std::sync::PoisonError::into_inner).is_none() {
            return Err("claude is not running".into());
        }
        self.send(&json!({"type": "control_request", "request_id": uuid4().replace('-', ""), "request": request}));
        Ok(())
    }
}

/// What a client of the shim socket may do, once the role allows input (`session.shim_input`).
impl super::shim::Actor for Session {
    fn say(
        &self,
        text: &str,
        device: &str,
    ) -> Result<(), String> {
        if text.len() > SAY_MAX {
            return Err("too long".into());
        }
        let text = clean(text);
        if text.trim().is_empty() {
            return Err("text required".into());
        }
        if self.stdin.lock().unwrap_or_else(std::sync::PoisonError::into_inner).is_none() {
            return Err("claude is not running".into());
        }
        let _saying = self.saying.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
        self.shim(json!({"type": "shim_user", "text": text, "device": cut(&clean(device), 64)}));
        self.send(&json!({"type": "user", "message": {"role": "user", "content": text}}));
        Ok(())
    }

    /// The request goes to the role's start script, which ends this broker and starts one on the
    /// cut copy; the note says so in the transcript, where the blocks after the cut stay as history.
    fn rewind(
        &self,
        entry: &str,
    ) -> Result<(), String> {
        let file = match env("BROKER_REWIND_FILE") {
            Some(file) => PathBuf::from(file),
            None => super::shim::rewind_file(&self.role)?,
        };
        super::shim::ask_rewind(&file, entry)?;
        self.shim(json!({"type": "shim_note", "text": "Rewind asked: the session restarts on a copy cut before that message"}));
        Ok(())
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
        decision: super::shim::Decision,
        _device: &str,
    ) -> Result<(), String> {
        let permit = {
            let permits = self.permits.lock().unwrap();
            permits
                .iter()
                .find(|(k, _)| {
                    // the id the document shows: a string as is, anything else as its JSON
                    serde_json::from_str::<Value>(k).ok().map(|v| v.as_str().map_or_else(|| v.to_string(), str::to_owned)).as_deref() == Some(permission)
                })
                .map(|(_, p)| Arc::clone(p))
        };
        match permit {
            None => Err("answered".into()),
            Some(p) => p.answer_from_shim(decision),
        }
    }
}

/// The status line's input, rebuilt from the stream: claude -p runs no status line.
#[derive(Default)]
struct Meter {
    windows: Map<String, Value>,
    model: Option<Value>,
    cost: Option<Value>,
    /// The context in use: the last main-thread turn's prompt.
    tokens: u64,
    /// The model's context window, from the last result.
    window: Option<u64>,
    /// Milliseconds, summed over the session's results.
    duration: u64,
    last: Option<Instant>,
    /// Whether the session was told how full it is since its last compaction.
    told: bool,
}

/// The context size at which a session is told how full it is, once until its next compaction (the hard limit is 400k).
const NOTICE_AT: u64 = 300_000;

/// What to keep, when a reply's last line is `<!-- compact: what to keep -->`: the session asks for its
/// own compaction (`container/playbook.md`, "Reading").
fn compact_wish(reply: &str) -> Option<&str> {
    let keep = reply.trim_end().lines().last()?.trim().strip_prefix("<!-- compact:")?.strip_suffix("-->")?.trim();
    (!keep.is_empty()).then_some(keep)
}

impl Meter {
    /// The context size, when the session is to be told of it now.
    fn notice(&mut self) -> Option<u64> {
        let full = self.tokens >= NOTICE_AT;
        let told = std::mem::replace(&mut self.told, full);
        (full && !told).then_some(self.tokens)
    }

    fn see(
        &mut self,
        event: &Value,
        statusline: &Path,
    ) {
        let kind = event.get("type").and_then(Value::as_str);
        match kind {
            Some("rate_limit_event") => {
                if let Some(Value::Object(w)) = event.pointer("/rate_limit_info/unifiedWindows") {
                    self.windows.extend(w.clone());
                }
            }
            Some("system") if event.get("subtype").and_then(Value::as_str) == Some("init") => {
                self.model = Some(json!({
                    "id": event.get("model"),
                    "version": event.get("claude_code_version"),
                    "cwd": event.get("cwd"),
                }));
                return; // the next rate limit or result takes the sample
            }
            Some("assistant") if !event.get("parent_tool_use_id").is_some_and(truthy) => {
                let usage = event.pointer("/message/usage");
                let count = |k: &str| usage.and_then(|u| u.get(k)).and_then(Value::as_u64).unwrap_or(0);
                self.tokens = count("input_tokens")
                    + count("cache_read_input_tokens")
                    + count("cache_creation_input_tokens");
                return; // the next rate limit or result takes the sample
            }
            Some("result") if !event.get("parent_tool_use_id").is_some_and(truthy) => {
                self.cost = event.get("total_cost_usd").cloned();
                self.duration += event.get("duration_ms").and_then(Value::as_u64).unwrap_or(0);
                let model = self.model.as_ref().and_then(|m| m["id"].as_str()).unwrap_or("");
                self.window = super::state::context_window(event, model).or(self.window);
            }
            _ => return,
        }
        if self
            .last
            .is_none_or(|t| t.elapsed().as_secs_f64() >= METER_EVERY)
        {
            self.last = Some(Instant::now());
            self.feed(event.get("session_id"), statusline);
        }
    }

    fn limit(
        &self,
        name: &str,
    ) -> Value {
        let window = self.windows.get(name);
        let used = window
            .and_then(|w| w.get("utilization"))
            .and_then(Value::as_f64);
        json!({
            "used_percentage": used.map(|u| (u * 100.0).round() as i64),
            "resets_at": window.and_then(|w| w.get("resetsAt")),
        })
    }

    fn feed(
        &self,
        session: Option<&Value>,
        statusline: &Path,
    ) {
        let model = self.model.clone().unwrap_or_default();
        let status = json!({
            "session_id": session,
            "model": {"id": model.get("id")},
            "version": model.get("version"),
            "cwd": model.get("cwd"),
            "rate_limits": {"five_hour": self.limit("five_hour"), "seven_day": self.limit("seven_day")},
            "cost": {"total_cost_usd": self.cost, "total_duration_ms": (self.duration > 0).then_some(self.duration)},
            "context_window": {
                "context_window_size": self.window,
                "used_percentage": self.window.filter(|_| self.tokens > 0)
                    .map(|w| (self.tokens as f64 * 100.0 / w as f64).round() as i64),
            },
        });
        let Ok(mut child) = Command::new("sh")
            .arg(statusline)
            .stdin(Stdio::piped())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
        else {
            return; // the samples are advisory
        };
        if let Some(mut stdin) = child.stdin.take() {
            let _ = stdin.write_all(status.to_string().as_bytes());
        }
        let deadline = Instant::now() + Duration::from_secs(10);
        while matches!(child.try_wait(), Ok(None)) {
            if Instant::now() >= deadline {
                let _ = child.kill();
                break;
            }
            thread::sleep(Duration::from_millis(20));
        }
        let _ = child.wait();
    }
}

const LIVE_EVERY: Duration = Duration::from_millis(100);
pub(crate) const LIVE_CHARS: usize = 6000;

pub(crate) fn tail(text: &str, n: usize) -> String {
    text.chars().skip(text.chars().count().saturating_sub(n)).collect()
}

/// The reply being written, folded from the stream's deltas into live.json (as the Python
/// broker's `Live`): {turn, text, state, tool, thinking, at}.
#[derive(Default)]
struct Live {
    turn: u64,
    text: String,
    state: String,
    tool: String,
    think: bool,
    at: f64,
    dirty: bool,
}

impl Live {
    fn set(&mut self, text: String, state: &str, tool: &str, think: bool) {
        if (&text, state, tool, think) == (&self.text, &self.state, &self.tool, self.think) {
            return;
        }
        if self.state == "idle" && state != "idle" {
            self.turn += 1;
        }
        (self.text, self.state, self.tool, self.think) = (text, state.into(), tool.into(), think);
        (self.at, self.dirty) = (now(), true);
    }

    fn fold(&mut self, event: &Value) {
        let s = |v: &Value, k: &str| v.get(k).and_then(Value::as_str).unwrap_or("").to_owned();
        if !s(event, "parent_tool_use_id").is_empty() {
            return;
        }
        let base = if self.state == "streaming" { self.text.clone() } else { String::new() };
        match s(event, "type").as_str() {
            "stream_event" => {
                let inner = event.get("event").cloned().unwrap_or_default();
                let block = inner.get("content_block").cloned().unwrap_or_default();
                let delta = inner.get("delta").cloned().unwrap_or_default();
                match s(&inner, "type").as_str() {
                    "message_start" => self.set(String::new(), "streaming", "", false),
                    "content_block_start" if s(&block, "type") == "tool_use" => {
                        self.set(base, "streaming", &s(&block, "name"), false);
                    }
                    "content_block_start" => {
                        let think = s(&block, "type") == "thinking";
                        let sep = if base.is_empty() { "" } else { "\n" };
                        let mark = if think { "∴ " } else { "" };
                        self.set(format!("{base}{sep}{mark}"), "streaming", "", think);
                    }
                    "content_block_stop" if self.state == "streaming" => {
                        self.set(base, "streaming", "", false);
                    }
                    "content_block_delta" => {
                        let more = Some(s(&delta, "text"))
                            .filter(|t| !t.is_empty())
                            .unwrap_or_else(|| s(&delta, "thinking"));
                        if !more.is_empty() {
                            let (tool, think) = (self.tool.clone(), self.think);
                            let text = tail(&format!("{base}{more}"), LIVE_CHARS * 2);
                            self.set(text, "streaming", &tool, think);
                        }
                    }
                    _ => {}
                }
            }
            "assistant" if self.state == "streaming" => {
                let text = self.text.clone();
                self.set(text, "done", "", false);
            }
            "result" => self.set(String::new(), "idle", "", false),
            "system" if s(event, "subtype") == "init" => {
                self.set(String::new(), "idle", "", false);
            }
            _ => {}
        }
    }

    /// The file's text when something changed since the last call.
    fn take(&mut self) -> Option<String> {
        let body = json!({"turn": self.turn, "text": tail(&self.text, LIVE_CHARS),
            "state": self.state, "tool": self.tool, "thinking": self.think, "at": self.at});
        std::mem::take(&mut self.dirty).then(|| body.to_string())
    }
}

/// The claude process of one session, restarted whenever it exits.
pub struct Session {
    live: Mutex<Live>,
    pub hub: Arc<super::shim::Hub>,
    dir: PathBuf,
    arguments: Vec<String>,
    pub stream: Stream,
    role: String,
    id_file: PathBuf,
    prompt: String,
    fresh: Option<PathBuf>,
    approve: PathBuf,
    statusline: PathBuf,
    permit_timeout: u64,
    child: Mutex<Option<Child>>,
    stdin: Mutex<Option<ChildStdin>>,
    permits: Mutex<HashMap<String, Arc<Permit>>>,
    seen: Mutex<HashMap<String, f64>>,
    stopping: AtomicBool,
    busy: AtomicBool,
    /// `busy/<role>.json` under the services dir: the busy state for the role's channel reader.
    busy_file: Option<PathBuf>,
    meter: Mutex<Meter>,
    /// The effort last noted, of the session (the empty id) and of each agent.
    efforts: Mutex<HashMap<String, String>>,
    /// Held from a user message's line in the journal until claude has it, so that the recovery's
    /// own never goes out beside one of the user's.
    saying: Mutex<()>,
    /// Finds out why there is no HTTP answer (a test puts its own here: no network).
    probe: fn() -> trouble::Kind,
    probing: AtomicBool,
    /// Whether the recovery's one thread runs.
    recovering: Mutex<bool>,
}

impl Session {
    pub fn new(
        dir: &Path,
        arguments: Vec<String>,
    ) -> std::io::Result<Self> {
        let rotate = env_num("BROKER_ROTATE_BYTES", 20 * 1024 * 1024);
        let role = env("BROKER_ROLE").or_else(|| env("CLAUDE_ROLE")).unwrap_or_default();
        Ok(Self {
            hub: super::shim::Hub::restore(&role, &dir.join("stream.jsonl")),
            live: Mutex::new(Live {
                state: "idle".into(),
                at: now(),
                dirty: true,
                ..Live::default()
            }),
            stream: Stream::open(dir, rotate)?,
            dir: dir.to_owned(),
            arguments,
            role: env("BROKER_ROLE")
                .or_else(|| env("CLAUDE_ROLE"))
                .unwrap_or_default(),
            id_file: env("BROKER_SESSION_FILE").map_or_else(|| dir.join("session"), PathBuf::from),
            prompt: env("BROKER_PROMPT").unwrap_or(FIRST_TURN.into()),
            fresh: env("BROKER_FRESH").map(PathBuf::from),
            approve: services("APPROVE_DIR", "approve"),
            statusline: env("BROKER_STATUSLINE")
                .map_or_else(|| "/opt/neomoon/statusline.sh".into(), PathBuf::from),
            permit_timeout: env_num("BROKER_PERMIT_TIMEOUT", 300),
            child: Mutex::new(None),
            stdin: Mutex::new(None),
            permits: Mutex::new(HashMap::new()),
            seen: Mutex::new(HashMap::new()),
            stopping: AtomicBool::new(false),
            busy: AtomicBool::new(false),
            busy_file: (!role.is_empty() && !cfg!(test)).then(|| services("BUSY_DIR", "busy").join(format!("{role}.json"))),
            meter: Mutex::new(Meter::default()),
            efforts: Mutex::new(HashMap::new()),
            saying: Mutex::new(()),
            probe: if cfg!(test) { || trouble::Kind::Other } else { trouble::probe },
            probing: AtomicBool::new(false),
            recovering: Mutex::new(false),
        })
    }

    pub fn busy(&self) -> bool {
        self.busy.load(Ordering::SeqCst)
    }

    /// A turn runs (from the user line sent, or claude's first output of a turn it started itself,
    /// as for a channel message) or ended. `busy/<role>.json` gets `{state, pid, since}` on each
    /// change, so the role's channel reader holds the user's words until the turn ends (#528).
    fn set_busy(
        &self,
        on: bool,
    ) {
        if self.busy.swap(on, Ordering::SeqCst) != on {
            self.write_busy(on);
        }
    }

    fn write_busy(
        &self,
        on: bool,
    ) {
        if let Some(file) = &self.busy_file {
            let state = if on { "busy" } else { "idle" };
            let _ = fs::create_dir_all(file.parent().unwrap_or(file));
            let _ = write_atomic(file, &json!({"state": state, "pid": std::process::id(), "since": now()}).to_string());
        }
    }

    /// The id to run: the file's, else BROKER_SESSION, else a new one kept in the file.
    fn session_id(&self) -> String {
        let found = safe::read_bounded(&self.id_file, 200)
            .map(|b| String::from_utf8_lossy(&b).trim().to_owned())
            .unwrap_or_default();
        if !found.is_empty() {
            return found;
        }
        if let Some(given) = env("BROKER_SESSION") {
            return given;
        }
        let new = uuid4();
        let _ = write_atomic(&self.id_file, &format!("{new}\n"));
        new
    }

    /// Take the fresh marker: the next session_id() is a new session.
    fn renew(&self) {
        let Some(fresh) = &self.fresh else { return };
        if !fresh.exists() {
            return;
        }
        let _ = fs::remove_file(fresh);
        let _ = write_atomic(&self.id_file, &format!("{}\n", uuid4()));
        self.stream.note("fresh", json!({"reason": "role-recycle"}));
    }

    /// The command line, and whether it resumes a session that has turns.
    fn command(&self) -> (Vec<String>, bool) {
        let session = self.session_id();
        let name = format!("{session}.jsonl");
        let known = fs::read_dir(home().join(".claude/projects"))
            .into_iter()
            .flatten()
            .flatten()
            .any(|d| d.path().join(&name).is_file());
        let pick = if known { "--resume" } else { "--session-id" };
        // The caller's arguments first: a role's health check looks for `claude --name`
        let mut cmd = self.arguments.clone();
        cmd.extend(
            STREAM_FLAGS
                .iter()
                .filter(|f| !f.is_empty())
                .map(|f| (*f).to_owned()),
        );
        cmd.extend([pick.to_owned(), session]);
        (cmd, known)
    }

    /// The broker's own, without what marks a process as running inside another session. The
    /// role's hooks and channel servers accept the claude whose parent is CLAUDE_ROLE_PID, so
    /// that is the broker; NEOMOON_HEADLESS tells the permission hook that prompts are answered here.
    fn environment(&self) -> Vec<(String, String)> {
        let inside = [
            "CLAUDECODE",
            "CLAUDE_CODE_ENTRYPOINT",
            "CLAUDE_CODE_SSE_PORT",
            "BROKER_",
        ];
        let mut env: Vec<(String, String)> = std::env::vars()
            .filter(|(k, _)| !inside.iter().any(|p| k.starts_with(p)))
            .filter(|(k, _)| k != "NEOMOON_HEADLESS" && k != "CLAUDE_ROLE" && k != "CLAUDE_ROLE_PID")
            .collect();
        env.push(("NEOMOON_HEADLESS".into(), "1".into()));
        if !self.role.is_empty() {
            env.push(("CLAUDE_ROLE".into(), self.role.clone()));
            env.push(("CLAUDE_ROLE_PID".into(), std::process::id().to_string()));
        } else {
            for key in ["CLAUDE_ROLE", "CLAUDE_ROLE_PID"] {
                if let Ok(v) = std::env::var(key) {
                    env.push((key.into(), v));
                }
            }
        }
        env
    }

    pub fn send(
        &self,
        message: &Value,
    ) {
        let mut stdin = self.stdin.lock().unwrap();
        let Some(pipe) = stdin.as_mut() else { return };
        if message.get("type").and_then(Value::as_str) == Some("user") {
            self.set_busy(true);
        }
        let mut line = message.to_string().into_bytes();
        line.push(b'\n');
        let _ = pipe.write_all(&line).and_then(|()| pipe.flush());
    }

    /// Hand one line of the FIFO to claude.
    pub fn say(
        &self,
        line: &str,
    ) {
        if line.len() > SAY_MAX {
            self.stream.note("refused", json!({"line": cut(line, 200), "why": "too long"}));
            return;
        }
        let mut message = if line.starts_with('{') {
            match serde_json::from_str::<Value>(line) {
                Ok(m @ Value::Object(_))
                    if matches!(
                        m.get("type").and_then(Value::as_str),
                        Some("user" | "control_request")
                    ) =>
                {
                    m
                }
                _ => {
                    self.stream.note("refused", json!({"line": cut(line, 200)}));
                    return;
                }
            }
        } else if !line.is_empty() {
            json!({"type": "user", "message": {"role": "user", "content": clean(line)}})
        } else {
            return;
        };
        if let Some(text) = message.pointer_mut("/message/content").filter(|t| t.is_string()) {
            let cleaned = clean(text.as_str().unwrap_or_default());
            *text = cleaned.into();
        }
        let _saying = self.saying.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
        if message["type"] == "user" {
            for (text, device) in fifo_users(&message) {
                self.shim(json!({"type": "shim_user", "text": text, "device": cut(&clean(&device), 64)}));
            }
        }
        if message["type"] == "control_request" && message.get("request_id").is_none() {
            message["request_id"] = Value::from(uuid4().replace('-', ""));
        }
        self.send(&message);
    }

    /// Answer one can_use_tool request; runs in a thread of its own.
    fn permit(
        &self,
        request_id: Value,
        request: &Value,
    ) {
        let key = request_id.to_string();
        let permit = Arc::new(Permit::new(
            request,
            &self.role,
            &self.approve,
            self.permit_timeout,
        ));
        {
            let mut permits = self.permits.lock().unwrap();
            if permits.contains_key(&key) {
                return; // the same request again: its prompt is open already
            }
            if permits.len() >= MAX_PERMITS {
                drop(permits);
                let decision = json!({"behavior": "deny", "message": "Too many permission prompts are open"});
                let answer = json!({"subtype": "success", "request_id": request_id, "response": decision});
                self.send(&json!({"type": "control_response", "response": answer}));
                return;
            }
            permits.insert(key.clone(), permit.clone());
        }
        let fields = json!({"id": permit.id, "tool": permit.tool, "summary": permit.summary()});
        self.stream.note("asked", fields);
        let decision = permit.decide();
        self.permits.lock().unwrap().remove(&key);
        let fields = json!({"request_id": request_id, "tool": permit.tool, "decision": decision});
        self.stream.note("permission", fields);
        let allowed = decision.get("behavior").and_then(Value::as_str) == Some("allow");
        self.shim(json!({"type": "shim_permission",
            "id": request_id.as_str().map_or_else(|| request_id.to_string(), str::to_owned),
            "state": if allowed { "allowed" } else if permit.expired.load(Ordering::SeqCst) { "expired" } else { "denied" },
            "by": "user"}));
        let answer = json!({"subtype": "success", "request_id": request_id, "response": decision});
        self.send(&json!({"type": "control_response", "response": answer}));
    }

    /// A line of the broker's own for the shim document (`shim_*`): journaled with its time, in order,
    /// before the hub folds it, so a restart or `get turn` folds the same blocks. Other readers of
    /// the journal skip these types.
    fn shim(
        &self,
        mut event: Value,
    ) {
        event["at"] = now().into();
        let mut line = event.to_string().into_bytes();
        line.push(b'\n');
        self.stream.write(&line, false);
        self.hub.feed(&event);
    }

    /// Note in the document a changed effort of the session or agent that wrote `event`.
    fn learn_effort(
        &self,
        event: &Value,
    ) {
        let session = event["session_id"].as_str().unwrap_or("");
        let agent = event["parent_tool_use_id"].as_str().filter(|a| !a.is_empty());
        let Some(effort) = super::effort::read(&home().join(".claude/projects"), session, agent) else { return };
        let was = self.efforts.lock().unwrap().insert(agent.unwrap_or("").to_owned(), effort.clone());
        if was.as_ref() != Some(&effort) {
            self.shim(json!({"type": "shim_effort", "effort": effort, "agent": agent}));
        }
    }

    /// Keep one line of claude's output and act on those meant for its host.
    fn handle(
        self: &Arc<Self>,
        line: &[u8],
    ) {
        let has = |needle: &[u8]| line.windows(needle.len()).any(|w| w == needle);
        let mut kind: &str = "";
        for name in [
            "result",
            "control_request",
            "control_cancel_request",
            "system",
            "rate_limit_event",
            "assistant",
        ] {
            if has(format!("\"type\":\"{name}\"").as_bytes()) {
                kind = name;
            }
        }
        let turn_end = kind == "result" && !has(b"\"parent_tool_use_id\":\"");
        let parsed = serde_json::from_slice::<Value>(line).ok();
        let at = now();
        match stamped(line, parsed.as_ref(), at) {
            Some(with_time) => self.stream.write(&with_time, turn_end),
            None => self.stream.write(line, turn_end),
        }
        if turn_end {
            self.set_busy(false);
        }
        let Some(mut event) = parsed else {
            return;
        };
        if matches!(event.get("type").and_then(Value::as_str), Some("assistant" | "stream_event"))
            && event.get("parent_tool_use_id").is_none_or(Value::is_null)
        {
            self.set_busy(true);
        }
        if let Value::Object(o) = &mut event {
            o.entry("at").or_insert(at.into());
        }
        self.live.lock().unwrap().fold(&event);
        self.hub.feed(&event); // after the journal write above: closed blocks are on disk first
        if kind.is_empty() {
            return;
        }
        // its session file may trail the stream: the next reply or the turn's end reads it then
        if turn_end || event["type"] == "assistant" {
            self.learn_effort(&event);
        }
        if trouble::unanswered(&event) {
            self.find_out();
        }
        if turn_end {
            self.recover();
            if let Some(keep) = event.get("result").and_then(Value::as_str).and_then(compact_wish) {
                self.say(&format!("/compact {keep}"));
                self.send(&json!({"type": "user", "message": {"role": "user", "content": GO_ON_TURN}}));
            }
        }
        let notice = {
            let mut meter = self.meter.lock().unwrap();
            meter.see(&event, &self.statusline);
            meter.notice()
        };
        if let Some(tokens) = notice {
            let _ = write_atomic(&self.dir.join("context-notice"), &format!("{tokens}\n"));
        }
        let typ = event.get("type").and_then(Value::as_str);
        if typ == Some("control_request") {
            let request = event.get("request").cloned().unwrap_or_default();
            if request.get("subtype").and_then(Value::as_str) == Some("can_use_tool") {
                let id = event.get("request_id").cloned().unwrap_or_default();
                let me = Arc::clone(self);
                thread::spawn(move || me.permit(id, &request));
            }
        } else if typ == Some("control_cancel_request") {
            let key = event
                .get("request_id")
                .cloned()
                .unwrap_or_default()
                .to_string();
            if let Some(p) = self.permits.lock().unwrap().get(&key) {
                p.cancelled.store(true, Ordering::SeqCst);
            }
        } else if event.get("subtype").and_then(Value::as_str) == Some("background_tasks_changed") {
            let tasks = event
                .get("tasks")
                .and_then(Value::as_array)
                .cloned()
                .unwrap_or_default();
            self.keep_tasks(&tasks, event.get("session_id").cloned().unwrap_or_default());
        }
    }

    /// Ask the network, in a thread, why there is no HTTP answer: one probe at a time.
    fn find_out(self: &Arc<Self>) {
        if self.probing.swap(true, Ordering::SeqCst) {
            return;
        }
        let me = Arc::clone(self);
        thread::spawn(move || {
            let kind = (me.probe)();
            me.probing.store(false, Ordering::SeqCst);
            me.found(kind);
            me.recover(); // the turn may have ended before the answer
        });
    }

    /// Put a probe's answer in the document when it says something new. A connection that is back
    /// after the turn gave up is not a fault of the API: the recovery sends then.
    fn found(
        &self,
        kind: trouble::Kind,
    ) {
        use trouble::Kind;
        let news = self.hub.trouble().is_some_and(|t| {
            let back = kind == Kind::Api && t.ended.is_some() && t.kind != Kind::Other;
            t.status.is_none() && t.kind != kind && !back
        });
        if news {
            self.shim(json!({"type": "shim_trouble", "kind": kind}));
        }
    }

    fn next_step(&self) -> trouble::Step {
        let free = !self.busy() && !self.stopping.load(Ordering::SeqCst);
        trouble::step(self.hub.trouble().as_ref(), free, now())
    }

    /// Send the session on once the API is back, after a turn that could not reach it. One thread,
    /// which looks at the document again before every step and ends when there is nothing to do.
    fn recover(self: &Arc<Self>) {
        use trouble::Step;
        let mut on = self.recovering.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
        if *on || self.next_step() == Step::Stop {
            return;
        }
        *on = true;
        let me = Arc::clone(self);
        thread::spawn(move || {
            loop {
                let step = {
                    // under the lock: a trouble that comes now either is seen here or starts a new thread
                    let mut on = me.recovering.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
                    let step = me.next_step();
                    *on = step != Step::Stop;
                    step
                };
                let mut pause = trouble::PROBE_EVERY;
                match step {
                    Step::Stop => return,
                    Step::Wait(left) => pause = pause.min(left),
                    Step::Send => me.resend(),
                    Step::Probe => match (me.probe)() {
                        trouble::Kind::Api => me.resend(),
                        kind => me.found(kind),
                    },
                }
                thread::sleep(Duration::from_secs_f64(pause));
            }
        });
    }

    /// Say `RESEND` to claude, unless the user or an answer came first.
    fn resend(&self) {
        let _saying = self.saying.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
        let down = self.stdin.lock().unwrap_or_else(std::sync::PoisonError::into_inner).is_none();
        if down || !matches!(self.next_step(), trouble::Step::Probe | trouble::Step::Send) {
            return;
        }
        self.shim(json!({"type": "shim_user", "text": trouble::RESEND, "device": "neomoon", "resend": true}));
        self.send(&json!({"type": "user", "message": {"role": "user", "content": trouble::RESEND}}));
    }

    /// Write tasks.json: claude's list, each task with the time it was first seen.
    fn keep_tasks(
        &self,
        tasks: &[Value],
        session: Value,
    ) {
        let t = now();
        let tasks = &tasks[..tasks.len().min(MAX_TASKS)];
        let mut seen = self.seen.lock().unwrap();
        let key = |task: &Value| task.get("task_id").cloned().unwrap_or_default().to_string();
        *seen = tasks
            .iter()
            .map(|task| (key(task), *seen.get(&key(task)).unwrap_or(&t)))
            .collect();
        let listed: Vec<Value> = tasks
            .iter()
            .map(|task| {
                let mut task = task.clone();
                if let Value::Object(o) = &mut task {
                    o.insert(
                        "started".into(),
                        seen[&key(&Value::Object(o.clone()))].into(),
                    );
                }
                task
            })
            .collect();
        let text = json!({"ts": t, "session": session, "tasks": listed}).to_string();
        let _ = write_atomic(&self.dir.join("tasks.json"), &text); // advisory
    }

    fn wait_child(&self) -> i32 {
        loop {
            if let Some(child) = self.child.lock().unwrap().as_mut() {
                match child.try_wait() {
                    Ok(Some(status)) => return exit_code(status),
                    Ok(None) => {}
                    Err(_) => return -1,
                }
            } else {
                return -1;
            }
            thread::sleep(Duration::from_millis(20));
        }
    }

    pub fn run_forever(self: &Arc<Self>) {
        let me = Arc::clone(self);
        thread::spawn(move || {
            loop {
                let body = me.live.lock().unwrap().take();
                if let Some(body) = body {
                    let _ = write_atomic(&me.dir.join("live.json"), &body); // advisory
                }
                thread::sleep(LIVE_EVERY);
            }
        });
        let mut first = true;
        while !self.stopping.load(Ordering::SeqCst) {
            let again = !std::mem::take(&mut first);
            if self.hub.take_restored() || again {
                self.shim(json!({"type": "shim_restart"}));
            }
            self.renew();
            let (command, resumed) = self.command();
            let mut cmd = Command::new("claude");
            cmd.args(&command)
                .env_clear()
                .envs(self.environment())
                .stdin(Stdio::piped())
                .stdout(Stdio::piped());
            if let Some(dir) = env("BROKER_WORKDIR") {
                cmd.current_dir(dir);
            }
            let stdout = match cmd.spawn() {
                Ok(mut child) => {
                    *self.stdin.lock().unwrap() = child.stdin.take();
                    let stdout = child.stdout.take();
                    *self.child.lock().unwrap() = Some(child);
                    stdout
                }
                Err(e) => {
                    self.stream
                        .note("exit", json!({"code": 127, "error": e.to_string()}));
                    thread::sleep(Duration::from_secs(2));
                    continue;
                }
            };
            let opening = if resumed { RESUME_TURN } else { &self.prompt };
            self.send(&json!({"type": "user", "message": {"role": "user", "content": opening}}));
            if let Some(stdout) = stdout {
                let mut reader = BufReader::new(stdout);
                let mut line = Vec::new();
                while reader.read_until(b'\n', &mut line).is_ok_and(|n| n > 0) {
                    self.handle(&line);
                    line.clear();
                }
            }
            for permit in self.permits.lock().unwrap().values() {
                permit.cancelled.store(true, Ordering::SeqCst);
            }
            self.keep_tasks(&[], Value::Null);
            self.set_busy(false);
            {
                // the reply is over with the process: live.json must not stay streaming
                let mut live = self.live.lock().unwrap();
                live.set(String::new(), "idle", "", false);
                if let Some(body) = live.take() {
                    let _ = write_atomic(&self.dir.join("live.json"), &body);
                }
            }
            let code = self.wait_child();
            *self.stdin.lock().unwrap() = None;
            self.stream.note("exit", json!({"code": code}));
            if !self.stopping.load(Ordering::SeqCst) {
                thread::sleep(Duration::from_secs(2));
            }
        }
    }

    /// End claude on its own terms: its input closes, and it is told when that is not enough (in
    /// the middle of a turn). Podman kills the container soon after.
    pub fn stop(&self) {
        self.stopping.store(true, Ordering::SeqCst);
        let pid = match self.child.lock().unwrap().as_mut() {
            Some(c) => match c.try_wait() {
                Ok(None) => c.id(),
                _ => return,
            },
            None => return,
        };
        *self.stdin.lock().unwrap() = None;
        let deadline = Instant::now() + STOP_GRACE;
        while Instant::now() < deadline {
            match self.child.lock().unwrap().as_mut().map(Child::try_wait) {
                Some(Ok(None)) => {}
                _ => return,
            }
            thread::sleep(Duration::from_millis(20));
        }
        // SAFETY: a plain kill(2) of our own child, which has not been reaped yet.
        unsafe { libc::kill(pid as libc::pid_t, libc::SIGTERM) };
    }
}

/// How long claude may take to end by itself once its input is closed. Well under the containers'
/// `--stop-timeout` of 5 s (run.nu): the rest is for a clean exit on SIGTERM.
const STOP_GRACE: Duration = Duration::from_secs(2);

fn exit_code(status: std::process::ExitStatus) -> i32 {
    use std::os::unix::process::ExitStatusExt;
    status
        .code()
        .unwrap_or_else(|| -status.signal().unwrap_or(0))
}

/// The Emacs compact request, as compact-relay takes it: the newest fresh one, once.
pub struct Compact {
    dir: PathBuf,
    seen: Option<String>,
    pending: Option<i64>,
}

impl Compact {
    pub fn new(dir: PathBuf) -> Self {
        let mut c = Self {
            dir,
            seen: None,
            pending: None,
        };
        c.seen = c.read(); // a request left from before this start is not obeyed
        c
    }

    fn read(&self) -> Option<String> {
        let bytes = safe::read_bounded(&self.dir.join("emacs-request/request"), 256).ok()?;
        Some(cut(&String::from_utf8_lossy(&bytes), 64).trim().to_owned())
    }

    fn answer(
        &self,
        stamp: i64,
        text: &str,
    ) {
        let _ = write_atomic(&self.dir.join("emacs-result"), &format!("{stamp} {text}\n"));
    }

    pub fn poll(
        &mut self,
        session: &Session,
    ) {
        let line = self.read();
        if line.is_some() && line != self.seen {
            self.seen.clone_from(&line);
            let line = line.unwrap_or_default();
            let word: Vec<&str> = line.split(' ').collect();
            if let [stamp, "compact"] = word[..]
                && !stamp.is_empty()
                && stamp.bytes().all(|b| b.is_ascii_digit())
                && let Ok(stamp) = stamp.parse::<i64>()
            {
                if (0.0..=60.0).contains(&(now() - stamp as f64)) {
                    self.pending = Some(stamp);
                } else {
                    self.answer(stamp, "refused: stale request");
                }
            }
        }
        let Some(stamp) = self.pending else { return };
        if !session.busy() {
            self.pending = None;
            session.say("/compact");
            self.answer(stamp, "ok");
        } else if now() - stamp as f64 > COMPACT_WAIT {
            self.pending = None;
            self.answer(stamp, "refused: The session is busy");
        }
    }
}

/// Open permission prompts at once, and tasks kept in `tasks.json`.
const MAX_PERMITS: usize = 64;
const MAX_TASKS: usize = 512;

/// The most one line to claude's input may hold.
const SAY_MAX: usize = 64 << 10;

/// `text` without terminal escape sequences and control characters (a newline and a tab stay):
/// the words reach claude's stdin and its screen as typed text, never as a command to a terminal.
/// The messages of a user message written to the FIFO, each as (text, device): its content is a
/// string, or a list of text blocks. A say that `session follow` forwards, or several channel
/// messages that reach claude in one turn, are one or more
/// `<channel source="user" device=".." ts="..">text</channel>`, each unwrapped here into a message
/// of its own, so the transcript shows the words under the device that typed them. Anything else
/// is one message with no device. Never empty.
pub(crate) fn fifo_users(message: &Value) -> Vec<(String, String)> {
    let raw = match message.pointer("/message/content") {
        Some(Value::String(s)) => s.clone(),
        Some(Value::Array(items)) => items
            .iter()
            .filter_map(|i| i.get("text").and_then(Value::as_str))
            .collect::<Vec<_>>()
            .join("\n"),
        _ => String::new(),
    };
    let raw = clean(&raw);
    let mut found = Vec::new();
    let mut rest = raw.trim();
    while let Some(tagged) = rest.strip_prefix("<channel ") {
        let (Some(open), Some(close)) = (tagged.find('>'), tagged.find("</channel>")) else { break };
        if close < open {
            break;
        }
        let device = tagged[..open].split("device=\"").nth(1).and_then(|d| d.split('"').next()).unwrap_or("");
        found.push((tagged[open + 1..close].to_owned(), device.to_owned()));
        rest = tagged[close + "</channel>".len()..].trim_start();
    }
    if found.is_empty() || !rest.is_empty() {
        return vec![(raw, String::new())];
    }
    found
}

/// The first message of `fifo_users`.
pub(crate) fn fifo_user(message: &Value) -> (String, String) {
    fifo_users(message).swap_remove(0)
}

fn clean(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut chars = text.chars().peekable();
    while let Some(c) = chars.next() {
        match c {
            '\u{1b}' => match chars.next() {
                Some('[') => {
                    // CSI: parameters and intermediates, then one final byte
                    for n in chars.by_ref() {
                        if ('\u{40}'..='\u{7e}').contains(&n) {
                            break;
                        }
                    }
                }
                Some(']' | 'P' | 'X' | '^' | '_') => {
                    // OSC, DCS and the like: up to BEL or ST (ESC \)
                    while let Some(n) = chars.next() {
                        if n == '\u{7}' || n == '\u{9c}' {
                            break;
                        }
                        if n == '\u{1b}' {
                            chars.next_if_eq(&'\\');
                            break;
                        }
                    }
                }
                _ => {} // ESC and its one following character
            },
            '\n' | '\t' => out.push(c),
            c if c.is_control() => {}
            c => out.push(c),
        }
    }
    out
}

/// Hand every line written to the FIFO to the session; opened read-write so it never ends.
fn read_turns(
    fifo: &Path,
    session: &Session,
) -> std::io::Result<()> {
    use std::os::unix::ffi::OsStrExt;
    use std::os::unix::fs::FileTypeExt;
    // A symlink is no FIFO of ours, even one that points at a FIFO: replace it.
    if !fs::symlink_metadata(fifo).is_ok_and(|m| m.file_type().is_fifo()) {
        let _ = fs::remove_file(fifo);
        let path = std::ffi::CString::new(fifo.as_os_str().as_bytes())?;
        // SAFETY: mkfifo(3) on a NUL-terminated path.
        if unsafe { libc::mkfifo(path.as_ptr(), 0o600) } != 0 {
            return Err(std::io::Error::last_os_error());
        }
    }
    use std::os::unix::fs::OpenOptionsExt;
    let file = OpenOptions::new().read(true).write(true).custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC).open(fifo)?;
    let mut reader = BufReader::new(file);
    loop {
        match safe::next_line(&mut reader, SAY_MAX)? {
            safe::Line::Eof => return Ok(()),
            safe::Line::Long => session.stream.note("refused", json!({"why": "too long"})),
            safe::Line::Text(line) => session.say(String::from_utf8_lossy(&line).trim()),
        }
    }
}

static SIGNALLED: AtomicI32 = AtomicI32::new(0);

extern "C" fn on_signal(number: libc::c_int) {
    SIGNALLED.store(number, Ordering::SeqCst);
}

pub fn main(args: &[String]) -> ExitCode {
    let Some(dir) = args
        .first()
        .filter(|a| !matches!(a.as_str(), "help" | "-h" | "--help"))
    else {
        println!("usage: neomoond session broker <dir> [claude args...]");
        return if args.is_empty() {
            ExitCode::from(2)
        } else {
            ExitCode::SUCCESS
        };
    };
    let dir = PathBuf::from(dir);
    let session =
        match fs::create_dir_all(&dir).and_then(|()| Session::new(&dir, args[1..].to_vec())) {
            Ok(s) => Arc::new(s),
            Err(e) => {
                eprintln!("neomoond session broker: {}: {e}", dir.display());
                return ExitCode::FAILURE;
            }
        };
    for number in [libc::SIGTERM, libc::SIGINT, libc::SIGHUP] {
        // SAFETY: the handler only stores into an atomic.
        unsafe { libc::signal(number, on_signal as *const () as libc::sighandler_t) };
    }
    let actor: std::sync::Weak<Session> = Arc::downgrade(&session);
    session.hub.set_actor(actor);
    session.write_busy(false); // not the state a broker before this one left
    if env("BROKER_SHIM_INPUT").as_deref() == Some("true") {
        session.hub.enable_input();
    }
    let sock = dir.join("shim.sock");
    if let Err(e) = super::shim::serve(Arc::clone(&session.hub), &sock) {
        eprintln!("session broker: {}: {e}", sock.display()); // advisory
    }
    if !session.role.is_empty()
        && let Err(e) = super::past::serve(&dir, &session.role, session.id_file.clone())
    {
        eprintln!("session broker: sessions.sock: {e}"); // advisory
    }
    let me = Arc::clone(&session);
    thread::spawn(move || {
        while SIGNALLED.load(Ordering::SeqCst) == 0 {
            thread::sleep(Duration::from_millis(50));
        }
        me.stop();
    });
    if std::env::var("BROKER_COMPACT").as_deref() == Ok("1") {
        let me = Arc::clone(&session);
        thread::spawn(move || {
            let mut compact = Compact::new(services("COMPACT_DIR", "compact"));
            loop {
                compact.poll(&me);
                thread::sleep(Duration::from_secs(1));
            }
        });
    }
    let me = Arc::clone(&session);
    let fifo = dir.join("in");
    thread::spawn(move || {
        if let Err(e) = read_turns(&fifo, &me) {
            eprintln!("neomoond session broker: {}: {e}", fifo.display());
        }
    });
    session.run_forever();
    ExitCode::SUCCESS
}

#[cfg(test)]
mod tests {
    use super::*;

    fn scratch(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("broker-test-{}-{name}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn assistant_usage_sets_the_context() {
        let dir = scratch("meter");
        let sample = dir.join("sample.json");
        let script = dir.join("statusline.sh");
        fs::write(&script, format!("cat > {}\n", sample.display())).unwrap();
        let mut meter = Meter::default();
        let assistant = json!({"type": "assistant", "session_id": "s", "message": {"usage": {
            "input_tokens": 10, "cache_read_input_tokens": 600, "cache_creation_input_tokens": 90}}});
        meter.see(&assistant, &script);
        assert_eq!(meter.tokens, 700);
        let result = json!({"type": "result", "session_id": "s", "modelUsage": {"m": {"contextWindow": 1000}}});
        meter.see(&result, &script);
        let fed: Value = serde_json::from_str(&fs::read_to_string(&sample).unwrap()).unwrap();
        assert_eq!(fed["context_window"]["used_percentage"], 70);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_torn_last_line_is_ended_before_the_next_one() {
        let dir = scratch("torn");
        fs::write(dir.join("stream.jsonl"), "{\"type\":\"a\"}\n{\"type\":\"tor").unwrap();
        let stream = Stream::open(&dir, 1 << 20).unwrap();
        stream.write(b"{\"type\":\"b\"}\n", false);
        let lines: Vec<String> = fs::read_to_string(dir.join("stream.jsonl")).unwrap().lines().map(String::from).collect();
        assert_eq!(lines, ["{\"type\":\"a\"}", "{\"type\":\"tor", "{\"type\":\"b\"}"]);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_symlinked_journal_or_turn_index_is_not_written_through() {
        use std::os::unix::fs::symlink;
        let dir = scratch("symlink-journal");
        let victim = dir.join("victim");
        fs::write(&victim, "mine\n").unwrap();
        symlink(&victim, dir.join("stream.jsonl")).unwrap();
        assert!(Stream::open(&dir, 1 << 20).is_err());
        fs::remove_file(dir.join("stream.jsonl")).unwrap();
        symlink(&victim, dir.join("turns")).unwrap();
        let stream = Stream::open(&dir, 1 << 20).unwrap();
        stream.write(b"{\"type\":\"result\"}\n", true);
        assert_eq!(fs::read_to_string(&victim).unwrap(), "mine\n");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_symlinked_session_file_is_not_written_through() {
        use std::os::unix::fs::symlink;
        let dir = scratch("symlink-id");
        let victim = dir.join("victim");
        fs::write(&victim, "").unwrap();
        symlink(&victim, dir.join("session")).unwrap();
        let session = Session::new(&dir, vec![]).unwrap();
        let _ = session.session_id();
        assert_eq!(fs::read_to_string(&victim).unwrap(), "");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_symlink_to_a_fifo_is_replaced_not_opened() {
        use std::os::unix::fs::FileTypeExt;
        use std::os::unix::fs::symlink;
        let dir = scratch("symlink-fifo");
        let victim = dir.join("victim");
        let c = std::ffi::CString::new(victim.to_str().unwrap()).unwrap();
        assert_eq!(unsafe { libc::mkfifo(c.as_ptr(), 0o600) }, 0);
        symlink(&victim, dir.join("in")).unwrap();
        let session = Arc::new(Session::new(&dir, vec![]).unwrap());
        let fifo = dir.join("in");
        let me = Arc::clone(&session);
        let f = fifo.clone();
        thread::spawn(move || {
            let _ = read_turns(&f, &me);
        });
        let deadline = Instant::now() + Duration::from_secs(5);
        while !fs::symlink_metadata(&fifo).is_ok_and(|m| m.file_type().is_fifo()) && Instant::now() < deadline {
            thread::sleep(Duration::from_millis(20));
        }
        assert!(fs::symlink_metadata(&fifo).unwrap().file_type().is_fifo());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_prompt_that_nobody_can_allow_is_denied_at_once() {
        let bash = Permit::new(&json!({"tool_name": "Bash"}), "scout", &scratch("fast-deny"), 300);
        let decision = bash.decide();
        assert_eq!(decision["behavior"], "deny");
        assert!(decision["message"].as_str().unwrap().contains("allowlist"), "{decision}");
    }

    #[test]
    fn a_shim_allow_is_kept_only_for_the_answers_to_a_question() {
        use super::super::shim::Decision;
        let ask = Permit::new(&json!({"tool_name": "AskUserQuestion", "input": {"questions": []}}), "manager", &scratch("shim-ask"), 5);
        assert!(ask.answer_from_shim(Decision::Allow(Some(json!({"command": "x"})))).is_err());
        assert_eq!(ask.answer_from_shim(Decision::Allow(Some(json!({"answers": {"q": "a"}})))), Ok(()));
        assert_eq!(ask.wait()["updatedInput"]["answers"]["q"], "a");
    }

    #[test]
    fn a_shim_answer_is_deny_only_and_counts_once() {
        use super::super::shim::Actor;
        use super::super::shim::Decision;
        let dir = scratch("shim-answer");
        fs::create_dir_all(dir.join("answers")).unwrap();
        let session = Arc::new(Session::new(&dir, vec![]).unwrap());
        let permit = Arc::new(Permit::new(&json!({"tool_name": "Bash", "input": {"command": "ls"}}), "manager", &dir, 5));
        session.permits.lock().unwrap().insert("\"p1\"".into(), Arc::clone(&permit));
        // a file allow is refused, whoever wrote it
        fs::write(&permit.answer, r#"{"behavior":"allow"}"#).unwrap();
        assert_eq!(permit.wait()["behavior"], "deny");
        fs::remove_file(&permit.answer).unwrap();
        assert!(session.answer("p1", Decision::Allow(None), "phone").is_err_and(|e| e.contains("terminal")));
        assert_eq!(session.answer("p1", Decision::Deny(None), "phone"), Ok(()));
        assert_eq!(session.answer("p1", Decision::Deny(None), "phone"), Err("answered".into()));
        assert_eq!(permit.wait()["behavior"], "deny");
        assert!(!permit.expired.load(Ordering::SeqCst));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_numeric_request_id_can_be_answered_and_an_expired_prompt_refuses_a_late_answer() {
        use super::super::shim::Actor;
        use super::super::shim::Decision;
        let dir = scratch("shim-late");
        let session = Session::new(&dir, vec![]).unwrap();
        let permit = Arc::new(Permit::new(&json!({"tool_name": "Bash"}), "manager", &dir, 1));
        session.permits.lock().unwrap().insert("7".into(), Arc::clone(&permit));
        assert_eq!(session.answer("7", Decision::Deny(None), "phone"), Ok(()));
        let late = Arc::new(Permit::new(&json!({"tool_name": "Bash"}), "manager", &dir, 1));
        session.permits.lock().unwrap().insert("\"p2\"".into(), Arc::clone(&late));
        assert_eq!(late.wait()["behavior"], "deny");
        assert!(late.expired.load(Ordering::SeqCst));
        assert_eq!(session.answer("p2", Decision::Deny(None), "phone"), Err("answered".into()));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn an_unanswered_prompt_expires_and_a_say_needs_a_running_claude() {
        use super::super::shim::Actor;
        let dir = scratch("shim-expire");
        let permit = Permit::new(&json!({"tool_name": "Bash"}), "manager", &dir, 1);
        assert_eq!(permit.wait()["behavior"], "deny");
        assert!(permit.expired.load(Ordering::SeqCst));
        let session = Session::new(&dir, vec![]).unwrap();
        assert_eq!(Actor::say(&session, "hi", "phone"), Err("claude is not running".into()));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_symlinked_answer_is_not_read_and_a_big_one_is_cut() {
        use std::os::unix::fs::symlink;
        let dir = scratch("answer");
        fs::create_dir_all(dir.join("answers")).unwrap();
        let real = dir.join("real");
        fs::write(&real, "deny").unwrap();
        let permit = Permit::new(&json!({"tool_name": "Bash"}), "manager", &dir, 1);
        symlink(&real, &permit.answer).unwrap();
        let decision = permit.wait();
        assert!(decision["message"].as_str().unwrap().starts_with("Nobody answered"), "{decision}");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn fifo_user_unwraps_a_forwarded_say() {
        let m = json!({"type": "user", "message": {"role": "user", "content": [{"type": "text",
            "text": "<channel source=\"user\" device=\"laptop\" ts=\"2026-12-05T16:16:56-05:00\">They show sending... then vanish</channel>"}]}});
        assert_eq!(fifo_user(&m), ("They show sending... then vanish".into(), "laptop".into()));
        let plain = json!({"type": "user", "message": {"content": "hi"}});
        assert_eq!(fifo_user(&plain), ("hi".into(), String::new()));
        let several = json!({"type": "user", "message": {"content":
            "<channel source=\"plugin:neomoon:user\" device=\"host\" ts=\"1\">\nmsg one\n</channel>\n<channel source=\"plugin:neomoon:user\" device=\"phone\" ts=\"2\">\nmsg two\n</channel>"}});
        assert_eq!(fifo_users(&several), vec![("\nmsg one\n".into(), "host".into()), ("\nmsg two\n".into(), "phone".into())]);
    }

    #[test]
    fn clean_strips_escape_sequences_and_control_characters() {
        assert_eq!(clean("a\u{1b}[31;1mb\u{1b}]0;title\u{7}c\u{1b}]8;;x\u{1b}\\d\u{1b}Me\u{0}f\r\u{7f}\u{85}g\th\ni"), "abcdefg\th\ni");
        assert_eq!(clean("plain ünïcode"), "plain ünïcode");
    }

    #[test]
    fn what_is_said_reaches_the_journal_clean_and_a_long_line_is_refused() {
        let dir = scratch("say");
        let session = Session::new(&dir, vec![]).unwrap();
        session.say("hi\u{1b}[2J\u{7} there");
        session.say(&"x".repeat(SAY_MAX + 1));
        let journal = fs::read_to_string(dir.join("stream.jsonl")).unwrap();
        assert!(journal.contains("\"text\":\"hi there\""), "{journal}");
        assert!(journal.contains("too long"));
        assert!(!journal.contains("xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn prompts_and_tasks_are_bounded_and_a_repeated_request_opens_no_second_prompt() {
        let dir = scratch("bounds");
        let session = Session::new(&dir, vec![]).unwrap();
        let dummy = || Arc::new(Permit::new(&json!({}), "manager", &dir, 1));
        session.permits.lock().unwrap().insert("\"dup\"".into(), dummy());
        session.permit(json!("dup"), &json!({})); // returns at once: no prompt, no wait
        for i in 0..MAX_PERMITS {
            session.permits.lock().unwrap().insert(format!("k{i}"), dummy());
        }
        session.permit(json!("one-more"), &json!({"tool_name": "Bash"}));
        assert_eq!(session.permits.lock().unwrap().len(), MAX_PERMITS + 1);
        let tasks: Vec<Value> = (0..MAX_TASKS + 100).map(|i| json!({"task_id": i})).collect();
        session.keep_tasks(&tasks, Value::Null);
        assert_eq!(session.seen.lock().unwrap().len(), MAX_TASKS);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn claudes_lines_are_journaled_with_their_time_and_restore_keeps_it() {
        let dir = scratch("at");
        let session = Arc::new(Session::new(&dir, vec![]).unwrap());
        let before = now();
        session.handle(br#"{"type":"stream_event","event":{"type":"message_start","message":{"id":"m1"}}}
"#);
        let journal = fs::read_to_string(dir.join("stream.jsonl")).unwrap();
        let line: Value = serde_json::from_str(journal.trim()).unwrap();
        let at = line["at"].as_f64().unwrap();
        assert!(at >= before);
        assert_eq!(line["event"]["message"]["id"], "m1");
        let back = super::super::shim::Hub::restore("manager", &dir.join("stream.jsonl"));
        let started = back.document()["turns"][0]["started"].as_f64().unwrap();
        assert_eq!(started, at);
        let _ = fs::remove_dir_all(&dir);
    }

    const RETRY: &[u8] = b"{\"type\":\"system\",\"subtype\":\"api_retry\",\"attempt\":10,\"max_retries\":10,\"retry_delay_ms\":1,\"error_status\":null}\n";
    const GAVE_UP: &[u8] = b"{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":true,\"terminal_reason\":\"api_error\",\"api_error\":\"connection_failed\",\"api_error_status\":null}\n";

    /// A session whose claude is a `cat` into the file `said`, with `probe` for the network.
    fn unreachable(
        dir: &Path,
        probe: fn() -> trouble::Kind,
    ) -> Arc<Session> {
        let mut session = Session::new(dir, vec![]).unwrap();
        session.probe = probe;
        let mut cat = Command::new("cat").stdin(Stdio::piped()).stdout(File::create(dir.join("said")).unwrap()).spawn().unwrap();
        *session.stdin.lock().unwrap() = cat.stdin.take();
        *session.child.lock().unwrap() = Some(cat);
        Arc::new(session)
    }

    fn until(what: impl Fn() -> bool) -> bool {
        let deadline = Instant::now() + Duration::from_secs(5);
        while !what() && Instant::now() < deadline {
            thread::sleep(Duration::from_millis(10));
        }
        what()
    }

    #[test]
    fn a_claude_that_goes_on_is_told_before_podman_kills_it() {
        let dir = scratch("stop");
        let session = Session::new(&dir, vec![]).unwrap();
        *session.child.lock().unwrap() = Some(Command::new("sleep").arg("30").spawn().unwrap());
        let begun = Instant::now();
        session.stop();
        let status = session.child.lock().unwrap().as_mut().unwrap().wait().unwrap();
        assert_eq!(exit_code(status), -libc::SIGTERM);
        assert!(begun.elapsed() < Duration::from_secs(4)); // --stop-timeout is 5
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_probe_names_a_lost_connection_in_the_journal() {
        let dir = scratch("probe");
        let session = unreachable(&dir, || trouble::Kind::Dns);
        session.handle(RETRY);
        assert!(until(|| session.hub.trouble().is_some_and(|t| t.kind == trouble::Kind::Dns)));
        assert!(fs::read_to_string(dir.join("stream.jsonl")).unwrap().contains("shim_trouble"));
        session.stop();
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_session_is_sent_on_once_when_the_connection_is_back() {
        let dir = scratch("resend");
        let session = unreachable(&dir, || trouble::Kind::Api);
        session.probing.store(true, Ordering::SeqCst); // no probe while claude retries: only the recovery's
        session.handle(RETRY);
        session.shim(json!({"type": "shim_trouble", "kind": "dns"}));
        session.handle(GAVE_UP);
        let said = || fs::read_to_string(dir.join("said")).unwrap().matches(trouble::RESEND).count();
        assert!(until(|| said() == 1));
        assert_eq!(session.hub.trouble().unwrap().sends, 1);
        assert!(session.busy());
        session.resend(); // a turn runs: nothing goes out twice
        thread::sleep(Duration::from_millis(100));
        assert_eq!(said(), 1);
        session.stop();
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn what_the_user_says_first_stops_the_recovery() {
        let dir = scratch("said-first");
        let session = unreachable(&dir, || trouble::Kind::Route);
        session.handle(RETRY);
        assert!(until(|| session.hub.trouble().is_some_and(|t| t.kind == trouble::Kind::Route)));
        session.handle(GAVE_UP);
        assert_eq!(session.next_step(), trouble::Step::Probe);
        session.say("never mind");
        assert_eq!(session.next_step(), trouble::Step::Stop);
        session.resend();
        assert_eq!(session.hub.trouble().unwrap().sends, 0);
        session.stop();
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_session_is_told_how_full_it_is_and_asks_for_its_own_compaction() {
        let mut meter = Meter::default();
        let mut at = |tokens| {
            meter.tokens = tokens;
            meter.notice()
        };
        assert_eq!(at(299_999), None);
        assert_eq!(at(310_000), Some(310_000));
        assert_eq!(at(399_000), None);
        assert_eq!(at(60_000), None);
        assert_eq!(at(301_000), Some(301_000));

        assert_eq!(compact_wish("Done.\n\n<!-- compact: the crash, step 2 -->\n"), Some("the crash, step 2"));
        assert_eq!(compact_wish("<!-- compact: a -->\nMore."), None, "only the last line asks");
        assert_eq!(compact_wish("`<!-- compact: a -->`"), None);
        assert_eq!(compact_wish("<!-- compact: -->"), None);
    }

    #[test]
    fn a_session_goes_on_after_the_compaction_it_asked_for() {
        let dir = scratch("go-on");
        let session = unreachable(&dir, || trouble::Kind::Api);
        session.handle(b"{\"type\":\"result\",\"subtype\":\"success\",\"result\":\"Next: step 2.\\n<!-- compact: step 2 -->\"}\n");
        let said = || fs::read_to_string(dir.join("said")).unwrap();
        assert!(until(|| said().lines().count() == 2));
        assert!(said().find("/compact step 2") < said().find(GO_ON_TURN), "{}", said());
        let journal = fs::read_to_string(dir.join("stream.jsonl")).unwrap();
        assert!(!journal.contains(GO_ON_TURN), "the chat does not show it");
        session.stop();
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn nested_result_does_not_end_the_turn() {
        let dir = scratch("turn");
        let session = Arc::new(Session::new(&dir, vec![]).unwrap());
        session.busy.store(true, Ordering::SeqCst);
        let line = br#"{"type":"assistant","message":{"content":[{"type":"result"}]}}
"#;
        session.handle(line);
        assert!(session.busy());
        assert!(!dir.join("turns").exists());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_busy_file_follows_turns_claude_starts_itself_and_ignores_agents() {
        let dir = scratch("busy-file");
        let mut session = Session::new(&dir, vec![]).unwrap();
        session.busy_file = Some(dir.join("busy/r.json"));
        let session = Arc::new(session);
        let state = || serde_json::from_str::<Value>(&fs::read_to_string(dir.join("busy/r.json")).unwrap()).unwrap()["state"].clone();
        session.handle(br#"{"type":"assistant","parent_tool_use_id":"toolu_1","message":{"content":[]}}
"#);
        assert!(!session.busy() && !dir.join("busy/r.json").exists(), "an agent's line is not the session's turn");
        session.handle(br#"{"type":"stream_event","event":{"type":"message_start"}}
"#);
        assert_eq!(state(), "busy");
        session.handle(br#"{"type":"result","subtype":"success"}
"#);
        assert_eq!(state(), "idle");
        assert_eq!(serde_json::from_str::<Value>(&fs::read_to_string(dir.join("busy/r.json")).unwrap()).unwrap()["pid"], std::process::id());
        let _ = fs::remove_dir_all(&dir);
    }
}
