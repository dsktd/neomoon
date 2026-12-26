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
//! The config, ~/.config/neomoon/hosts.json, is written by the home-manager module:
//! `{"desktop": {"id": "<id>", "read": true}}`: a host that can be asked, and with `read` one that
//! may ask here. The key is ~/.local/state/neomoon/run/secret. No container sees either file, so
//! none can name a host or let one in, and none can ask its own host anything.
//!
//! Both ends speak JSON lines: `{"host": H, "argv": [...]}` (the socket) or `{"argv": [...]}` (a
//! host), answered by `{"out": TEXT}` and `{"err": TEXT}` as they come, then `{"exit": CODE}`, or
//! by `{"refused": WHY}`.

use std::{
    collections::BTreeMap,
    env, fs,
    io::Write,
    os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt},
    path::{Path, PathBuf},
    process::Stdio,
    str::FromStr,
    sync::Arc,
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
    io::{AsyncBufReadExt, AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt, BufReader},
    net::{UnixListener, UnixStream},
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
/// The commands of other hosts that run here at once.
static RUNNING: Semaphore = Semaphore::const_new(4);

/// A host of the config.
#[derive(Debug, Clone, PartialEq)]
struct Host {
    id: EndpointId,
    /// Whether it may read here.
    read: bool,
}

type Hosts = BTreeMap<String, Host>;

fn hosts(text: &str) -> Result<Hosts> {
    let json: Value = serde_json::from_str(text)?;
    json.as_object()
        .context("not an object of hosts")?
        .iter()
        .map(|(name, h)| {
            let id = h["id"].as_str().with_context(|| format!("{name}: no id"))?;
            let id = EndpointId::from_str(id).ok().with_context(|| format!("{name}: bad id"))?;
            Ok((name.clone(), Host { id, read: h["read"] == json!(true) }))
        })
        .collect()
}

/// The name of the host ID when it may read here.
fn reader<'a>(hosts: &'a Hosts, id: &EndpointId) -> Option<&'a str> {
    hosts.iter().find(|(_, h)| h.id == *id && h.read).map(|(name, _)| name.as_str())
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

/// One JSON line of R, at most REQUEST bytes.
async fn line(r: impl AsyncRead + Unpin) -> Result<Value> {
    let mut text = String::new();
    BufReader::new(r.take(REQUEST)).read_line(&mut text).await?;
    ensure!(text.ends_with('\n'), "no request, or too long a one");
    Ok(serde_json::from_str(&text)?)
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

/// The other end: the requests of CONN, one stream each.
async fn serve(conn: Connection, hosts: Arc<Hosts>) -> Result<()> {
    let Some(name) = reader(&hosts, &conn.remote_id()).map(str::to_owned) else {
        eprintln!("neomoon-run: refused {}: no host that may read here", conn.remote_id());
        conn.close(1u32.into(), b"this host does not let you read");
        return Ok(());
    };
    while let Ok((mut send, recv)) = conn.accept_bi().await {
        let name = name.clone();
        tokio::spawn(async move {
            let done: Result<()> = async {
                let argv = argv(&timeout(CONNECT, line(recv)).await??)?;
                let shown = argv.join(" ").replace(|c: char| c.is_control(), "?");
                let how = match read::check(&argv) {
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

/// The asking end: one request of a container.
async fn local(stream: UnixStream, endpoint: Endpoint, hosts: Arc<Hosts>) -> Result<()> {
    let (r, mut w) = stream.into_split();
    let request = timeout(CONNECT, line(r)).await??;
    let name = request["host"].as_str().unwrap_or("");
    if name.is_empty() && !hosts.is_empty() {
        let names: String = hosts.keys().map(|h| format!("{h}\n")).collect();
        say(&mut w, json!({"out": names})).await?;
        return say(&mut w, json!({"exit": 0})).await;
    }
    let done = match hosts.get(name) {
        None => Err(anyhow::anyhow!(
            "no host {name:?}: {}",
            if hosts.is_empty() { "none is set up (docs/remote-run.md)".into() } else { hosts.keys().cloned().collect::<Vec<_>>().join(", ") }
        )),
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
    let hosts = Arc::new(hosts(&text).with_context(|| config.display().to_string())?);

    let dir = home.join("claude/.services/remote-run");
    fs::create_dir_all(&dir)?;
    let socket = dir.join("sock");
    let _ = fs::remove_file(&socket);
    let listener = UnixListener::bind(&socket)?;
    fs::set_permissions(&socket, fs::Permissions::from_mode(0o600))?;

    let endpoint = Endpoint::builder(presets::N0).secret_key(key).alpns(vec![ALPN.to_vec()]).bind().await?;
    eprintln!("neomoon-run: {}, hosts: {}", endpoint.id(), hosts.keys().cloned().collect::<Vec<_>>().join(", "));
    let mut term = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())?;
    loop {
        tokio::select! {
            incoming = endpoint.accept() => {
                let Some(incoming) = incoming else { break };
                let hosts = hosts.clone();
                tokio::spawn(async move {
                    if let Ok(conn) = incoming.await { let _ = serve(conn, hosts).await; }
                });
            }
            asked = listener.accept() => {
                let (endpoint, hosts) = (endpoint.clone(), hosts.clone());
                if let Ok((stream, _)) = asked {
                    tokio::spawn(async move {
                        if let Err(e) = local(stream, endpoint, hosts).await { eprintln!("neomoon-run: {e:#}"); }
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
            serve(conn, Arc::new(hosts)).await.unwrap();
            // as the unit does, it stays: a dropped endpoint tells nobody that it closed
            server.close().await;
        });
        let argv: Vec<String> = words.split(' ').map(str::to_owned).collect();
        let mut out = vec![];
        ask(client, addr, &argv, &mut out).await?;
        Ok(String::from_utf8(out)?.lines().map(|l| serde_json::from_str(l).unwrap()).collect())
    }

    fn one(id: EndpointId, read: bool) -> Hosts {
        BTreeMap::from([("laptop".to_owned(), Host { id, read })])
    }

    #[test]
    fn the_config_names_hosts_and_only_read_lets_one_in() {
        let (a, b) = (SecretKey::generate().public(), SecretKey::generate().public());
        let h = hosts(&json!({"desktop": {"id": a.to_string(), "read": true}, "work": {"id": b.to_string()}}).to_string()).unwrap();
        assert_eq!(reader(&h, &a), Some("desktop"));
        assert_eq!(reader(&h, &b), None);
        assert!(hosts(r#"{"x": {"id": "nope"}}"#).is_err());
        assert!(hosts("[]").is_err());
        assert!(hosts("{}").unwrap().is_empty());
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
