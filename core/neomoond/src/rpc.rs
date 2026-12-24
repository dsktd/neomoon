//! `neomoond rpc call <word>...`: one call into the Emacs API registry as a request envelope on
//! the bus, in place of `emacsclient --eval (neomoon-rpc)`. The request (`kind: request`, `topic:
//! rpc`, body `{words}`) is one line on the Unix socket `bus/editor/rpc/<daemon>.sock` of a slot
//! that serves it, and the reply is one line on the same connection; else (the old tree, and
//! the next tree until the image is rebuilt) it goes into `bus/editor/rpc/requests.jsonl` and the Emacs that serves the
//! registry (`neomoon-bus-rpc.el`) answers with a `kind: result` envelope (`reply_to` the request,
//! body `{reply}`: the text `neomoon-api-call` returns) in `bus/editor/rpc/replies/<id>.json`.
//!
//! The request is addressed (`to`) to one daemon: the active one the user chose
//! (`~/claude/.services/editor/use`: `gnu`, or the Neomacs slot `a` (bus name `neomacs`, also
//! written `neomacs`, the default) or `b`), never another that happens to run, or the other
//! Neomacs slot, the development slot (`--target dev`, `Target`). Each
//! daemon registers its entries in `bus/editor/rpc/registry-<daemon>.json` while it serves, and
//! logs each call it answers in `emacs/eval-log.jsonl` (the body carries session, caller and
//! client for it). Without the primary's file nothing is sent: the call goes through emacsclient to
//! the primary's own socket and is logged (`fallback.jsonl` beside the registry); this is the one
//! place that fallback lives, every client (MCP servers, gateway, scripts) just calls here. Once a request is sent there is no fallback, so a
//! write never runs twice: no answer within the timeout is an error.

use std::io::Read;
use std::io::Write;
use std::os::unix::net::UnixStream;
use std::path::PathBuf;
use std::process::Command;
use std::process::ExitCode;
use std::process::Stdio;
use std::time::Duration;
use std::time::Instant;

use serde_json::Value;
use serde_json::json;

use crate::envelope::Envelope;
use crate::envelope::Kind;
use crate::journal::Journal;

const TIMEOUT: Duration = Duration::from_secs(25);

/// How long a live reload may take to finish.
const RELOAD_WAIT: Duration = Duration::from_secs(60);

/// The slot that takes live code: DEV, whether or not the user is in it. STABLE takes only what
/// was promoted (bin/neomoon-promote).
const LIVE_CODE_SLOT: &str = "b";

/// Which daemon a call goes to: `live` is the active one the user chose, `dev` the other Neomacs
/// slot (which never falls back to emacsclient).
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Target {
    Live,
    Dev,
}

impl Target {
    /// The target ARG names (`--target`), else ENV (`NEOMOON_EMACS_TARGET`), else `dev` for an
    /// agent a session started (CHILD), else `live`: the manager's own session, Neomoon's frames, the
    /// gateway and scripts stay on live.
    pub fn pick(
        arg: Option<&str>,
        env: Option<&str>,
        child: bool,
    ) -> Result<Target, String> {
        match arg.or(env.filter(|e| !e.is_empty())) {
            Some("live") => Ok(Target::Live),
            Some("dev") => Ok(Target::Dev),
            Some(other) => Err(format!("invalid: target {other} (live or dev)")),
            None if child => Ok(Target::Dev),
            None => Ok(Target::Live),
        }
    }

    pub fn resolve(arg: Option<&str>) -> Result<Target, String> {
        let env = std::env::var("NEOMOON_EMACS_TARGET").ok();
        let child = std::env::var("CLAUDE_CODE_CHILD_SESSION").is_ok_and(|v| !v.is_empty());
        Target::pick(arg, env.as_deref(), child)
    }

    /// The daemon's bus name: live resolves through the `editor/active` link (the word in
    /// `editor/use` only until `editor-socket` first wrote the links), dev only through
    /// `editor/dev`, behind `dev_guard`: a dev call never reaches the active daemon.
    fn daemon(self) -> Result<&'static str, String> {
        match self {
            Target::Live => Ok(live_daemon()),
            Target::Dev => dev_guard(&services(), &dir()),
        }
    }

    /// The bus name of TARGET when `editor/use` holds USE.
    fn of(target: Target, use_: &str) -> &'static str {
        match (target, use_) {
            (Target::Live, "gnu") => "gnu",
            (Target::Live, "b") => "b",
            (Target::Live, _) => "neomacs",
            (Target::Dev, "b") => "neomacs",
            (Target::Dev, _) => "b",
        }
    }
}

