//! neomoon-run: reading commands on the user's other hosts, notes between their roles and their sessions
//! (docs/remote-run.md). It runs on each host as the user, outside every container, and has both ends:
//!
//!   the asking end   a socket in ~/claude/.services/remote-run/, where a container's `on <host>
//!                    <command>` asks; the request goes to that host over iroh
//!   the other end    takes a request from a host whose key the config names with `read`, checks
//!                    it against the read list (read.rs) and runs it, never through a shell
//!
//!   neomoon-run      serve
//!   neomoon-run id   print this host's id, to be named in the other hosts' config
//!   neomoon-run ready HOST DIR
//!                    fetch the ready mark of another host (ready.rs)
//!
//! Both leave the id, which is public, in ~/claude/.services/remote-run/id for the containers.
//!
//! The config, ~/.config/neomoon/hosts.json, is written by the home-manager module:
//! `{"desktop": {"id": "<id>", "read": true, "commits": true, "messages": true}}`: a host that can be
//! asked, with `read` one that may ask here, with `commits` one the launcher's commits travel to and
//! from, with `messages` one notes travel to and from, and with `sessions` one whose sessions can be
//! followed here and that can follow the ones here, and with `words` one whose user may speak to the
//! roles here as theirs, and the other way round, and with `devices` one whose paired devices may do
//! both here as well. With `packages`, a port, it may read the Nix store
//! here, and its own is a binary cache at that port of 127.0.0.1. The key is
//! ~/.local/state/neomoon/run/secret. No container sees either file, so none can name a host or let
//! one in, and none can ask its own host anything.
//!
//! Both ends speak JSON lines: `{"host": H, "argv": [...]}` (the socket) or `{"argv": [...]}` (a
//! host), answered by `{"out": TEXT}` and `{"err": TEXT}` as they come, then `{"exit": CODE}`, or
//! by `{"refused": WHY}`. Without a host it is told their names, as `"words"` those the user's
//! words may go to, as `"agents"` those whose agents it may list (`sessions` and `messages`), and as
//! `"ids"` the id of each, which stays when a host gets another name.
//!
//! A note for a role on another host is checked here and passed to a container there, which puts it
//! on that role's bus; this program writes nothing that a container could redirect:
//!
//!   {"note": true, "serve": true}      a container waits; told `{"from": HOST, "to": ROLE, "msg": TEXT}`,
//!                                      it answers `{"ok": HOW}` or `{"refused": WHY}`
//!   {"host": H, "note": {"to": ROLE, "role": ROLE, "text": TEXT}}
//!                                      (the socket; without "host" between hosts) answered the same way
//!
//! The launcher's commits (docs/host-commits.md) pass through here as bytes; git runs in the
//! containers at both ends, never here, since containers write the repository and its config:
//!
//!   {"commits": true, "serve": true}   a container waits; told `{"from": HOST}`, it speaks git on the
//!                                      same connection
//!   {"commits": true, "host": H}       a container is joined to the one that waits on H, after
//!                                      `{"ok": true}`; without a host it is told the names
//!
//! A session is followed the same way, for as long as both ends stay (docs/session-shim.md). The
//! container that serves it passes on what reads and nothing that acts:
//!
//!   {"session": true, "serve": true}   a container waits; told `{"from": HOST, "session": ROLE,
//!                                      "messages": BOOL}`, it speaks that role's session protocol; ""
//!                                      asks for the roles, with their profiles where notes travel too
//!   {"session": ROLE, "host": H}       a container is joined to the one that waits on H, after
//!                                      `{"ok": true}`
//!
//! The user's words go through a socket of their own, ~/.local/state/neomoon/words/sock, which the
//! launcher mounts into the editor's containers and no other: who can reach it is the user. On the
//! socket above they are refused, so no role can speak as the user, on either host:
//!
//!   {"words": true, "serve": true}     an editor waits; told `{"from": HOST, "to": ROLE, "id": ID,
//!                                      "text": TEXT}`, it answers `{"ok": HOW}` or `{"refused": WHY}`
//!   {"host": H, "words": {"to": ROLE, "id": ID, "text": TEXT}}
//!                                      answered the same way
//!
//! With `devices` a host may do the same for the devices paired with it, which its gateway names. That
//! is its word: the key proves the host, not the device. The requests have a form of their own, which a
//! unit from before `devices` refuses instead of taking it for the host's own; `"devices": false` in a
//! refusal says that the host shows them nothing:
//!
//!   {"session": {"of": ROLE, "device": NAME}, "host": H}
//!   {"host": H, "words": {"device": NAME, "say": {"to": ROLE, "id": ID, "text": TEXT}}}
//!
//! The Nix packages (docs/host-packages.md) are plain HTTP between Nix here and harmonia there, which
//! the unit neomoon-store runs on a socket of the host's. It signs with this unit's key in Nix's form
//! (`store-key` beside it), so the id a host is named by is also the key Nix trusts:
//!
//!   {"packages": true}                 between hosts; after `{"ok": true}` the stream is harmonia's
//!
//! What a host with `packages` has ready for this one, its ready mark, has a request and a socket of its
//! own: ready.rs.

use std::{
    collections::BTreeMap,
    env, fs,
    io::Write,
    os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt},
    path::{Path, PathBuf},
    process::Stdio,
    str::FromStr,
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

mod read;
mod ready;

use anyhow::{Context, Result, bail, ensure};
use data_encoding::BASE64;
use iroh::{
    Endpoint, EndpointAddr, EndpointId, SecretKey,
    endpoint::{Connection, presets},
};
use serde_json::{Value, json};
use tokio::{
    io::{AsyncBufReadExt, AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt, BufReader, Join, copy_bidirectional, join},
    net::{
        TcpListener, TcpStream, UnixListener, UnixStream,
        unix::{OwnedReadHalf, OwnedWriteHalf},
    },
    process::Command,
    sync::{Semaphore, mpsc},
    time::{sleep, timeout},
};

const ALPN: &[u8] = b"neomoon-run/1";
/// The longest request line.
const REQUEST: u64 = 32 * 1024;
/// The most a command may say, both streams together.
const OUTPUT: usize = 1024 * 1024;
const LIMIT: Duration = Duration::from_secs(30);
const CONNECT: Duration = Duration::from_secs(15);
/// The longest one fetch of commits may take.
const FETCH: Duration = Duration::from_secs(600);
/// The containers that may wait to serve commits, to take notes or to serve a session, each; one more
/// takes the place of the oldest.
const WAITING: usize = 4;
/// How long a host that asks waits for one of them when all are taken.
const BACK: Duration = Duration::from_secs(3);
/// The longest note: with the sending role before it, it fits the bus's 500 bytes.
const TEXT: usize = 400;
/// The longest message of the user's to a role on another host: with its escapes it fits REQUEST.
const WORDS: usize = 16_000;
/// The notes one host may send within WINDOW.
const NOTES: usize = 10;
const WINDOW: Duration = Duration::from_secs(600);
/// How long Nix waits for a host that may be off, and how long after that it is not asked again.
const REACH: Duration = Duration::from_secs(5);
const AWAY: Duration = Duration::from_secs(60);
/// What Nix is told then, so that it goes on without a warning: this is a cache, as harmonia says it, and it
/// has nothing. Nix remembers the first for days and the second for the minute that nix/shops.nix sets.
const CACHE: &[u8] = b"HTTP/1.1 200 OK\r\nConnection: close\r\n\r\nStoreDir: /nix/store\nWantMassQuery: 1\nPriority: 30\n";
const NOTHING: &[u8] = b"HTTP/1.1 404 The other host does not answer\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
/// The commands of other hosts that run here at once.
static RUNNING: Semaphore = Semaphore::const_new(4);

/// A host of the config.
#[derive(Debug, Clone, PartialEq)]
struct Host {
    id: EndpointId,
    /// Whether it may read here.
    read: bool,
    /// Whether the launcher's commits travel to and from it.
    commits: bool,
    /// Whether notes for roles travel to and from it.
    messages: bool,
    /// Whether it may follow the sessions here, and they its own.
    sessions: bool,
    /// Whether the user's words travel to and from it.
    words: bool,
    /// Whether the devices paired with it may do here what `sessions` and `words` let it do.
    devices: bool,
    /// Whether it may read the Nix store here, and the port its own is at here.
    packages: Option<u16>,
}

