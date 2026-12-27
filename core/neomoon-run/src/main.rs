//! neomoon-run: reading commands on the user's other hosts (docs/remote-run.md). It runs on each
//! host as the user, outside every container, and has both ends:
//!
//!   the asking end   a socket in ~/claude/.services/remote-run/, where a container's `on <host>
//!                    <command>` asks; the request goes to that host over iroh
//!   the other end    takes a request from a host whose key the config names with `read`, checks
//!                    it against the read list (read.rs) and runs it, never through a shell
//!
//!   neomoon-run      serve
//!   neomoon-run id   print this host's id, to be named in the other hosts' config
//!
//! Both leave the id, which is public, in ~/claude/.services/remote-run/id for the containers.
//!
//! The config, ~/.config/neomoon/hosts.json, is written by the home-manager module:
//! `{"desktop": {"id": "<id>", "read": true, "commits": true}}`: a host that can be asked, with `read`
//! one that may ask here, and with `commits` one the launcher's commits travel to and from. The key is ~/.local/state/neomoon/run/secret. No container sees either file, so
//! none can name a host or let one in, and none can ask its own host anything.
//!
//! Both ends speak JSON lines: `{"host": H, "argv": [...]}` (the socket) or `{"argv": [...]}` (a
//! host), answered by `{"out": TEXT}` and `{"err": TEXT}` as they come, then `{"exit": CODE}`, or
//! by `{"refused": WHY}`.
//!
//! The launcher's commits (docs/host-commits.md) pass through here as bytes; git runs in the
//! containers at both ends, never here, since containers write the repository and its config:
//!
//!   {"commits": true, "serve": true}   a container waits; told `{"from": HOST}`, it speaks git on the
//!                                      same connection
//!   {"commits": true, "host": H}       a container is joined to the one that waits on H, after
//!                                      `{"ok": true}`; without a host it is told the names

use std::{
    collections::BTreeMap,
    env, fs,
    io::Write,
    os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt},
    path::{Path, PathBuf},
    process::Stdio,
    str::FromStr,
    sync::{Arc, Mutex},
    time::Duration,
};

mod read;

use anyhow::{Context, Result, bail, ensure};
use iroh::{
    Endpoint, EndpointAddr, EndpointId, SecretKey,
    endpoint::{Connection, presets},
};
use serde_json::{Value, json};
use tokio::{
    io::{AsyncBufReadExt, AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt, BufReader, Join, copy_bidirectional, join},
    net::{
        UnixListener, UnixStream,
        unix::{OwnedReadHalf, OwnedWriteHalf},
    },
    process::Command,
    sync::{Semaphore, mpsc},
    time::timeout,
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
/// The containers that may wait to serve commits; one more takes the place of the oldest.
const WAITING: usize = 4;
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
}

type Hosts = BTreeMap<String, Host>;

/// A container's connection.
type Local = Join<BufReader<OwnedReadHalf>, OwnedWriteHalf>;

struct Unit {
    hosts: Hosts,
    /// The containers that wait to serve commits, the newest last.
    waiting: Mutex<Vec<Local>>,
}

impl Unit {
    fn new(hosts: Hosts) -> Arc<Self> {
        Arc::new(Unit { hosts, waiting: Mutex::default() })
    }
}

fn hosts(text: &str) -> Result<Hosts> {
    let json: Value = serde_json::from_str(text)?;
    json.as_object()
        .context("not an object of hosts")?
        .iter()
        .map(|(name, h)| {
            let id = h["id"].as_str().with_context(|| format!("{name}: no id"))?;
            let id = EndpointId::from_str(id).ok().with_context(|| format!("{name}: bad id"))?;
            Ok((name.clone(), Host { id, read: h["read"] == json!(true), commits: h["commits"] == json!(true) }))
        })
        .collect()
}