fn services() -> PathBuf {
    PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join("claude/.services")
}

/// The word in `editor/use`, `a` for the old `neomacs` and for no file.
fn use_word() -> String {
    match std::fs::read_to_string(services().join("editor/use")).unwrap_or_default().trim() {
        "gnu" => "gnu",
        "b" => "b",
        _ => "a",
    }
    .into()
}

/// The active daemon's bus name, through `editor/active`.
fn live_daemon() -> &'static str {
    link(&services(), "active").map_or_else(|_| Target::of(Target::Live, &use_word()), |(_, d)| d)
}

/// The bus name of a daemon's service directory.
fn bus_name(service: &std::path::Path) -> Option<&'static str> {
    match service.file_name()?.to_str()? {
        "claude-neomacs" => Some("neomacs"),
        "claude-neomacs-b" => Some("b"),
        "emacs" => Some("gnu"),
        _ => None,
    }
}

/// The slot a bus name is: `a`, `b`, or `` for GNU (what the registry's `slot` says).
fn slot_of(daemon: &str) -> &'static str {
    match daemon {
        "neomacs" => "a",
        "b" => "b",
        _ => "",
    }
}

/// The target of the Neomacs slot `a` or `b`: `dev` or `live`, by which one `editor/dev` and
/// `editor/active` name; a slot that is neither is refused.
pub fn slot_target(slot: &str) -> Result<Target, String> {
    let services = services();
    [("dev", Target::Dev), ("active", Target::Live)]
        .into_iter()
        .find(|(name, _)| link(&services, name).is_ok_and(|(_, daemon)| slot_of(daemon) == slot))
        .map(|(_, target)| target)
        .ok_or_else(|| format!("refused: slot {slot} is neither the active nor the dev slot; nothing sent"))
}

/// `editor/NAME` resolved: (the service directory it points at, canonical; its bus name).
fn link(services: &std::path::Path, name: &str) -> Result<(PathBuf, &'static str), String> {
    let path = services.join("editor").join(name);
    std::fs::read_link(&path).map_err(|_| format!("no link {}", path.display()))?;
    let target = path.canonicalize().map_err(|_| format!("{} points nowhere", path.display()))?;
    let daemon = bus_name(&target).ok_or_else(|| format!("{} points at {}, no daemon", path.display(), target.display()))?;
    Ok((target, daemon))
}

/// The dev slot's bus name, only when every check says it is not the active daemon: `editor/dev`
/// and `editor/active` resolve to different Neomacs service directories and sockets, the dev
/// daemon serves the bus and its registry reports a slot other than the active one. Anything
/// else is refused (`refused:`) or the slot does not run (`noserver:`); never the active daemon.
fn dev_guard(services: &std::path::Path, bus: &std::path::Path) -> Result<&'static str, String> {
    let refuse = |why: String| format!("refused: dev call blocked, {why}; nothing sent");
    let (dev, daemon) = link(services, "dev").map_err(|e| refuse(format!("{e} (neom editor use writes it)")))?;
    let (active, active_daemon) = link(services, "active").map_err(|e| refuse(format!("{e} (neom editor use writes it)")))?;
    if dev == active || daemon == active_daemon {
        return Err(refuse(format!("editor/dev and editor/active are both {}", dev.display())));
    }
    if daemon == "gnu" {
        return Err(refuse("editor/dev points at GNU Emacs, not a Neomacs slot".into()));
    }
    let service = dev.file_name().and_then(|n| n.to_str()).unwrap_or_default();
    let not_running = |why: &str| format!("noserver: dev slot not running ({why}); start its service: claude-services start {service} in the editor container");
    let socket = dev.join("socket").canonicalize().map_err(|_| not_running("no socket"))?;
    if active.join("socket").canonicalize().is_ok_and(|s| s == socket) {
        return Err(refuse(format!("the dev socket {} is the active one's", socket.display())));
    }
    let registry = bus.join(format!("registry-{daemon}.json"));
    let text = std::fs::read_to_string(&registry).map_err(|_| not_running("not serving the bus"))?;
    let value: Value = serde_json::from_str(&text).map_err(|_| refuse(format!("{} does not read", registry.display())))?;
    let slot = value["slot"].as_str().unwrap_or("?");
    let active_slot = slot_of(active_daemon);
    if slot != slot_of(daemon) || slot == active_slot {
        return Err(refuse(format!("the dev daemon reports slot {slot:?}, the active slot is {active_slot:?}")));
    }
    Ok(daemon)
}