type Hosts = BTreeMap<String, Host>;

/// A container's connection.
type Local = Join<BufReader<OwnedReadHalf>, OwnedWriteHalf>;

struct Unit {
    hosts: Hosts,
    /// The containers that wait to serve commits, the newest last.
    waiting: Mutex<Vec<Local>>,
    /// The containers that wait to take notes, the newest last.
    takers: Mutex<Vec<Local>>,
    /// The containers that wait to serve a session, the newest last.
    sitters: Mutex<Vec<Local>>,
    /// The editors that wait to take the user's words, the newest last.
    hearers: Mutex<Vec<Local>>,
    /// When each host sent its last notes.
    sent: Mutex<BTreeMap<String, Vec<Instant>>>,
    /// Where harmonia listens, the Nix store of this host.
    store: PathBuf,
    /// Where the ready mark of this host is.
    ready: PathBuf,
}

/// The directory of this user's state.
fn state() -> Result<PathBuf> {
    Ok(match env::var_os("XDG_STATE_HOME") {
        Some(dir) => dir.into(),
        None => PathBuf::from(env::var_os("HOME").context("no HOME")?).join(".local/state"),
    })
}

impl Unit {
    fn new(hosts: Hosts) -> Arc<Self> {
        Arc::new(Unit {
            hosts,
            waiting: Mutex::default(),
            takers: Mutex::default(),
            sitters: Mutex::default(),
            hearers: Mutex::default(),
            sent: Mutex::default(),
            store: PathBuf::from(env::var_os("XDG_RUNTIME_DIR").unwrap_or_default()).join("neomoon-store/sock"),
            ready: state().unwrap_or_default().join("neomoon/ready"),
        })
    }

    /// Take the note V of the host NAME to a container here: `{"ok": HOW}` or `{"refused": WHY}`.
    async fn note(&self, name: &str, v: &Value) -> Value {
        let full = {
            let mut sent = self.sent.lock().unwrap();
            let times = sent.entry(name.to_owned()).or_default();
            times.retain(|t| t.elapsed() < WINDOW);
            let full = times.len() >= NOTES;
            if !full {
                times.push(Instant::now());
            }
            full
        };
        if full {
            return refused(&format!("too many notes: at most {NOTES} in {} minutes", WINDOW.as_secs() / 60));
        }
        let (to, msg) = match note(v) {
            Ok(note) => note,
            Err(why) => return refused(&why),
        };
        tell(&self.takers, json!({"from": name, "to": to, "msg": msg}), "no container takes notes there now").await
    }

    /// Take the words V of the user on the host NAME to an editor here.
    async fn words(&self, name: &str, v: &Value) -> Value {
        match words(v) {
            Err(why) => refused(why),
            Ok((to, id, text)) => {
                let told = json!({"from": name, "to": to, "id": id, "text": text});
                tell(&self.hearers, told, "no editor runs there now").await
            }
        }
    }
}

/// Tell TOLD to a container of WAITING and give its answer; NOBODY is why there is none.
async fn tell(waiting: &Mutex<Vec<Local>>, told: Value, nobody: &str) -> Value {
    loop {
        let next = waiting.lock().unwrap().pop();
        let Some(mut container) = next else {
            return refused(nobody);
        };
        // one that went away since it asked cannot be told: the next one
        if say(&mut container, told.clone()).await.is_err() {
            continue;
        }
        if let Ok(Ok((said, _))) = timeout(CONNECT, line(&mut container)).await
            && (said["ok"].is_string() || said["refused"].is_string())
        {
            return said;
        }
        return refused("the container there gave no answer: it may or may not have arrived");
    }
}

/// The role, the id and the text of the user's words V, or why they are refused.
fn words(v: &Value) -> Result<(&str, &str, &str), &'static str> {
    let (Some(to), Some(id), Some(text)) = (v["to"].as_str(), v["id"].as_str(), v["text"].as_str()) else {
        return Err("that is no message");
    };
    if !role(to) {
        return Err("that is no role's name");
    }
    if !(1..=64).contains(&id.len()) || !id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-') {
        return Err("that is no message's id");
    }
    if text.is_empty() || text.len() > WORDS {
        return Err("a message to another host has 1 to 16000 bytes");
    }
    Ok((to, id, text))
}

fn refused(why: &str) -> Value {
    json!({"refused": why})
}

fn role(name: &str) -> bool {
    (1..=32).contains(&name.len()) && name.bytes().all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_' || b == b'-')
}

/// Whether NAME is one the gateway gives a paired device.
fn device(name: &str) -> bool {
    role(name) && !name.starts_with('-') && !name.contains('_')
}

/// The role whose session V asks for and, when it is a paired device that asks, its name.
fn session(v: &Value) -> Option<(&str, Option<&str>)> {
    match v {
        Value::Object(_) => Some((v["of"].as_str()?, Some(v["device"].as_str()?))),
        _ => Some((v.as_str()?, None)),
    }
}

/// The role a note is for and the line its bus shows, or why the note is refused. The line is printable
/// ASCII, which is all the bus carries.
fn note(v: &Value) -> Result<(&str, String), String> {
    let (Some(to), Some(by), Some(text)) = (v["to"].as_str(), v["role"].as_str(), v["text"].as_str()) else {
        return Err("that is no note".into());
    };
    if !role(to) || !role(by) {
        return Err("that is no role's name".into());
    }
    if text.is_empty() || !text.bytes().all(|b| (0x20..0x7f).contains(&b)) {
        return Err("plain text only: one line of printable ASCII".into());
    }
    if text.len() > TEXT {
        return Err(format!("too long: {} characters, at most {TEXT}", text.len()));
    }
    Ok((to, format!("from a role that calls itself {by} (unproven): {text}")))
}

fn hosts(text: &str) -> Result<Hosts> {
    let json: Value = serde_json::from_str(text)?;
    json.as_object()
        .context("not an object of hosts")?
        .iter()
        .map(|(name, h)| {
            let id = h["id"].as_str().with_context(|| format!("{name}: no id"))?;
            let id = EndpointId::from_str(id).ok().with_context(|| format!("{name}: bad id"))?;
            let on = |flag: &str| h[flag] == json!(true);
            let packages = h["packages"].as_u64().and_then(|p| p.try_into().ok());
            let host = Host {
                id,
                read: on("read"),
                commits: on("commits"),
                messages: on("messages"),
                sessions: on("sessions"),
                words: on("words"),
                devices: on("devices"),
                packages,
            };
            Ok((name.clone(), host))
        })
        .collect()
}

/// The host ID, when it may do anything here.
fn guest<'a>(hosts: &'a Hosts, id: &EndpointId) -> Option<(&'a str, &'a Host)> {
    let any = |h: &Host| h.read || h.commits || h.messages || h.sessions || h.words || h.packages.is_some();
    hosts.iter().find(|(_, h)| h.id == *id && any(h)).map(|(name, h)| (name.as_str(), h))
}

/// This host's key, made on the first run.
fn secret(dir: &Path) -> Result<SecretKey> {
    let file = dir.join("secret");
    if let Ok(text) = fs::read_to_string(&file) {
        return SecretKey::from_str(text.trim()).ok().with_context(|| format!("{} is no key", file.display()));
    }
    fs::DirBuilder::new().recursive(true).mode(0o700).create(dir)?;
    let key = SecretKey::generate();
    let hex: String = key.to_bytes().iter().map(|b| format!("{b:02x}")).collect();
    fs::OpenOptions::new().write(true).create_new(true).mode(0o600).open(&file)?.write_all(hex.as_bytes())?;
    Ok(key)
}

/// KEY as Nix's own form of a signing key, in DIR for harmonia. Its public half is the id in base64.
fn store_key(dir: &Path, key: &SecretKey) -> Result<()> {
    let id = key.public();
    let pair = [key.to_bytes().as_slice(), id.as_bytes()].concat();
    let text = format!("neomoon-{}:{}", &id.to_string()[..8], BASE64.encode(&pair));
    let new = dir.join(".store-key.new");
    let _ = fs::remove_file(&new);
    fs::OpenOptions::new().write(true).create_new(true).mode(0o600).open(&new)?.write_all(text.as_bytes())?;
    Ok(fs::rename(&new, dir.join("store-key"))?)
}