/// The host ID, when it may do anything here.
fn guest<'a>(hosts: &'a Hosts, id: &EndpointId) -> Option<(&'a str, &'a Host)> {
    hosts.iter().find(|(_, h)| h.id == *id && (h.read || h.commits)).map(|(name, h)| (name.as_str(), h))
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

/// Join PEER, the stream of the host NAME, to a container that waits to serve commits.
async fn hand(name: &str, peer: &mut (impl AsyncRead + AsyncWrite + Unpin), waiting: &Mutex<Vec<Local>>) -> Result<String> {
    loop {
        let next = waiting.lock().unwrap().pop();
        let Some(mut container) = next else {
            say(peer, json!({"refused": "no container serves its commits now"})).await?;
            return Ok("nobody serves them".into());
        };
        // one that went away since it asked cannot be told: the next one
        if say(&mut container, json!({"from": name})).await.is_err() {
            continue;
        }
        say(peer, json!({"ok": true})).await?;
        let (_, sent) = timeout(FETCH, copy_bidirectional(peer, &mut container)).await.context("it took too long")??;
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
                        hand(&name, &mut join(recv, &mut send), &unit.waiting).await?
                    } else {
                        say(&mut send, json!({"refused": "that host does not share its commits with this one"})).await?;
                        "refused".into()
                    };
                    eprintln!("neomoon-run: {name}: commits: {how}");
                    let _ = send.finish(); // already, when the container said its last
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

/// Send ARGV to the host at ADDR and pass what it answers on to W.
async fn ask(endpoint: &Endpoint, addr: impl Into<EndpointAddr>, argv: &[String], w: &mut (impl AsyncWrite + Unpin)) -> Result<()> {
    let conn = timeout(CONNECT, endpoint.connect(addr, ALPN)).await.context("it does not answer: is it on?")??;
    let (mut send, mut recv) = conn.open_bi().await?;
    say(&mut send, json!({"argv": argv})).await?;
    send.finish()?;
    let copied = tokio::io::copy(&mut recv, w).await;
    conn.close(0u32.into(), b"done");
    ensure!(copied.context("it does not let this host read, or the connection ended")? > 0, "it gave no answer");
    Ok(())
}

/// Join CONTAINER to the one that serves commits on the host at ADDR. An error is one from before that.
async fn fetch(endpoint: &Endpoint, addr: impl Into<EndpointAddr>, container: &mut (impl AsyncRead + AsyncWrite + Unpin)) -> Result<()> {
    let conn = timeout(CONNECT, endpoint.connect(addr, ALPN)).await.context("it does not answer: is it on?")??;
    let (mut send, recv) = conn.open_bi().await?;
    say(&mut send, json!({"commits": true})).await?;
    // git at both ends notices a stream that breaks off; there is nobody else to tell
    if let Ok(Err(e)) = timeout(FETCH, copy_bidirectional(container, &mut join(recv, send))).await {
        eprintln!("neomoon-run: commits: {e}");
    }
    conn.close(0u32.into(), b"done");
    Ok(())
}

/// The asking end: one request of a container.
async fn local(stream: UnixStream, endpoint: Endpoint, unit: Arc<Unit>) -> Result<()> {
    let (r, w) = stream.into_split();
    let (request, r) = timeout(CONNECT, line(r)).await??;
    let mut w = join(r, w);
    let hosts = &unit.hosts;
    let commits = request["commits"] == json!(true);
    if commits && request["serve"] == json!(true) {
        let mut waiting = unit.waiting.lock().unwrap();
        if waiting.len() == WAITING {
            waiting.remove(0);
        }
        waiting.push(w);
        return Ok(());
    }
    let name = request["host"].as_str().unwrap_or("");
    if name.is_empty() && (commits || !hosts.is_empty()) {
        let names: String = hosts.iter().filter(|(_, h)| h.commits || !commits).map(|(name, _)| format!("{name}\n")).collect();
        say(&mut w, json!({"out": names})).await?;
        return say(&mut w, json!({"exit": 0})).await;
    }
    let done = match hosts.get(name) {
        None => Err(anyhow::anyhow!(
            "no host {name:?}: {}",
            if hosts.is_empty() { "none is set up (docs/remote-run.md)".into() } else { hosts.keys().cloned().collect::<Vec<_>>().join(", ") }
        )),
        Some(host) if commits && !host.commits => Err(anyhow::anyhow!("{name}: this host does not share its commits with it")),
        Some(host) if commits => fetch(&endpoint, host.id, &mut w).await.with_context(|| name.to_owned()),
        Some(host) => match argv(&request) {
            Ok(argv) => ask(&endpoint, host.id, &argv, &mut w).await.with_context(|| name.to_owned()),
            Err(e) => Err(e),
        },
    };
    if let Err(e) = done {
        say(&mut w, json!({"refused": format!("{e:#}")})).await?;
    }
    Ok(())
}

#[tokio::main]
async fn main() -> Result<()> {
    let home = PathBuf::from(env::var_os("HOME").context("no HOME")?);
    let state = env::var_os("XDG_STATE_HOME").map_or_else(|| home.join(".local/state"), PathBuf::from);
    let key = secret(&state.join("neomoon/run"))?;
    let dir = home.join("claude/.services/remote-run");
    if let Err(e) = publish(&dir, &key.public().to_string()) {
        eprintln!("neomoon-run: the id is not in {}: {e:#}", dir.display());
    }
    match env::args().skip(1).collect::<Vec<_>>()[..] {
        [] => {}
        [ref id] if id == "id" => {
            println!("{}", key.public());
            return Ok(());
        }
        _ => bail!("usage: neomoon-run [id]"),
    }
    let config = env::var_os("XDG_CONFIG_HOME").map_or_else(|| home.join(".config"), PathBuf::from).join("neomoon/hosts.json");
    let text = fs::read_to_string(&config).with_context(|| format!("reading {}", config.display()))?;
    let unit = Unit::new(hosts(&text).with_context(|| config.display().to_string())?);

    fs::create_dir_all(&dir)?;
    let socket = dir.join("sock");
    let _ = fs::remove_file(&socket);
    let listener = UnixListener::bind(&socket)?;
    fs::set_permissions(&socket, fs::Permissions::from_mode(0o600))?;

    let endpoint = Endpoint::builder(presets::N0).secret_key(key).alpns(vec![ALPN.to_vec()]).bind().await?;
    eprintln!("neomoon-run: {}, hosts: {}", endpoint.id(), unit.hosts.keys().cloned().collect::<Vec<_>>().join(", "));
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
                        if let Err(e) = local(stream, endpoint, unit).await { eprintln!("neomoon-run: {e:#}"); }
                    });
                }
            }
            _ = term.recv() => break,
        }
    }
    let _ = fs::remove_file(&socket);
    endpoint.close().await;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    async fn endpoint() -> Endpoint {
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
        ask(client, addr, &argv, &mut out).await?;
        Ok(String::from_utf8(out)?.lines().map(|l| serde_json::from_str(l).unwrap()).collect())
    }

    fn one(id: EndpointId, read: bool) -> Hosts {
        BTreeMap::from([("laptop".to_owned(), Host { id, read, commits: false })])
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
        let unit = Unit::new(BTreeMap::from([("laptop".to_owned(), Host { id: client.id(), read: true, commits })]));
        *unit.waiting.lock().unwrap() = waiting;
        tokio::spawn(async move {
            let conn = server.accept().await.unwrap().await.unwrap();
            serve(conn, unit).await.unwrap();
        });
        let (mut joined, mut own) = container();
        let asked = tokio::spawn(async move { fetch(&client, addr, &mut joined).await });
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

    #[test]
    fn the_config_names_hosts_and_only_read_lets_one_in() {
        let (a, b) = (SecretKey::generate().public(), SecretKey::generate().public());
        let h = hosts(&json!({"desktop": {"id": a.to_string(), "read": true}, "work": {"id": b.to_string()}}).to_string()).unwrap();
        assert_eq!(guest(&h, &a).map(|(name, h)| (name, h.read, h.commits)), Some(("desktop", true, false)));
        assert!(guest(&h, &b).is_none());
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