pub fn dir() -> PathBuf {
    let root = crate::env("NEOMOON_BUS_DIR").map_or_else(
        || PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join("claude/.services/bus"),
        PathBuf::from,
    );
    root.join("editor/rpc")
}

/// The daemon the user chose as primary (the active one).
pub fn primary() -> &'static str {
    live_daemon()
}

/// (cmdline, argv0) of the calling process, for the eval log.
fn caller() -> (String, String) {
    let raw = std::fs::read(format!("/proc/{}/cmdline", std::os::unix::process::parent_id()))
        .unwrap_or_default();
    let parts: Vec<String> = raw
        .split(|b| *b == 0)
        .filter(|p| !p.is_empty())
        .map(|p| String::from_utf8_lossy(p).into_owned())
        .collect();
    let argv0 = parts.first().map_or("", |p| p.rsplit('/').next().unwrap_or(p));
    (parts.join(" ").chars().take(160).collect(), argv0.into())
}

fn role() -> String {
    ["NEOMOON_ROLE", "CLAUDE_ROLE"]
        .iter()
        .find_map(|k| std::env::var(k).ok().filter(|v| !v.is_empty()))
        .unwrap_or("manager".into())
}

/// The entries DAEMON registered, or why it does not serve.
fn registered(daemon: &str) -> Result<Vec<String>, String> {
    let path = dir().join(format!("registry-{daemon}.json"));
    let text = std::fs::read_to_string(&path).map_err(|_| format!("no {}", path.display()))?;
    let value: Value =
        serde_json::from_str(&text).map_err(|_| format!("{} does not read", path.display()))?;
    Ok(value["entries"]
        .as_array()
        .map(|a| a.iter().filter_map(Value::as_str).map(String::from).collect())
        .unwrap_or_default())
}

/// Note one use of the emacsclient fallback in `fallback.jsonl`, which the doctor reads.
fn note_fallback(
    client: &str,
    why: &str,
) {
    let ts = crate::clock::since_epoch().as_secs();
    let line = json!({"ts": ts, "client": client, "why": why.chars().take(200).collect::<String>()});
    let dir = dir();
    let _ = std::fs::create_dir_all(&dir);
    if let Ok(mut file) = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(dir.join("fallback.jsonl"))
    {
        let _ = writeln!(file, "{line}");
    }
}

fn unescape(text: &str) -> String {
    let mut out = String::new();
    let mut chars = text.chars();
    while let Some(c) = chars.next() {
        if c != '\\' {
            out.push(c);
            continue;
        }
        match chars.next() {
            Some('n') => out.push('\n'),
            Some('t') => out.push('\t'),
            Some('f') => out.push('\x0c'),
            Some('e') => out.push('\x1b'),
            Some(other) => out.push(other),
            None => out.push('\\'),
        }
    }
    out
}