/// Leave ID where the containers read it. They write that directory too: a link one of them left there
/// is replaced, never followed.
fn publish(dir: &Path, id: &str) -> Result<()> {
    fs::create_dir_all(dir)?;
    let new = dir.join(".id.new");
    let _ = fs::remove_file(&new);
    fs::OpenOptions::new().write(true).create_new(true).open(&new)?.write_all(format!("{id}\n").as_bytes())?;
    Ok(fs::rename(&new, dir.join("id"))?)
}

/// One JSON line of R, at most REQUEST bytes, and R with what follows the line.
async fn line<R: AsyncRead + Unpin>(r: R) -> Result<(Value, BufReader<R>)> {
    let mut text = String::new();
    let mut r = BufReader::new(r);
    (&mut r).take(REQUEST).read_line(&mut text).await?;
    ensure!(text.ends_with('\n'), "no request, or too long a one");
    Ok((serde_json::from_str(&text)?, r))
}

async fn say(w: &mut (impl AsyncWrite + Unpin), v: Value) -> Result<()> {
    w.write_all(format!("{v}\n").as_bytes()).await?;
    Ok(w.flush().await?)
}

fn argv(v: &Value) -> Result<Vec<String>> {
    v["argv"]
        .as_array()
        .and_then(|a| a.iter().map(|x| x.as_str().map(str::to_owned)).collect())
        .context("argv is no list of words")
}

/// Run ARGV, which `read::check` passed, and tell W what it says and how it ends.
async fn run(argv: &[String], w: &mut (impl AsyncWrite + Unpin)) -> Result<String> {
    let mut command = Command::new(&argv[0]);
    command
        .args(&argv[1..])
        .current_dir("/")
        .env_clear()
        .env("PATH", "/run/current-system/sw/bin:/usr/bin:/bin")
        .env("LC_ALL", "C.UTF-8")
        .env("SYSTEMD_PAGER", "")
        .env("SYSTEMD_COLORS", "0")
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .kill_on_drop(true);
    for name in ["HOME", "USER", "XDG_RUNTIME_DIR", "DBUS_SESSION_BUS_ADDRESS"] {
        if let Some(v) = env::var_os(name) {
            command.env(name, v);
        }
    }
    let mut child = match command.spawn() {
        Ok(c) => c,
        Err(e) => {
            say(w, json!({"refused": format!("{} does not run there: {e}", argv[0])})).await?;
            return Ok("did not run".into());
        }
    };
    let (tx, mut rx) = mpsc::channel::<(&str, Vec<u8>)>(16);
    let pipe = |name: &'static str, mut from: Box<dyn AsyncRead + Send + Unpin>| {
        let tx = tx.clone();
        tokio::spawn(async move {
            let mut buf = vec![0; 8192];
            while let Ok(n @ 1..) = from.read(&mut buf).await {
                if tx.send((name, buf[..n].to_vec())).await.is_err() {
                    break;
                }
            }
        });
    };
    pipe("out", Box::new(child.stdout.take().context("no stdout")?));
    pipe("err", Box::new(child.stderr.take().context("no stderr")?));
    drop(tx);
    let mut sent = 0;
    let mut cut = None;
    // a character may be split between two pieces: the rest waits for the next one
    let mut rest: BTreeMap<&str, Vec<u8>> = BTreeMap::new();
    let ended = timeout(LIMIT, async {
        while let Some((name, bytes)) = rx.recv().await {
            sent += bytes.len();
            let held = rest.entry(name).or_default();
            held.extend(bytes);
            let whole = match std::str::from_utf8(held) {
                Err(e) if e.error_len().is_none() => e.valid_up_to(),
                _ => held.len(),
            };
            let text: Vec<u8> = held.drain(..whole).collect();
            say(w, json!({name: String::from_utf8_lossy(&text)})).await?;
            if sent > OUTPUT {
                cut = Some(format!("cut after {} kB", OUTPUT / 1024));
                break;
            }
        }
        anyhow::Ok(())
    })
    .await;
    match ended {
        Ok(done) => done?,
        Err(_) => cut = Some(format!("ended after {} s", LIMIT.as_secs())),
    }
    if let Some(why) = cut {
        let _ = child.kill().await;
        say(w, json!({"err": format!("\n[{why}]\n")})).await?;
        say(w, json!({"exit": 124})).await?;
        return Ok(why);
    }
    let code = child.wait().await?.code().unwrap_or(-1);
    say(w, json!({"exit": code})).await?;
    Ok(format!("exit {code}"))
}

/// Join PEER, a stream of another host, to a container of WAITING, which is told TOLD first. An editor and
/// the devices ask for all their sessions at once, more than wait: the next container is back in a moment.
async fn hand(told: Value, peer: &mut (impl AsyncRead + AsyncWrite + Unpin), waiting: &Mutex<Vec<Local>>, limit: Duration) -> Result<String> {
    let asked = Instant::now();
    loop {
        let next = waiting.lock().unwrap().pop();
        let Some(mut container) = next else {
            if asked.elapsed() < BACK {
                sleep(Duration::from_millis(50)).await;
                continue;
            }
            say(peer, json!({"refused": "no container there serves that now"})).await?;
            return Ok("nobody serves it".into());
        };
        // one that went away since it asked cannot be told: the next one
        if say(&mut container, told.clone()).await.is_err() {
            continue;
        }
        say(peer, json!({"ok": true})).await?;
        let (_, sent) = timeout(limit, copy_bidirectional(peer, &mut container)).await.context("it took too long")??;
        return Ok(format!("{} kB sent", sent.div_ceil(1024)));
    }
}