/// The call as the constant form `(neomoon-rpc)` through the logged eval wrapper to the primary's
/// own socket (never another daemon's), for while it does not serve the bus.
fn eval(
    words: &[String],
    timeout: Duration,
) -> Result<String, String> {
    let daemon = primary();
    let services = services();
    let socket = match daemon {
        "gnu" => services.join("emacs/socket"),
        "b" => services.join("claude-neomacs-b/socket"),
        _ => services.join("claude-neomacs/socket"),
    };
    if !socket.exists() {
        return Err(format!(
            "noserver: the primary daemon {daemon} serves neither the bus nor {}",
            socket.display()
        ));
    }
    let wrapper = crate::env("NEOMOON_EVAL_WRAPPER").unwrap_or_else(|| "/opt/homun/homun-eval".into());
    let mut cmd = if std::path::Path::new(&wrapper).exists() {
        let mut c = Command::new("python3");
        c.args(["-I", &wrapper]);
        c
    } else {
        Command::new("emacsclient")
    };
    cmd.arg("-s").arg(&socket).args(["--eval", "(neomoon-rpc)"]);
    if words.iter().any(|w| w.starts_with('-')) {
        cmd.arg("--");
    }
    cmd.args(words).env("NEOMOON_EVAL_KIND", "rpc");
    let mut child = cmd
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| format!("noserver: emacsclient cannot start: {e}"))?;
    // Read both pipes while it runs: a reply larger than the pipe buffer (`api schema`) would
    // otherwise block the child until the timeout.
    let drain = |pipe: Option<Box<dyn std::io::Read + Send>>| {
        std::thread::spawn(move || {
            let mut buf = Vec::new();
            if let Some(mut pipe) = pipe {
                let _ = pipe.read_to_end(&mut buf);
            }
            buf
        })
    };
    let stdout = drain(child.stdout.take().map(|p| Box::new(p) as _));
    let stderr = drain(child.stderr.take().map(|p| Box::new(p) as _));
    let started = Instant::now();
    let status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break status,
            Ok(None) if started.elapsed() > timeout => {
                let _ = child.kill();
                return Err("timeout: emacsclient timed out".into());
            }
            Ok(None) => std::thread::sleep(Duration::from_millis(5)),
            Err(e) => return Err(format!("noserver: emacsclient failed: {e}")),
        }
    };
    let out_bytes = stdout.join().unwrap_or_default();
    let err_bytes = stderr.join().unwrap_or_default();
    let text = String::from_utf8_lossy(&out_bytes).trim().to_string();
    if !status.success() || !(text.len() >= 2 && text.starts_with('"') && text.ends_with('"')) {
        let err = String::from_utf8_lossy(&err_bytes).trim().to_string();
        return Err(format!("noserver: emacsclient failed: {}", if err.is_empty() { text } else { err }));
    }
    let text = unescape(&text[1..text.len() - 1]);
    let (head, body) = text.split_once('\n').unwrap_or((&text, ""));
    if head == "ok" {
        Ok(body.to_string())
    } else {
        Err(format!("{}: {body}", head.get(4..).unwrap_or(head)))
    }
}

/// The reply text of the call, or `kind: message` on failure. The one owner of the fallback:
/// while the primary does not serve the bus nothing is sent and the call goes to its socket
/// instead, noted in `fallback.jsonl` under CLIENT. Once a request is sent there is no fallback.
pub fn call(
    words: &[String],
    timeout: Duration,
    client: &str,
) -> Result<String, String> {
    call_target(Target::resolve(None)?, words, timeout, client)
}

/// A call to TARGET. A `live reload` goes to the DEV slot whatever TARGET is (the user, 12-23): it
/// follows the slot's name, not which slot is in use.
pub fn call_target(
    target: Target,
    words: &[String],
    timeout: Duration,
    client: &str,
) -> Result<String, String> {
    // Until the development slot was ever started (no `bin` in its service directory: a host
    // whose editor container predates the slots), a live reload goes to live alone. A dev call
    // never becomes a live one: it passes `dev_guard` or fails.
    let slots = services().join("editor/dev/bin").exists();
    if slots && is_reload(words) {
        let dev = slot_target(LIVE_CODE_SLOT)?;
        let out = reload(&mut |w| send_to(dev, w, timeout, client), words, RELOAD_WAIT);
        let health = match &out {
            Ok(_) => format!("ok {}\n", words[2..].join(" ")),
            Err(e) => format!("{e}\n"),
        };
        let _ = std::fs::write(services().join("editor/dev/health"), health);
        return out;
    }
    send_to(target, words, timeout, client)
}

fn is_reload(words: &[String]) -> bool {
    words.len() >= 2 && words[0] == "live" && words[1] == "reload"
}

/// Why a reload's result is not clean, if it is not: a finished run with no errors and verify ok.
pub fn reload_clean(result: &str) -> Result<(), String> {
    let v: Value = serde_json::from_str(result).map_err(|_| format!("no result: {result}"))?;
    if v["state"] != "done" {
        return Err(format!("reload still {}", v["state"]));
    }
    let errors = v["errors"].as_array().map_or(0, Vec::len);
    if errors > 0 {
        return Err(format!("{errors} error(s): {}", v["errors"]));
    }
    if v["verify"] != "ok" {
        return Err(format!("verify {}", v["verify"]));
    }
    Ok(())
}