/// The other end: the requests of CONN, one stream each.
async fn serve(conn: Connection, unit: Arc<Unit>) -> Result<()> {
    let Some((name, host)) = guest(&unit.hosts, &conn.remote_id()).map(|(n, h)| (n.to_owned(), h.clone())) else {
        eprintln!("neomoon-run: refused {}: no host that may ask here", conn.remote_id());
        conn.close(1u32.into(), b"this host does not let you in");
        return Ok(());
    };
    while let Ok((mut send, recv)) = conn.accept_bi().await {
        let (name, host, unit) = (name.clone(), host.clone(), unit.clone());
        tokio::spawn(async move {
            let done: Result<()> = async {
                let (request, recv) = timeout(CONNECT, line(recv)).await??;
                if request["commits"] == json!(true) {
                    let how = if host.commits {
                        hand(json!({"from": name}), &mut join(recv, &mut send), &unit.waiting, FETCH).await?
                    } else {
                        say(&mut send, json!({"refused": "that host does not share its commits with this one"})).await?;
                        "refused".into()
                    };
                    eprintln!("neomoon-run: {name}: commits: {how}");
                    let _ = send.finish(); // already, when the container said its last
                    let _ = send.stopped().await;
                    return Ok(());
                }
                if let Some((of, by)) = session(&request["session"]) {
                    let no = match by {
                        None if !host.sessions => Some(json!({"refused": "that host does not show its sessions to this one", "sessions": false})),
                        Some(by) if !device(by) => Some(refused("that is no device's name")),
                        Some(_) if !host.sessions || !host.devices => {
                            Some(json!({"refused": "that host does not show its sessions to the devices paired with this one", "devices": false}))
                        }
                        _ if !of.is_empty() && !role(of) => Some(refused("that is no role's name")),
                        _ => None,
                    };
                    let who = by.map_or(name.clone(), |by| format!("{name}, its device {by:?}"));
                    let how = if let Some(no) = no {
                        say(&mut send, no).await?;
                        "refused".into()
                    } else {
                        eprintln!("neomoon-run: {who}: session {of:?}: asked for");
                        let told = json!({"from": name, "session": of, "messages": host.messages});
                        hand(told, &mut join(recv, &mut send), &unit.sitters, Duration::MAX).await?
                    };
                    eprintln!("neomoon-run: {who}: session {of:?}: {how}");
                    let _ = send.finish();
                    let _ = send.stopped().await;
                    return Ok(());
                }
                if request["packages"] == json!(true) {
                    let peer = &mut join(recv, &mut send);
                    if host.packages.is_none() {
                        say(peer, refused("that host does not share its packages with this one")).await?;
                    } else if let Ok(mut store) = UnixStream::connect(&unit.store).await {
                        say(peer, json!({"ok": true})).await?;
                        let (_, sent) = copy_bidirectional(peer, &mut store).await?;
                        eprintln!("neomoon-run: {name}: packages: {} kB sent", sent.div_ceil(1024));
                    } else {
                        say(peer, refused("neomoon-store does not run there")).await?;
                    }
                    let _ = send.finish();
                    let _ = send.stopped().await;
                    return Ok(());
                }
                if request["ready"] == json!(true) {
                    let how = if host.packages.is_some() {
                        ready::send(&unit.ready, &mut send).await?
                    } else {
                        say(&mut send, refused("that host does not share its packages with this one")).await?;
                        "refused".into()
                    };
                    eprintln!("neomoon-run: {name}: ready: {how}");
                    send.finish()?;
                    let _ = send.stopped().await;
                    return Ok(());
                }
                if let Some(note) = request.get("note") {
                    let answer = if host.messages { unit.note(&name, note).await } else { refused("that host takes no notes from this one") };
                    eprintln!("neomoon-run: {name}: note: {answer}");
                    say(&mut send, answer).await?;
                    send.finish()?;
                    let _ = send.stopped().await;
                    return Ok(());
                }
                if let Some(words) = request.get("words") {
                    let by = words.get("device").map(|by| by.as_str().unwrap_or(""));
                    let answer = match by {
                        _ if !host.words => refused("that host takes no words of the user from this one"),
                        None => unit.words(&name, words).await,
                        Some(by) if !device(by) => refused("that is no device's name"),
                        Some(_) if !host.devices => refused("that host takes no words from the devices paired with this one"),
                        Some(_) => unit.words(&name, &words["say"]).await,
                    };
                    let who = by.map_or(name.clone(), |by| format!("{name}, its device {by:?}"));
                    eprintln!("neomoon-run: {who}: words: {answer}");
                    say(&mut send, answer).await?;
                    send.finish()?;
                    let _ = send.stopped().await;
                    return Ok(());
                }
                let argv = argv(&request)?;
                let shown = argv.join(" ").replace(|c: char| c.is_control(), "?");
                let allowed = if host.read { read::check(&argv) } else { Err("that host does not let this one read".into()) };
                let how = match allowed {
                    Err(why) => {
                        say(&mut send, json!({"refused": why})).await?;
                        "refused".into()
                    }
                    Ok(()) => {
                        let _one = RUNNING.acquire().await?;
                        run(&argv, &mut send).await?
                    }
                };
                eprintln!("neomoon-run: {name}: {shown}: {how}");
                send.finish()?;
                let _ = send.stopped().await;
                Ok(())
            }
            .await;
            if let Err(e) = done {
                eprintln!("neomoon-run: {name}: {e:#}");
            }
        });
    }
    Ok(())
}

/// Send REQUEST to the host at ADDR and pass what it answers on to W.
async fn ask(endpoint: &Endpoint, addr: impl Into<EndpointAddr>, request: Value, w: &mut (impl AsyncWrite + Unpin)) -> Result<()> {
    let conn = timeout(CONNECT, endpoint.connect(addr, ALPN)).await.context("it does not answer: is it on?")??;
    let (mut send, mut recv) = conn.open_bi().await?;
    say(&mut send, request).await?;
    send.finish()?;
    let copied = tokio::io::copy(&mut recv, w).await;
    conn.close(0u32.into(), b"done");
    ensure!(copied.context("it does not let this host in, or the connection ended")? > 0, "it gave no answer");
    Ok(())
}

/// Join CONTAINER to the one that serves REQUEST, commits or a session, on the host at ADDR. An error is
/// one from before that.
async fn fetch(
    endpoint: &Endpoint,
    addr: impl Into<EndpointAddr>,
    request: Value,
    container: &mut (impl AsyncRead + AsyncWrite + Unpin),
    limit: Duration,
) -> Result<()> {
    let conn = timeout(CONNECT, endpoint.connect(addr, ALPN)).await.context("it does not answer: is it on?")??;
    let (mut send, recv) = conn.open_bi().await?;
    say(&mut send, request).await?;
    // both ends notice a stream that breaks off; there is nobody else to tell
    if let Ok(Err(e)) = timeout(limit, copy_bidirectional(container, &mut join(recv, send))).await {
        eprintln!("neomoon-run: a stream broke off: {e}");
    }
    conn.close(0u32.into(), b"done");
    Ok(())
}

/// Join NIX, a connection to the port of a host's packages, to harmonia on the host at ADDR. GONE is when
/// that host last gave no answer.
async fn packages(endpoint: &Endpoint, addr: impl Into<EndpointAddr>, nix: &mut TcpStream, gone: &Mutex<Option<Instant>>) -> Result<()> {
    let away = gone.lock().unwrap().is_some_and(|t| t.elapsed() < AWAY);
    let reach = async {
        ensure!(!away, "it gave no answer a moment ago");
        let conn = endpoint.connect(addr, ALPN).await?;
        let (mut send, recv) = conn.open_bi().await?;
        say(&mut send, json!({"packages": true})).await?;
        let (said, recv) = line(recv).await?;
        ensure!(said["ok"] == json!(true), "{}", said["refused"]);
        anyhow::Ok((conn, join(recv, send)))
    };
    match timeout(REACH, reach).await.context("it does not answer: is it on?").flatten() {
        Ok((conn, mut store)) => {
            // Nix leaves its connections open and drops them at the end: no error
            let _ = copy_bidirectional(nix, &mut store).await;
            conn.close(0u32.into(), b"done");
            Ok(())
        }
        Err(e) => {
            if !away {
                *gone.lock().unwrap() = Some(Instant::now());
            }
            // an answer before the question would be a broken connection to Nix, which tries that again
            let mut asked = BufReader::new(&mut *nix).take(REQUEST);
            let (mut what, mut rest) = (String::new(), String::new());
            asked.read_line(&mut what).await?;
            while asked.read_line(&mut rest).await? > 2 {
                rest.clear();
            }
            nix.write_all(if what.starts_with("GET /nix-cache-info ") { CACHE } else { NOTHING }).await?;
            nix.shutdown().await?;
            if away { Ok(()) } else { Err(e) }
        }
    }
}