/// Send the reload WORDS by `send` and wait for its result, which is the answer when it is clean.
fn reload(
    send: &mut dyn FnMut(&[String]) -> Result<String, String>,
    words: &[String],
    wait: Duration,
) -> Result<String, String> {
    send(words).map_err(|e| format!("failed: DEV reload: {e}"))?;
    let ask = ["live".to_string(), "result".to_string()];
    let started = Instant::now();
    let result = loop {
        let r = send(&ask).map_err(|e| format!("failed: DEV reload result: {e}"))?;
        if !r.contains("\"state\":\"running\"") || started.elapsed() > wait {
            break r;
        }
        std::thread::sleep(Duration::from_millis(250));
    };
    reload_clean(&result).map_err(|e| format!("failed: DEV not clean after the reload: {e}"))?;
    Ok(format!("reloaded in DEV: {result}"))
}

/// One call to TARGET over the bus; the live target falls back to the active daemon's socket,
/// the dev slot has no fallback (it may be down: `noserver`).
fn send_to(
    target: Target,
    words: &[String],
    timeout: Duration,
    client: &str,
) -> Result<String, String> {
    // Emacs answers an unknown entry itself; the registry only says that it serves
    let daemon = target.daemon()?;
    let (cmdline, argv0) = caller();
    let client = if client.is_empty() { argv0.as_str() } else { client };
    if let Err(why) = registered(daemon) {
        if target == Target::Dev {
            return Err(format!("noserver: the dev slot {daemon} is not serving ({why}); start its service claude-neomacs{}", if daemon == "b" { "-b" } else { "" }));
        }
        note_fallback(client, &format!("{daemon} not serving: {why}"));
        return eval(words, timeout);
    }
    let session = ["CLAUDE_SESSION_ID", "CLAUDE_CODE_SESSION_ID"]
        .iter()
        .find_map(|k| std::env::var(k).ok().filter(|v| !v.is_empty()));
    let now = crate::clock::since_epoch();
    let id = format!("rpc-{}-{}", now.as_nanos(), std::process::id());
    let request = Envelope {
        id: id.clone(),
        ts: now.as_secs(),
        from: role(),
        to: daemon.into(),
        topic: "rpc".into(),
        kind: Kind::Request,
        body: json!({
            "words": words,
            "timeout": timeout.as_secs(),
            "session": session,
            "caller": cmdline,
            "client": client,
        }),
        reply_to: None,
        attn: None,
    };
    let line = serde_json::to_string(&request).map_err(|e| e.to_string())?;
    // A slot that serves its socket answers on the connection; one that does not (or whose socket
    // is stale: nothing was sent) takes the journal and a reply file.
    if let Ok(mut conn) = UnixStream::connect(dir().join(format!("{daemon}.sock"))) {
        let _ = conn.set_read_timeout(Some(timeout));
        let mut text = Vec::new();
        let sent = writeln!(conn, "{line}").is_ok() && conn.read_to_end(&mut text).is_ok();
        return match sent && !text.is_empty() {
            true => reply_text(&text, daemon),
            false => Err(format!("timeout: no reply from {daemon} in {} s", timeout.as_secs())),
        };
    }
    let journal = Journal {
        dir: dir(),
        stem: "requests".into(),
        rotate_at: 1 << 20,
    };
    journal.append(&line).map_err(|e| format!("send: {e}"))?;
    let reply = dir().join("replies").join(format!("{id}.json"));
    let started = Instant::now();
    while started.elapsed() < timeout {
        if let Ok(text) = std::fs::read(&reply) {
            let _ = std::fs::remove_file(&reply);
            return reply_text(&text, daemon);
        }
        std::thread::sleep(Duration::from_millis(10));
    }
    Err(format!("timeout: no reply from {daemon} in {} s", timeout.as_secs()))
}

/// The reply text of a result envelope TEXT, or `kind: message`; only DAEMON may have answered.
fn reply_text(
    text: &[u8],
    daemon: &str,
) -> Result<String, String> {
    let envelope = Envelope::parse(text)
        .or_else(|| serde_json::from_slice(text).ok())
        .ok_or_else(|| "a reply that does not read".to_string())?;
    // Only the chosen daemon may answer: another one's reply is refused, never used
    if envelope.from != daemon {
        return Err(format!("wrongdaemon: {} answered, but the editor is {daemon}", envelope.from));
    }
    let text = envelope.body["reply"].as_str().unwrap_or("").to_string();
    let (head, body) = text.split_once('\n').unwrap_or((&text, ""));
    if head == "ok" {
        Ok(body.to_string())
    } else {
        Err(format!("{}: {body}", head.get(4..).unwrap_or(head)))
    }
}