/// The asking end: one request of a container; EDITOR when it came through the editors' own socket.
async fn local(stream: UnixStream, endpoint: Endpoint, unit: Arc<Unit>, editor: bool) -> Result<()> {
    let (r, w) = stream.into_split();
    let (request, r) = timeout(CONNECT, line(r)).await??;
    let mut w = join(r, w);
    let hosts = &unit.hosts;
    let commits = request["commits"] == json!(true);
    let note = !request["note"].is_null();
    let session = !request["session"].is_null();
    let words = !request["words"].is_null();
    if words != editor {
        let why = if words { "only the user's editor sends their words" } else { "this socket carries the user's words only" };
        return say(&mut w, refused(why)).await;
    }
    if words && request["serve"] == json!(true) {
        let mut waiting = unit.hearers.lock().unwrap();
        if waiting.len() == WAITING {
            waiting.remove(0);
        }
        waiting.push(w);
        return Ok(());
    }
    if (commits || note || session) && request["serve"] == json!(true) {
        let mut waiting = if commits {
            &unit.waiting
        } else if note {
            &unit.takers
        } else {
            &unit.sitters
        }
        .lock()
        .unwrap();
        if waiting.len() == WAITING {
            waiting.remove(0);
        }
        waiting.push(w);
        return Ok(());
    }
    let name = request["host"].as_str().unwrap_or("");
    if name.is_empty() && !note && !session && !words && (commits || !hosts.is_empty()) {
        let names: String = hosts.iter().filter(|(_, h)| h.commits || !commits).map(|(name, _)| format!("{name}\n")).collect();
        let writable: Vec<_> = hosts.iter().filter(|(_, h)| h.words).map(|(name, _)| name).collect();
        let agents: Vec<_> = hosts.iter().filter(|(_, h)| h.sessions && h.messages).map(|(name, _)| name).collect();
        let ids: BTreeMap<_, _> = hosts.iter().map(|(name, h)| (name, h.id.to_string())).collect();
        say(&mut w, json!({"out": names, "words": writable, "agents": agents, "ids": ids})).await?;
        return say(&mut w, json!({"exit": 0})).await;
    }
    let done = match hosts.get(name) {
        None => Err(anyhow::anyhow!(
            "no host {name:?}: {}",
            if hosts.is_empty() { "none is set up (docs/remote-run.md)".into() } else { hosts.keys().cloned().collect::<Vec<_>>().join(", ") }
        )),
        Some(host) if commits && !host.commits => Err(anyhow::anyhow!("{name}: this host does not share its commits with it")),
        Some(host) if commits => fetch(&endpoint, host.id, json!({"commits": true}), &mut w, FETCH).await.with_context(|| name.to_owned()),
        Some(host) if session && !host.sessions => Err(anyhow::anyhow!("{name}: this host follows no sessions there: it has no `sessions`")),
        Some(host) if session => {
            fetch(&endpoint, host.id, json!({"session": request["session"]}), &mut w, Duration::MAX).await.with_context(|| name.to_owned())
        }
        Some(host) if note && !host.messages => Err(anyhow::anyhow!("{name}: this host sends it no notes: it has no `messages`")),
        Some(host) if note => ask(&endpoint, host.id, json!({"note": request["note"]}), &mut w).await.with_context(|| name.to_owned()),
        Some(host) if words && !host.words => Err(anyhow::anyhow!("{name}: this host sends it no words of the user: it has no `words`")),
        Some(host) if words => ask(&endpoint, host.id, json!({"words": request["words"]}), &mut w).await.with_context(|| name.to_owned()),
        Some(host) => match argv(&request) {
            Ok(argv) => ask(&endpoint, host.id, json!({"argv": argv}), &mut w).await.with_context(|| name.to_owned()),
            Err(e) => Err(e),
        },
    };
    if let Err(e) = done {
        say(&mut w, json!({"refused": format!("{e:#}")})).await?;
    }
    Ok(())
}

/// The socket `sock` in DIR, for this user alone, and its path.
fn listen(dir: &Path) -> Result<(PathBuf, UnixListener)> {
    let socket = dir.join("sock");
    let _ = fs::remove_file(&socket);
    let listener = UnixListener::bind(&socket)?;
    fs::set_permissions(&socket, fs::Permissions::from_mode(0o600))?;
    Ok((socket, listener))
}

#[tokio::main]
async fn main() -> Result<()> {
    let args: Vec<String> = env::args().skip(1).collect();
    if let [cmd, host, dir] = &args[..]
        && cmd == "ready"
    {
        return ready::take(&ready::socket(env::var_os("XDG_RUNTIME_DIR"))?, host, Path::new(dir)).await;
    }
    let home = PathBuf::from(env::var_os("HOME").context("no HOME")?);
    let state = state()?;
    let key = secret(&state.join("neomoon/run"))?;
    store_key(&state.join("neomoon/run"), &key)?;
    let dir = home.join("claude/.services/remote-run");
    if let Err(e) = publish(&dir, &key.public().to_string()) {
        eprintln!("neomoon-run: the id is not in {}: {e:#}", dir.display());
    }
    match args[..] {
        [] => {}
        [ref id] if id == "id" => {
            println!("{}", key.public());
            return Ok(());
        }
        _ => bail!("usage: neomoon-run [id | ready HOST DIR]"),
    }
    let config = env::var_os("XDG_CONFIG_HOME").map_or_else(|| home.join(".config"), PathBuf::from).join("neomoon/hosts.json");
    let text = fs::read_to_string(&config).with_context(|| format!("reading {}", config.display()))?;
    let unit = Unit::new(hosts(&text).with_context(|| config.display().to_string())?);

    fs::create_dir_all(&dir)?;
    let (socket, listener) = listen(&dir)?;
    // in no container but the editors', so not under ~/claude
    let private = state.join("neomoon/words");
    fs::DirBuilder::new().recursive(true).mode(0o700).create(&private)?;
    let (editors, words) = listen(&private)?;

    let endpoint = Endpoint::builder(presets::N0).secret_key(key).alpns(vec![ALPN.to_vec()]).bind().await?;
    eprintln!("neomoon-run: {}, hosts: {}", endpoint.id(), unit.hosts.keys().cloned().collect::<Vec<_>>().join(", "));
    for (name, host) in &unit.hosts {
        let Some(port) = host.packages else { continue };
        // the rest goes on without it
        let listener = match TcpListener::bind(("127.0.0.1", port)).await {
            Ok(l) => l,
            Err(e) => {
                eprintln!("neomoon-run: {name}: no packages at port {port}: {e}");
                continue;
            }
        };
        let (endpoint, name, id, gone) = (endpoint.clone(), name.clone(), host.id, Arc::new(Mutex::default()));
        tokio::spawn(async move {
            loop {
                let Ok((mut nix, _)) = listener.accept().await else { continue };
                let (endpoint, name, gone) = (endpoint.clone(), name.clone(), gone.clone());
                tokio::spawn(async move {
                    if let Err(e) = packages(&endpoint, id, &mut nix, &gone).await {
                        eprintln!("neomoon-run: {name}: packages: {e:#}");
                    }
                });
            }
        });
    }
    tokio::spawn(ready::serve(endpoint.clone(), unit.clone()));
    let mut term = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())?;
    loop {
        tokio::select! {
            incoming = endpoint.accept() => {
                let Some(incoming) = incoming else { break };
                let unit = unit.clone();
                tokio::spawn(async move {
                    if let Ok(conn) = incoming.await { let _ = serve(conn, unit).await; }
                });
            }
            asked = listener.accept() => {
                let (endpoint, unit) = (endpoint.clone(), unit.clone());
                if let Ok((stream, _)) = asked {
                    tokio::spawn(async move {
                        if let Err(e) = local(stream, endpoint, unit, false).await { eprintln!("neomoon-run: {e:#}"); }
                    });
                }
            }
            asked = words.accept() => {
                let (endpoint, unit) = (endpoint.clone(), unit.clone());
                if let Ok((stream, _)) = asked {
                    tokio::spawn(async move {
                        if let Err(e) = local(stream, endpoint, unit, true).await { eprintln!("neomoon-run: words: {e:#}"); }
                    });
                }
            }
            _ = term.recv() => break,
        }
    }
    let _ = fs::remove_file(&socket);
    let _ = fs::remove_file(&editors);
    endpoint.close().await;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    pub async fn endpoint() -> Endpoint {
        Endpoint::builder(presets::N0DisableRelay).alpns(vec![ALPN.to_vec()]).bind().await.unwrap()
    }

    /// What a host whose config is HOSTS answers CLIENT for WORDS, as JSON lines.
    async fn answer(client: &Endpoint, hosts: Hosts, words: &str) -> Result<Vec<Value>> {
        let server = endpoint().await;
        let addr = server.addr();
        tokio::spawn(async move {
            let conn = server.accept().await.unwrap().await.unwrap();
            serve(conn, Unit::new(hosts)).await.unwrap();
            // as the unit does, it stays: a dropped endpoint tells nobody that it closed
            server.close().await;
        });
        let argv: Vec<String> = words.split(' ').map(str::to_owned).collect();
        let mut out = vec![];
        ask(client, addr, json!({"argv": argv}), &mut out).await?;
        Ok(String::from_utf8(out)?.lines().map(|l| serde_json::from_str(l).unwrap()).collect())
    }

    pub fn one(id: EndpointId, read: bool) -> Hosts {
        BTreeMap::from([("laptop".to_owned(), Host { id, read, commits: false, messages: false, sessions: false, words: false, devices: false, packages: None })])
    }

    /// What Nix gets that asks a host for WHAT of its packages; SHARES says whether that host gives them, and
    /// RUNS whether harmonia runs there.
    async fn bought(shares: bool, runs: bool, what: &str) -> String {
        let (client, server) = (endpoint().await, endpoint().await);
        let addr = server.addr();
        let dir = env::temp_dir().join(format!("nr-{}-{shares}-{runs}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let mut hosts = one(client.id(), true);
        hosts.get_mut("laptop").unwrap().packages = shares.then_some(1);
        let mut unit = Arc::into_inner(Unit::new(hosts)).unwrap();
        unit.store = dir.join("sock");
        let _ = fs::remove_file(&unit.store);
        let store = runs.then(|| UnixListener::bind(&unit.store).unwrap());
        tokio::spawn(async move {
            let (mut asked, _) = store.unwrap().accept().await.unwrap();
            let mut text = vec![0; 64];
            let n = asked.read(&mut text).await.unwrap();
            asked.write_all(&[b"you said ", &text[..n]].concat()).await.unwrap();
        });
        tokio::spawn(async move {
            let conn = server.accept().await.unwrap().await.unwrap();
            serve(conn, Arc::new(unit)).await.unwrap();
        });
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let mut nix = TcpStream::connect(listener.local_addr().unwrap()).await.unwrap();
        let (mut ours, _) = listener.accept().await.unwrap();
        nix.write_all(format!("GET /{what} HTTP/1.1\r\nHost: x\r\n\r\n").as_bytes()).await.unwrap();
        nix.shutdown().await.unwrap(); // as Nix does once it has its answers
        let gone = Mutex::default();
        let done = packages(&client, addr, &mut ours, &gone).await;
        drop(ours);
        let mut got = String::new();
        nix.read_to_string(&mut got).await.unwrap();
        assert_eq!(done.is_err(), !(shares && runs));
        assert_eq!(gone.lock().unwrap().is_some(), done.is_err());
        fs::remove_dir_all(&dir).unwrap();
        got
    }

    #[tokio::test]
    async fn packages_come_from_a_host_that_shares_them_and_else_nix_goes_on_without() {
        assert_eq!(bought(true, true, "x").await, "you said GET /x HTTP/1.1\r\nHost: x\r\n\r\n");
        for (shares, runs) in [(false, true), (true, false)] {
            assert!(bought(shares, runs, "x.narinfo").await.starts_with("HTTP/1.1 404 "));
            assert!(bought(shares, runs, "nix-cache-info").await.contains("\r\n\r\nStoreDir: /nix/store\n"));
        }
    }

    #[test]
    fn nix_trusts_the_id_a_host_is_named_by() {
        let dir = env::temp_dir().join(format!("nr-key-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let key = SecretKey::generate();
        store_key(&dir, &key).unwrap();
        store_key(&dir, &key).unwrap();
        let text = fs::read_to_string(dir.join("store-key")).unwrap();
        let (name, pair) = text.split_once(':').unwrap();
        assert!(key.public().to_string().starts_with(name.strip_prefix("neomoon-").unwrap()));
        assert_eq!(&BASE64.decode(pair.as_bytes()).unwrap()[32..], key.public().as_bytes());
        fs::remove_dir_all(&dir).unwrap();
    }

    /// Both ends of a container's connection: the unit's, and the container's own.
    fn container() -> (Local, UnixStream) {
        let (unit, own) = UnixStream::pair().unwrap();
        let (r, w) = unit.into_split();
        (join(BufReader::new(r), w), own)
    }

    /// What a container gets that asks a host for its commits, saying SAYS. On that host COMMITS says
    /// whether it shares them, and WAITING serve them.
    async fn fetched(commits: bool, waiting: Vec<Local>, says: &[u8]) -> String {
        let (client, server) = (endpoint().await, endpoint().await);
        let addr = server.addr();
        let unit = Unit::new(BTreeMap::from([("laptop".to_owned(), Host { id: client.id(), read: true, commits, messages: false, sessions: false, words: false, devices: false, packages: None })]));
        *unit.waiting.lock().unwrap() = waiting;
        tokio::spawn(async move {
            let conn = server.accept().await.unwrap().await.unwrap();
            serve(conn, unit).await.unwrap();
        });
        let (mut joined, mut own) = container();
        let asked = tokio::spawn(async move { fetch(&client, addr, json!({"commits": true}), &mut joined, FETCH).await });
        own.write_all(says).await.unwrap();
        own.shutdown().await.unwrap();
        let mut got = String::new();
        timeout(Duration::from_secs(10), own.read_to_string(&mut got)).await.unwrap().unwrap();
        asked.await.unwrap().unwrap();
        got
    }

    #[tokio::test]
    async fn commits_go_through_to_a_container_that_still_waits() {
        let (first, mut own) = container();
        let (gone, _) = container();
        let served = tokio::spawn(async move {
            let mut heard = String::new();
            own.read_to_string(&mut heard).await.unwrap();
            own.write_all(b"a pack").await.unwrap();
            heard
        });
        let got = fetched(true, vec![first, gone], b"wants").await;
        assert_eq!(got, "{\"ok\":true}\na pack");
        assert_eq!(served.await.unwrap(), "{\"from\":\"laptop\"}\nwants");
    }

    #[tokio::test]
    async fn commits_are_refused_without_the_flag_or_a_container() {
        assert!(fetched(false, vec![container().0], b"").await.contains("does not share"));
        assert!(fetched(true, vec![], b"").await.contains("no container"));
    }

    /// A container on a host whose config names it `laptop`, with SESSIONS, that asks for the session OF;
    /// WAITING serve them there.
    async fn followed(sessions: bool, waiting: Vec<Local>, of: &str) -> UnixStream {
        joined(sessions, false, waiting, json!(of)).await
    }

    /// The same for the request SESSION, on a host whose config has SESSIONS and DEVICES.
    async fn joined(sessions: bool, devices: bool, waiting: Vec<Local>, session: Value) -> UnixStream {
        let (client, server) = (endpoint().await, endpoint().await);
        let addr = server.addr();
        let host = Host { id: client.id(), read: false, commits: true, messages: true, sessions, words: true, devices, packages: None };
        let unit = Unit::new(BTreeMap::from([("laptop".to_owned(), host)]));
        *unit.sitters.lock().unwrap() = waiting;
        tokio::spawn(async move {
            let conn = server.accept().await.unwrap().await.unwrap();
            let _ = serve(conn, unit).await;
        });
        let (mut joined, own) = container();
        let request = json!({"session": session});
        tokio::spawn(async move { fetch(&client, addr, request, &mut joined, Duration::MAX).await });
        own
    }

    #[tokio::test]
    async fn a_session_is_followed_both_ways_until_an_end_goes() {
        let (first, mut serves) = container();
        let (gone, _) = container();
        let mut own = followed(true, vec![first, gone], "mechanic").await;
        assert_eq!(line(&mut serves).await.unwrap().0, json!({"from": "laptop", "session": "mechanic", "messages": true}));
        assert_eq!(line(&mut own).await.unwrap().0, json!({"ok": true}));
        for n in 0..3 {
            say(&mut own, json!({"op": n})).await.unwrap();
            assert_eq!(line(&mut serves).await.unwrap().0, json!({"op": n}));
            say(&mut serves, json!({"delta": n})).await.unwrap();
            assert_eq!(line(&mut own).await.unwrap().0, json!({"delta": n}));
        }
        drop(serves);
        let mut rest = String::new();
        timeout(Duration::from_secs(10), own.read_to_string(&mut rest)).await.expect("the end is told").unwrap();
        assert_eq!(rest, "");
    }

    #[tokio::test]
    async fn a_session_is_refused_without_the_flag_a_container_or_a_role() {
        for (sessions, waiting, of, why) in [
            (false, vec![container().0], "mechanic", "does not show"),
            (true, vec![], "mechanic", "no container"),
            (true, vec![container().0], "../user", "no role's name"),
        ] {
            let said = line(followed(sessions, waiting, of).await).await.unwrap().0;
            assert!(said["refused"].as_str().unwrap().contains(why), "{said}");
            assert_eq!(said["sessions"] == json!(false), !sessions, "the asker forgets the agents of such a host: {said}");
        }
    }

    #[tokio::test]
    async fn a_device_follows_a_session_only_where_the_host_lets_devices() {
        let asks = |of: &str, device: &str| json!({"of": of, "device": device});
        let (ours, mut serves) = container();
        let own = joined(true, true, vec![ours], asks("mechanic", "phone")).await;
        assert_eq!(line(&mut serves).await.unwrap().0, json!({"from": "laptop", "session": "mechanic", "messages": true}));
        assert_eq!(line(own).await.unwrap().0, json!({"ok": true}));
        // `devices` is false in the answer that the gateway forgets the host for
        for (sessions, devices, session, why, shut) in [
            (true, false, asks("mechanic", "phone"), "to the devices", true),
            (true, false, asks("", "phone"), "to the devices", true),
            (false, true, asks("mechanic", "phone"), "to the devices", true),
            (true, true, asks("mechanic", "../x"), "no device's name", false),
            (true, true, asks("../user", "phone"), "no role's name", false),
        ] {
            let (ours, _serves) = container();
            let said = line(joined(sessions, devices, vec![ours], session).await).await.unwrap().0;
            assert!(said["refused"].as_str().is_some_and(|w| w.contains(why)), "{said}");
            assert_eq!(said["devices"] == json!(false), shut, "{said}");
        }
    }

    #[tokio::test]
    async fn a_session_asked_for_while_every_container_is_busy_waits_for_the_next() {
        let (client, server) = (endpoint().await, endpoint().await);
        let addr = server.addr();
        let mut hosts = one(client.id(), false);
        hosts.get_mut("laptop").unwrap().sessions = true;
        let unit = Unit::new(hosts);
        let served = unit.clone();
        tokio::spawn(async move { serve(server.accept().await.unwrap().await.unwrap(), served).await });
        let (mut joined, own) = container();
        tokio::spawn(async move { fetch(&client, addr, json!({"session": "mechanic"}), &mut joined, Duration::MAX).await });
        sleep(Duration::from_millis(500)).await;
        let (ours, _serves) = container();
        unit.sitters.lock().unwrap().push(ours);
        assert_eq!(line(own).await.unwrap().0, json!({"ok": true}));
    }

    /// A unit whose config names CLIENT `laptop`, with MESSAGES, and where it listens.
    async fn noting(client: &Endpoint, messages: bool) -> (Arc<Unit>, EndpointAddr) {
        let server = endpoint().await;
        let addr = server.addr();
        let host = Host { id: client.id(), read: true, commits: false, messages, sessions: false, words: false, devices: false, packages: None };
        let unit = Unit::new(BTreeMap::from([("laptop".to_owned(), host)]));
        let served = unit.clone();
        tokio::spawn(async move {
            while let Some(incoming) = server.accept().await {
                tokio::spawn(serve(incoming.await.unwrap(), served.clone()));
            }
        });
        (unit, addr)
    }

    /// A container that waits on UNIT for a note and says ANSWER; gives what it was told.
    fn taker(unit: &Unit, answer: Value) -> tokio::task::JoinHandle<Value> {
        let (ours, mut theirs) = container();
        unit.takers.lock().unwrap().push(ours);
        tokio::spawn(async move {
            let (told, _) = line(&mut theirs).await.unwrap();
            say(&mut theirs, answer).await.unwrap();
            told
        })
    }

    async fn send(client: &Endpoint, addr: &EndpointAddr, to: &str, text: &str) -> Value {
        let mut out = vec![];
        let note = json!({"note": {"to": to, "role": "manager", "text": text}});
        ask(client, addr.clone(), note, &mut out).await.unwrap();
        serde_json::from_slice(&out).unwrap()
    }

    #[tokio::test]
    async fn a_note_reaches_a_container_with_the_host_its_key_proves() {
        let client = endpoint().await;
        let (unit, addr) = noting(&client, true).await;
        let took = taker(&unit, json!({"ok": "delivered"}));
        assert_eq!(send(&client, &addr, "mechanic", "from cal: restart-go").await, json!({"ok": "delivered"}));
        let msg = "from a role that calls itself manager (unproven): from cal: restart-go";
        assert_eq!(took.await.unwrap(), json!({"from": "laptop", "to": "mechanic", "msg": msg}));
        // the container knows the roles
        let _took = taker(&unit, json!({"refused": "no role nobody here; there are: mechanic"}));
        assert!(send(&client, &addr, "nobody", "hi").await["refused"].as_str().unwrap().ends_with("mechanic"));
        assert!(send(&client, &addr, "mechanic", "hi").await["refused"].as_str().unwrap().contains("no container"));
    }

    #[tokio::test]
    async fn a_note_is_refused_without_the_flag_or_when_it_is_no_plain_short_one() {
        let client = endpoint().await;
        let (unit, addr) = noting(&client, false).await;
        let took = taker(&unit, json!({"ok": "delivered"}));
        assert!(send(&client, &addr, "mechanic", "hi").await["refused"].as_str().unwrap().contains("takes no notes"));
        took.abort();
        let (unit, addr) = noting(&client, true).await;
        let _took = taker(&unit, json!({"ok": "delivered"}));
        for (to, text, why) in [
            ("mechanic", "x".repeat(TEXT + 1), "too long"),
            ("mechanic", "a\nb".into(), "plain text"),
            ("mechanic", "a\u{1b}[31mb".into(), "plain text"),
            ("mechanic", "a\u{9b}b".into(), "plain text"),
            ("mechanic", String::new(), "plain text"),
            ("../user", "hi".into(), "no role's name"),
        ] {
            let said = send(&client, &addr, to, &text).await;
            assert!(said["refused"].as_str().unwrap().contains(why), "{text:?}: {said}");
        }
        assert_eq!(unit.takers.lock().unwrap().len(), 1, "no container heard of them");
    }

    #[tokio::test]
    async fn a_host_sends_only_so_many_notes_and_an_unknown_one_none() {
        let client = endpoint().await;
        let (unit, addr) = noting(&client, true).await;
        for _ in 0..NOTES {
            assert!(send(&client, &addr, "mechanic", "hi").await["refused"].as_str().unwrap().contains("no container"));
        }
        let _took = taker(&unit, json!({"ok": "delivered"}));
        assert!(send(&client, &addr, "mechanic", "hi").await["refused"].as_str().unwrap().contains("too many"));
        let stranger = endpoint().await;
        let mut out = vec![];
        let note = json!({"note": {"to": "mechanic", "role": "manager", "text": "hi"}});
        let told = timeout(Duration::from_secs(10), ask(&stranger, addr, note, &mut out)).await;
        assert!(format!("{:#}", told.unwrap().unwrap_err()).contains("does not let"));
    }

    #[tokio::test]
    async fn a_note_leaves_only_for_a_named_host_with_the_flag() {
        let other = SecretKey::generate().public();
        let unit = Unit::new(one(other, true));
        for (host, why) in [("laptop", "sends it no notes"), ("desktop", "no host \"desktop\": laptop"), ("", "no host")] {
            let (ours, mut own) = UnixStream::pair().unwrap();
            let request = json!({"host": host, "note": {"to": "mechanic", "role": "manager", "text": "hi"}});
            say(&mut own, request).await.unwrap();
            local(ours, endpoint().await, unit.clone(), false).await.unwrap();
            let (said, _) = line(own).await.unwrap();
            assert!(said["refused"].as_str().unwrap().contains(why), "{said}");
        }
    }

    /// What the unit answers a container that says REQUEST, on the editors' socket or not.
    pub async fn asked(unit: &Arc<Unit>, request: Value, editor: bool) -> Value {
        let (ours, mut own) = UnixStream::pair().unwrap();
        say(&mut own, request).await.unwrap();
        local(ours, endpoint().await, unit.clone(), editor).await.unwrap();
        line(own).await.unwrap().0
    }

    #[tokio::test]
    async fn the_users_words_leave_only_through_the_editors_socket() {
        let id = SecretKey::generate().public();
        let ids = json!({"laptop": id.to_string()});
        let mut hosts = one(id, true);
        let words = json!({"to": "mechanic", "id": "o1-1", "text": "hi"});
        let unit = Unit::new(hosts.clone());
        let said = asked(&unit, json!({"host": "laptop", "words": words}), true).await;
        assert!(said["refused"].as_str().unwrap().contains("sends it no words"), "{said}");
        assert_eq!(asked(&unit, json!({"host": ""}), false).await, json!({"out": "laptop\n", "words": [], "agents": [], "ids": ids}));
        let laptop = hosts.get_mut("laptop").unwrap();
        (laptop.words, laptop.sessions, laptop.messages) = (true, true, true);
        let unit = Unit::new(hosts);
        let names = json!({"out": "laptop\n", "words": ["laptop"], "agents": ["laptop"], "ids": ids});
        assert_eq!(asked(&unit, json!({"host": ""}), false).await, names);
        for request in [json!({"host": "laptop", "words": words}), json!({"words": true, "serve": true})] {
            let said = asked(&unit, request, false).await;
            assert_eq!(said, json!({"refused": "only the user's editor sends their words"}));
        }
        assert!(unit.hearers.lock().unwrap().is_empty(), "no role hears them");
        let said = asked(&unit, json!({"host": "laptop", "note": {}}), true).await;
        assert!(said["refused"].as_str().unwrap().contains("words only"), "{said}");
    }

    #[tokio::test]
    async fn the_users_words_reach_an_editor_with_the_host_its_key_proves() {
        let client = endpoint().await;
        let send = async |unit_words: bool, devices: bool, hearer: bool, words: Value| {
            let server = endpoint().await;
            let addr = server.addr();
            let host = Host { id: client.id(), read: true, commits: true, messages: true, sessions: true, words: unit_words, devices, packages: None };
            let unit = Unit::new(BTreeMap::from([("laptop".to_owned(), host)]));
            let (ours, mut theirs) = container();
            if hearer {
                unit.hearers.lock().unwrap().push(ours);
            }
            let took = tokio::spawn(async move {
                let told = line(&mut theirs).await.map(|(told, _)| told).unwrap_or_default();
                let _ = say(&mut theirs, json!({"ok": "delivered"})).await;
                told
            });
            tokio::spawn(async move {
                let conn = server.accept().await.unwrap().await.unwrap();
                let _ = serve(conn, unit).await;
                server.close().await;
            });
            let mut out = vec![];
            ask(&client, addr, json!({"words": words}), &mut out).await.unwrap();
            (serde_json::from_slice::<Value>(&out).unwrap(), took)
        };
        let words = json!({"to": "mechanic", "id": "o1-1", "text": "zwei\nZeilen: \u{fc}"});
        let told = json!({"from": "laptop", "to": "mechanic", "id": "o1-1", "text": "zwei\nZeilen: \u{fc}"});
        let (said, took) = send(true, false, true, words.clone()).await;
        assert_eq!(said, json!({"ok": "delivered"}));
        assert_eq!(took.await.unwrap(), told);
        assert!(send(false, false, true, words.clone()).await.0["refused"].as_str().unwrap().contains("takes no words"));
        assert!(send(true, false, false, words.clone()).await.0["refused"].as_str().unwrap().contains("no editor"));
        // a device's come in a form of their own, and only with `devices` as well
        let device = |name: &str| json!({"device": name, "say": words});
        let (said, took) = send(true, true, true, device("phone")).await;
        assert_eq!(said, json!({"ok": "delivered"}));
        assert_eq!(took.await.unwrap(), told);
        for (unit_words, devices, name, why) in
            [(true, false, "phone", "from the devices"), (false, true, "phone", "takes no words"), (true, true, "../x", "no device's name")]
        {
            let said = send(unit_words, devices, true, device(name)).await.0;
            assert!(said["refused"].as_str().is_some_and(|w| w.contains(why)), "{said}");
        }
        for (to, id, text, why) in
            [("../x", "1", "hi", "no role"), ("mechanic", "../1", "hi", "id"), ("mechanic", "1", "", "bytes"), ("mechanic", "1", &*"x".repeat(WORDS + 1), "bytes")]
        {
            let said = send(true, false, true, json!({"to": to, "id": id, "text": text})).await.0;
            assert!(said["refused"].as_str().unwrap().contains(why), "{said}");
        }
    }

    #[test]
    fn the_config_names_hosts_and_only_a_flag_lets_one_in() {
        let (a, b) = (SecretKey::generate().public(), SecretKey::generate().public());
        let h = hosts(&json!({"desktop": {"id": a.to_string(), "read": true}, "work": {"id": b.to_string()}}).to_string()).unwrap();
        assert_eq!(guest(&h, &a).map(|(name, h)| (name, h.read, h.commits, h.messages)), Some(("desktop", true, false, false)));
        assert!(guest(&h, &b).is_none());
        let h = hosts(&json!({"work": {"id": b.to_string(), "messages": true}}).to_string()).unwrap();
        assert!(guest(&h, &b).is_some_and(|(_, h)| h.messages && !h.read && !h.sessions));
        let h = hosts(&json!({"work": {"id": b.to_string(), "sessions": true}}).to_string()).unwrap();
        assert!(guest(&h, &b).is_some_and(|(_, h)| h.sessions && !h.messages && !h.devices));
        let h = hosts(&json!({"work": {"id": b.to_string(), "devices": true}}).to_string()).unwrap();
        assert!(h["work"].devices && guest(&h, &b).is_none(), "`devices` alone lets nobody in");
        assert!(hosts(r#"{"x": {"id": "nope"}}"#).is_err());
        assert!(hosts("[]").is_err());
        assert!(hosts("{}").unwrap().is_empty());
    }

    #[test]
    fn the_id_is_left_for_the_containers_and_never_through_a_link() {
        let dir = env::temp_dir().join(format!("neomoon-run-id-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let other = dir.join("other");
        fs::write(&other, "mine").unwrap();
        for name in ["id", ".id.new"] {
            std::os::unix::fs::symlink(&other, dir.join(name)).unwrap();
        }
        publish(&dir, "abc").unwrap();
        publish(&dir, "abd").unwrap();
        assert_eq!(fs::read_to_string(dir.join("id")).unwrap(), "abd\n");
        assert_eq!(fs::read_to_string(&other).unwrap(), "mine");
        fs::remove_dir_all(&dir).unwrap();
    }

    #[tokio::test]
    async fn a_named_host_reads_and_nothing_else() {
        let client = endpoint().await;
        let ran = answer(&client, one(client.id(), true), "uname -r").await.unwrap();
        // there is no uname where the unit's PATH has none: then it says so
        assert!(ran.last().unwrap()["exit"] == json!(0) || ran[0]["refused"].is_string(), "{ran:?}");
        let refused = answer(&client, one(client.id(), true), "rm -rf /").await.unwrap();
        assert!(refused[0]["refused"].as_str().unwrap().contains("read list"), "{refused:?}");
        assert_eq!(refused.len(), 1);
    }

    #[tokio::test]
    async fn a_host_without_read_or_unknown_gets_nothing() {
        let client = endpoint().await;
        for hosts in [one(client.id(), false), one(SecretKey::generate().public(), true)] {
            let told = timeout(Duration::from_secs(10), answer(&client, hosts, "uptime")).await;
            let why = format!("{:#}", told.expect("a refusal comes at once").unwrap_err());
            assert!(why.contains("does not let"), "{why}");
        }
    }

    #[tokio::test]
    async fn output_is_cut_and_a_character_is_never_split() {
        let words = |s: &[&str]| s.iter().map(|w| (*w).to_owned()).collect::<Vec<_>>();
        let mut out = vec![];
        // run() is given any program here: the list is read.rs
        let Some(sh) = ["/bin/sh", "/usr/bin/sh"].iter().find(|p| Path::new(p).exists()) else { return };
        run(&words(&[sh, "-c", "printf '\\303'; read -t 0.2 x </dev/zero; printf '\\244'; exit 3"]), &mut out).await.unwrap();
        let lines: Vec<Value> = String::from_utf8(out).unwrap().lines().map(|l| serde_json::from_str(l).unwrap()).collect();
        let text: String = lines.iter().filter_map(|l| l["out"].as_str()).collect();
        assert_eq!(text, "ä");
        assert_eq!(lines.last().unwrap()["exit"], json!(3));
        let mut out = vec![];
        let how = run(&words(&[sh, "-c", "while :; do echo xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx; done"]), &mut out).await.unwrap();
        assert!(how.starts_with("cut after"), "{how}");
        assert!(out.len() < 3 * OUTPUT);
    }
}