/// One call into the Emacs API registry, over the bus to the active daemon (else, logged, its
/// emacsclient socket) or the other Neomacs slot, the dev slot. The default target is dev for an
/// agent, live otherwise; `live reload` always goes to the slot named DEV. Failures print
/// `kind: message`.
#[derive(clap::Subcommand)]
pub enum Cmd {
    Call {
        /// live or dev
        #[arg(long)]
        target: Option<String>,
        #[arg(required = true, trailing_var_arg = true, allow_hyphen_values = true)]
        words: Vec<String>,
    },
}

pub fn run(cmd: Cmd) -> ExitCode {
    let Cmd::Call { target, words } = cmd;
    let client = crate::env("NEOMOON_EVAL_KIND").unwrap_or_default();
    let result = Target::resolve(target.as_deref()).and_then(|t| call_target(t, &words, TIMEOUT, &client));
    match result {
        Ok(body) => {
            println!("{body}");
            ExitCode::SUCCESS
        }
        Err(why) => {
            eprintln!("{why}");
            ExitCode::FAILURE
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_socket_reply_is_read_like_a_reply_file() {
        let line = br#"{"id":"r-r","ts":1,"from":"b","to":"t","topic":"rpc","kind":"result","reply_to":"r","body":{"reply":"ok\nhi"}}"#;
        assert_eq!(reply_text(line, "b"), Ok("hi".to_string()));
        assert!(reply_text(line, "neomacs").unwrap_err().starts_with("wrongdaemon"));
    }

    fn w(s: &str) -> Vec<String> {
        s.split(' ').map(String::from).collect()
    }

    #[test]
    fn target_routing() {
        assert_eq!(Target::pick(None, None, false), Ok(Target::Live));
        assert_eq!(Target::pick(None, None, true), Ok(Target::Dev));
        assert_eq!(Target::pick(None, Some("live"), true), Ok(Target::Live));
        assert_eq!(Target::pick(Some("dev"), Some("live"), false), Ok(Target::Dev));
        assert_eq!(Target::pick(None, Some(""), false), Ok(Target::Live));
        assert!(Target::pick(Some("gnu"), None, false).is_err());
    }

    #[test]
    fn slots_route_to_opposite_daemons() {
        // The old word `neomacs` is read as slot a before it gets here (`use_word`)
        for (use_, live, dev) in [("a", "neomacs", "b"), ("b", "b", "neomacs"), ("gnu", "gnu", "b")] {
            assert_eq!(Target::of(Target::Live, use_), live);
            assert_eq!(Target::of(Target::Dev, use_), dev);
        }
        // The dev slot is never the GNU backup
        assert!(["a", "b", "gnu"].iter().all(|u| Target::of(Target::Dev, u) != "gnu"));
    }

    /// A services tree with both slots' directories (sockets as plain files), links ACTIVE and
    /// DEV, and registries naming the given slots: (root, services, bus).
    fn tree(name: &str, active: &str, dev: &str, slots: &[(&str, &str)]) -> (PathBuf, PathBuf, PathBuf) {
        let root = std::env::temp_dir().join(format!("rpc-guard-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let services = root.join("services");
        let bus = root.join("bus");
        for d in ["claude-neomacs", "claude-neomacs-b", "emacs"] {
            std::fs::create_dir_all(services.join(d)).unwrap();
            std::fs::write(services.join(d).join("socket"), "").unwrap();
        }
        std::fs::create_dir_all(services.join("editor")).unwrap();
        std::fs::create_dir_all(&bus).unwrap();
        std::os::unix::fs::symlink(format!("../{active}"), services.join("editor/active")).unwrap();
        std::os::unix::fs::symlink(format!("../{dev}"), services.join("editor/dev")).unwrap();
        for (daemon, slot) in slots {
            std::fs::write(bus.join(format!("registry-{daemon}.json")), format!(r#"{{"daemon":"{daemon}","slot":"{slot}"}}"#)).unwrap();
        }
        (root, services, bus)
    }

    #[test]
    fn dev_guard_passes_only_the_other_slot() {
        let (root, s, b) = tree("ok", "claude-neomacs", "claude-neomacs-b", &[("neomacs", "a"), ("b", "b")]);
        assert_eq!(dev_guard(&s, &b), Ok("b"));
        let _ = std::fs::remove_dir_all(root);
        let (root, s, b) = tree("swap", "claude-neomacs-b", "claude-neomacs", &[("neomacs", "a"), ("b", "b")]);
        assert_eq!(dev_guard(&s, &b), Ok("neomacs"));
        let _ = std::fs::remove_dir_all(root);
    }

    #[test]
    fn dev_guard_refuses_the_active_daemon() {
        // Both links at slot a
        let (root, s, b) = tree("same", "claude-neomacs", "claude-neomacs", &[("neomacs", "a")]);
        assert!(dev_guard(&s, &b).unwrap_err().starts_with("refused:"));
        let _ = std::fs::remove_dir_all(root);
        // dev at GNU
        let (root, s, b) = tree("gnu", "claude-neomacs", "emacs", &[("gnu", "")]);
        assert!(dev_guard(&s, &b).unwrap_err().starts_with("refused:"));
        let _ = std::fs::remove_dir_all(root);
        // b's registry claims slot a (or names no slot: an old daemon)
        for slot in ["a", "?"] {
            let (root, s, b) = tree("claim", "claude-neomacs", "claude-neomacs-b", &[("b", slot)]);
            assert!(dev_guard(&s, &b).unwrap_err().starts_with("refused:"), "slot {slot}");
            let _ = std::fs::remove_dir_all(root);
        }
        // b's socket is a link to a's
        let (root, s, b) = tree("sock", "claude-neomacs", "claude-neomacs-b", &[("b", "b")]);
        std::fs::remove_file(s.join("claude-neomacs-b/socket")).unwrap();
        std::os::unix::fs::symlink(s.join("claude-neomacs/socket"), s.join("claude-neomacs-b/socket")).unwrap();
        assert!(dev_guard(&s, &b).unwrap_err().starts_with("refused:"));
        let _ = std::fs::remove_dir_all(root);
        // No dev link at all
        let (root, s, b) = tree("nolink", "claude-neomacs", "claude-neomacs-b", &[("b", "b")]);
        std::fs::remove_file(s.join("editor/dev")).unwrap();
        assert!(dev_guard(&s, &b).unwrap_err().starts_with("refused:"));
        let _ = std::fs::remove_dir_all(root);
    }

    #[test]
    fn dev_guard_says_when_the_dev_slot_does_not_run() {
        let (root, s, b) = tree("down", "claude-neomacs", "claude-neomacs-b", &[("neomacs", "a")]);
        let err = dev_guard(&s, &b).unwrap_err();
        assert!(err.starts_with("noserver: dev slot not running"), "{err}");
        std::fs::remove_file(s.join("claude-neomacs-b/socket")).unwrap();
        assert!(dev_guard(&s, &b).unwrap_err().starts_with("noserver: dev slot not running"));
        let _ = std::fs::remove_dir_all(root);
    }

    #[test]
    fn reload_detection() {
        assert!(is_reload(&w("live reload files a.el")));
        assert!(!is_reload(&w("live result")));
    }

    #[test]
    fn cleanliness() {
        assert!(reload_clean(r#"{"state":"done","errors":[],"verify":"ok"}"#).is_ok());
        assert!(reload_clean(r#"{"state":"running","errors":[],"verify":null}"#).is_err());
        assert!(reload_clean(r#"{"state":"done","errors":["x"],"verify":"ok"}"#).is_err());
        assert!(reload_clean(r#"{"state":"done","errors":[],"verify":["w"]}"#).is_err());
    }

    /// Run `reload` against a fake daemon: the calls it got, and the outcome.
    fn reloaded(result: &'static str) -> (Vec<String>, Result<String, String>) {
        let calls = std::cell::RefCell::new(vec![]);
        let out = reload(
            &mut |words| {
                calls.borrow_mut().push(words.join(" "));
                Ok(if words[1] == "result" { result } else { "" }.to_string())
            },
            &w("live reload files a.el"),
            Duration::from_millis(10),
        );
        (calls.into_inner(), out)
    }

    #[test]
    fn a_reload_loads_once_and_answers_its_result() {
        let (calls, out) = reloaded(r#"{"state":"done","files":["a.el"],"errors":[],"verify":"ok"}"#);
        assert_eq!(calls, ["live reload files a.el", "live result"]);
        assert!(out.unwrap().contains("a.el"));
    }

    #[test]
    fn a_reload_with_errors_fails() {
        let (_, out) = reloaded(r#"{"state":"done","files":["a.el"],"errors":["boom"],"verify":"ok"}"#);
        assert!(out.unwrap_err().starts_with("failed: DEV not clean"));
    }
}
