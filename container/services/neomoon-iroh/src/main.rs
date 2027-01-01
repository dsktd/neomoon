//! neomoon-iroh: the Neomoon gateway for remote clients that reach it over iroh, where the iroh
//! connection is the authentication (docs/iroh-tunnel.md). It speaks dumbpipe's protocol, so the
//! client side is a stock `dumbpipe connect-tcp <ticket>` run with a fixed IROH_SECRET, or this
//! binary's own `connect` (client.rs), which the Neomoon APK ships.
//!
//! Run in the service directory, which holds:
//!
//!   secret    this node's key (0600, made on the first run), so its id and ticket never change
//!   ticket    what the client's dumbpipe takes: this node's id and relay, no secret
//!   node-id   this node's id
//!   allowed   the clients, one a line: `<node id> <device> [flags] [+service ...]` (allow.rs)
//!   lan-addrs the host's LAN `ip:port`s, written by the host service (addrs.rs); may be absent
//!
//! From the environment (the service's `env`): NEOMOON_IROH_PORT binds the UDP socket to that port
//! (else a random one), so a host relay of it (`neom port add <port>/udp --lan`) is a direct
//! path; NEOMOON_IROH_ADDRS, comma-separated `ip:port`, are the host's addresses of that relay,
//! offered to clients, since the container's own addresses mean nothing to them, as are those of
//! `lan-addrs`, read again every few seconds;
//! NEOMOON_IROH_GATEWAY and NEOMOON_IROH_FORWARDS move the gateway's socket and the services'
//! directory. Each client's path (direct or relay) is logged when it changes, and the current ones
//! of the connected clients are in `paths.json` (Paths), which the gateway answers a device with.
//!
//! A node whose id is not in `allowed` is refused when its handshake ends, before any stream. An
//! allowed one is that device. On dumbpipe's ALPN its connection has one stream, to the gateway's
//! tunnel socket behind a line naming the device, which the gateway trusts instead of a key. On
//! `neomoon/1` (NEOMOON_ALPN) one connection carries any number of streams, each opened with the
//! line `neomoon 1 <target>` and answered `ok` or `no <reason>`: `gateway` goes the same way, a
//! service with a socket `<name>.sock` in the proxy's `fwd/all/` there, whatever its line says, one
//! its line lists (`+name`) to that service's own socket in `fwd/`, nothing else anywhere
//! (allow.rs, `target`). `allowed` is read again for
//! every stream and every few seconds while a connection is open, so a changed or removed line
//! ends that connection. Nothing else is reachable through this node, but for pairing (pair.rs):
//! any node may send one pairing code, which adds it to `allowed` when the code is good.
//!
//!   neomoon-iroh                        serve
//!   neomoon-iroh id                     print this node's id (making the key when there is none)
//!   neomoon-iroh key                    print a fresh random secret, 32 hex digits
//!   neomoon-iroh pair <ticket> <code>   pair with a host (client.rs)
//!   neomoon-iroh connect <port>[=<service>] ...  the client's end of the tunnel (client.rs)
//!   neomoon-iroh act deny <id>          deny a permission prompt once, then exit (client.rs)
//!   neomoon-iroh forward add|del <device> <service>   list or unlist a service (`+name`) on a device
//!   neomoon-iroh forward list [<device>]              the services that each device's line lists

use std::{
    collections::{BTreeMap, BTreeSet},
    env, fs,
    io::Write,
    net::SocketAddr,
    os::unix::fs::{FileTypeExt, OpenOptionsExt},
    path::{Path, PathBuf},
    str::FromStr,
    sync::{Arc, Mutex},
    time::{Duration, SystemTime, UNIX_EPOCH},
};

mod addrs;
mod allow;
mod client;
mod pair;

use addrs::Offered;
use allow::{Entry, GATEWAY, Target};
use anyhow::{Context, Result, anyhow, bail, ensure};
use iroh::{
    Endpoint, EndpointAddr, EndpointId, SecretKey,
    endpoint::{
        AfterHandshakeOutcome, Connection, EndpointHooks, RecvStream, SendStream, VarInt, presets,
    },
};
use iroh_tickets::endpoint::EndpointTicket;
use pair::PAIR_ALPN;
use tokio::{
    io::{AsyncRead, AsyncReadExt, AsyncWriteExt, copy},
    net::UnixStream,
    sync::Semaphore,
    time::{sleep, timeout},
};

/// dumbpipe's ALPN and the bytes its connecting side sends first.
const ALPN: &[u8] = b"DUMBPIPEV0";
const HANDSHAKE: [u8; 5] = *b"hello";
const REFUSED: u32 = 403;
/// The ALPN of a client that names a target per stream (tracker 642): one connection, and each
/// stream starts with the line `neomoon 1 <target>`, answered `ok` or `no <reason>`.
const NEOMOON_ALPN: &[u8] = b"neomoon/1";
/// The streams of one neomoon/1 connection open at once.
const MAX_STREAMS: usize = 64;

/// The allowlist file. It is read on every question, so an edit applies at once.
#[derive(Debug)]
struct Allowed(PathBuf);

impl Allowed {
    /// The entry of the node ID, or None when no good line names it.
    fn device(&self, id: &EndpointId) -> Option<Entry> {
        let text = fs::read_to_string(&self.0).ok()?;
        allow::lookup(&text, id, |n, e| {
            eprintln!(
                "neomoon-iroh: {}:{n}: {e:#}, line ignored",
                self.0.display()
            )
        })
    }
}

/// The paths of the connected clients, `paths.json` in the service directory: device to
/// {path: "direct"|"relay", addr, rtt_ms, time}, rewritten (atomically) when a path changes or its
/// rtt moves by more than a quarter, so a steady link does not touch the file.
#[derive(Debug)]
struct Paths(PathBuf, Mutex<BTreeMap<String, serde_json::Value>>);

impl Paths {
    /// Note DEVICE's path as KIND, ADDR and RTT ms; true when the file was rewritten.
    fn set(&self, device: &str, kind: &str, addr: &str, rtt: u128) -> bool {
        let mut map = self.1.lock().unwrap();
        if let Some(old) = map.get(device) {
            let last = old["rtt_ms"].as_u64().unwrap_or(0).max(8) as u128;
            if old["path"] == kind && old["addr"] == addr && rtt.abs_diff(last) <= last / 4 {
                return false;
            }
        }
        let time = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0, |d| d.as_secs());
        map.insert(
            device.to_owned(),
            serde_json::json!({"path": kind, "addr": addr, "rtt_ms": rtt as u64, "time": time}),
        );
        self.save(&map);
        true
    }

    /// Drop DEVICE, which has disconnected.
    fn remove(&self, device: &str) {
        let mut map = self.1.lock().unwrap();
        if map.remove(device).is_some() {
            self.save(&map);
        }
    }

    fn save(&self, map: &BTreeMap<String, serde_json::Value>) {
        let tmp = self.0.with_extension("tmp");
        let done = fs::write(&tmp, serde_json::to_vec(map).unwrap_or_default())
            .and_then(|()| fs::rename(&tmp, &self.0));
        if let Err(e) = done {
            eprintln!("neomoon-iroh: {}: {e}", self.0.display());
        }
    }
}

/// Refuses a node that is not allowed as its handshake ends, unless it comes to pair.
#[derive(Debug)]
struct Gate(Arc<Ctx>);

impl EndpointHooks for Gate {
    async fn after_handshake(&self, conn: &Connection) -> AfterHandshakeOutcome {
        let id = conn.remote_id();
        if conn.alpn() == PAIR_ALPN || self.0.allowed.device(&id).is_some() {
            return AfterHandshakeOutcome::Accept;
        }
        eprintln!(
            "neomoon-iroh: refused {id}: not in {}",
            self.0.allowed.0.display()
        );
        AfterHandshakeOutcome::Reject {
            error_code: VarInt::from_u32(REFUSED),
            reason: b"this node is not allowed".to_vec(),
        }
    }
}

/// What serving needs: the allowlist, the gateway's tunnel socket, the directory of the services'
/// sockets, and the clients' paths.
#[derive(Debug)]
struct Ctx {
    allowed: Allowed,
    gateway: PathBuf,
    fwd: PathBuf,
    paths: Paths,
}

/// Serve the streams of CONN, an allowed node's, until it ends or the node's line changes. On
/// dumbpipe's ALPN that is one stream, to the gateway; on neomoon/1 any number, MAX_STREAMS at once.
async fn serve(conn: Connection, ctx: Arc<Ctx>) -> Result<()> {
    let id = conn.remote_id();
    let Some(entry) = ctx.allowed.device(&id) else {
        conn.close(VarInt::from_u32(REFUSED), b"this node is not allowed");
        return Ok(());
    };
    let one = conn.alpn() == ALPN;
    let cap = Arc::new(Semaphore::new(MAX_STREAMS));
    let streams = async {
        while let Ok((mut send, recv)) = conn.accept_bi().await {
            let Ok(permit) = cap.clone().try_acquire_owned() else {
                let _ = send.write_all(b"no busy\n").await;
                let _ = send.finish();
                continue;
            };
            let ctx = ctx.clone();
            let task = async move {
                if let Err(e) = stream(send, recv, one, &id, &ctx).await {
                    eprintln!("neomoon-iroh: {id}: {e:#}");
                }
                drop(permit);
            };
            if one {
                task.await;
                // let the last bytes reach the client before the connection goes
                let _ = timeout(Duration::from_secs(5), conn.closed()).await;
                break;
            }
            tokio::spawn(task);
        }
    };
    let name = entry.name();
    let revoked = async {
        let mut path = String::new();
        while ctx.allowed.device(&id).as_ref() == Some(&entry) {
            let (kind, addr, rtt) = selected_path(&conn);
            let now = format!("{kind} {addr}");
            if now != path {
                eprintln!("neomoon-iroh: {name}: path {now}, rtt {rtt} ms");
                path = now;
            }
            if kind != "none" {
                ctx.paths.set(name, kind, &addr, rtt);
            }
            sleep(Duration::from_secs(5)).await;
        }
    };
    tokio::select! {
        _ = streams => {}
        _ = revoked => {
            eprintln!("neomoon-iroh: closed {id}: its line in allowed changed");
            conn.close(VarInt::from_u32(REFUSED), b"this node's line changed");
        }
    }
    ctx.paths.remove(name);
    Ok(())
}

/// The target of a neomoon/1 stream: its first line, `neomoon 1 <target>`, at most 64 bytes.
async fn ask(recv: &mut (impl AsyncRead + Unpin)) -> Result<String> {
    let mut line = Vec::new();
    loop {
        match recv.read_u8().await? {
            b'\n' => break,
            b => line.push(b),
        }
        ensure!(line.len() < 64, "target line too long");
    }
    let line = String::from_utf8(line).context("target line not UTF-8")?;
    let name = line
        .strip_prefix("neomoon 1 ")
        .context("not a neomoon/1 stream")?;
    Ok(name.to_owned())
}

/// Carry one stream of node ID to what it asks for, by the allowlist as it is now: on dumbpipe's
/// ALPN (ONE) the gateway behind `hello`, else the target of its first line, answered.
async fn stream(
    mut send: SendStream,
    mut recv: RecvStream,
    one: bool,
    id: &EndpointId,
    ctx: &Ctx,
) -> Result<()> {
    let name = if one {
        let mut hello = [0u8; HANDSHAKE.len()];
        recv.read_exact(&mut hello).await?;
        ensure!(hello == HANDSHAKE, "not a dumbpipe stream");
        GATEWAY.to_owned()
    } else {
        timeout(Duration::from_secs(5), ask(&mut recv))
            .await
            .map_err(|_| anyhow!("no target within 5 s"))??
    };
    let entry = ctx.allowed.device(id);
    let every = |name: &str| ctx.fwd.join("all").join(format!("{name}.sock"));
    // what is no socket, a link too, is for nobody
    let all =
        |name: &str| fs::symlink_metadata(every(name)).is_ok_and(|m| m.file_type().is_socket());
    let target = entry
        .as_ref()
        .map_or(Target::Refuse, |e| e.target(&name, all));
    let sock = match (&target, &entry) {
        (Target::Gateway, Some(e)) => gateway(&ctx.gateway, &e.device).await,
        (Target::Service(s), _) => UnixStream::connect(ctx.fwd.join(format!("{s}.sock")))
            .await
            .with_context(|| format!("service {s}")),
        (Target::Every(s), _) => UnixStream::connect(every(s))
            .await
            .with_context(|| format!("service {s}")),
        _ => Err(anyhow!("{name:?} refused")),
    };
    if !one {
        let answer = match &sock {
            Ok(_) => "ok\n",
            Err(_) if target == Target::Refuse => "no refused\n",
            Err(_) => "no unavailable\n",
        };
        send.write_all(answer.as_bytes()).await?;
    }
    let sock = match sock {
        Ok(sock) => sock,
        Err(e) => {
            let _ = send.finish();
            return Err(e);
        }
    };
    let (mut from, mut to) = sock.into_split();
    let up = async {
        let _ = copy(&mut recv, &mut to).await;
        let _ = to.shutdown().await;
    };
    let down = async {
        let _ = copy(&mut from, &mut send).await;
        let _ = send.finish();
    };
    tokio::join!(up, down);
    Ok(())
}

/// The gateway's tunnel socket PATH, told first that this is DEVICE (`<name> <flags>`).
async fn gateway(path: &Path, device: &str) -> Result<UnixStream> {
    let mut sock = UnixStream::connect(path)
        .await
        .with_context(|| format!("the gateway's tunnel socket {}", path.display()))?;
    // the gateway reads who this is from here, before any byte of the remote client
    sock.write_all(format!("neomoon-tunnel 1 {device}\n").as_bytes())
        .await?;
    Ok(sock)
}

/// The path CONN sends on, "direct" or "relay", its address and its rtt in ms.
fn selected_path(conn: &Connection) -> (&'static str, String, u128) {
    let paths = conn.paths();
    let Some(p) = paths.iter().find(|p| p.is_selected()) else {
        return ("none", String::new(), 0);
    };
    let kind = if p.is_relay() { "relay" } else { "direct" };
    (kind, p.remote_addr().to_string(), p.rtt().as_millis())
}

/// Follow DIR/lan-addrs: offer what it lists and stop offering what it no longer does. The
/// connections open now keep running and learn the change.
async fn follow_lan_addrs(endpoint: &Endpoint, file: &Path, offered: &mut Offered) {
    let text = fs::read_to_string(file).unwrap_or_default();
    let change = offered.update(&text, |n, line| {
        eprintln!(
            "neomoon-iroh: {}:{n}: {line:?} is not ip:port, line ignored",
            file.display()
        )
    });
    for addr in change.remove {
        endpoint.remove_external_addr(&addr).await;
        eprintln!("neomoon-iroh: no longer offering {addr}");
    }
    for addr in change.add {
        endpoint.add_external_addr(addr).await;
        eprintln!("neomoon-iroh: offering {addr}");
    }
}

/// The node's key from DIR/secret, made (0600) when there is none.
fn secret(dir: &Path) -> Result<SecretKey> {
    let file = dir.join("secret");
    if let Ok(text) = fs::read_to_string(&file) {
        return SecretKey::from_str(text.trim())
            .ok()
            .with_context(|| format!("{} is not a key", file.display()));
    }
    let key = SecretKey::generate();
    let hex: String = key.to_bytes().iter().map(|b| format!("{b:02x}")).collect();
    fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&file)
        .and_then(|mut f| f.write_all(hex.as_bytes()))
        .with_context(|| format!("writing {}", file.display()))?;
    Ok(key)
}

/// `forward add|del <device> <service>` and `forward list [<device>]`: edit or show the `+service`
/// words of DEVICE's lines in `allowed` (in DIR), then have the proxy's sockets follow. The node
/// reads the file again at every stream, so a change applies at once.
fn forward(dir: &Path, args: &[&str]) -> Result<()> {
    let file = dir.join("allowed");
    let text = fs::read_to_string(&file).with_context(|| format!("reading {}", file.display()))?;
    let (add, device, service) = match *args {
        ["list"] => (None, None, None),
        ["list", device] => (None, Some(device), None),
        ["add", device, service] => (Some(true), Some(device), Some(service)),
        ["del", device, service] => (Some(false), Some(device), Some(service)),
        _ => bail!(
            "usage: neomoon-iroh forward add|del <device> <service> | forward list [<device>]"
        ),
    };
    let (Some(add), Some(device), Some(service)) = (add, device, service) else {
        let all = allow::forwards(&text);
        ensure!(
            device.is_none_or(|d| all.iter().any(|(n, _)| n == d)),
            "no device {:?}",
            device.unwrap_or("")
        );
        for (name, services) in all.iter().filter(|(n, _)| device.is_none_or(|d| d == n)) {
            println!(
                "{name}: {}",
                if services.is_empty() {
                    "-".to_owned()
                } else {
                    services.join(" ")
                }
            );
        }
        return Ok(());
    };
    if add
        && !dir
            .parent()
            .is_some_and(|p| p.join(service).join("run").exists())
    {
        eprintln!(
            "neomoon-iroh: no service {service:?} here: nothing is served until there is one"
        );
    }
    match allow::set_forward(&text, device, service, add)? {
        None => println!(
            "{device} {} {service} already",
            if add { "lists" } else { "does not list" }
        ),
        Some(new) => {
            allow::write(&file, &new)?;
            println!(
                "{device} {} {service}",
                if add {
                    "may now reach"
                } else {
                    "may no longer reach"
                }
            );
        }
    }
    // the proxy's socket of the service appears or goes with the Caddyfile
    let done = std::process::Command::new("claude-services")
        .arg("proxy-config")
        .status();
    if !done.is_ok_and(|s| s.success()) {
        eprintln!(
            "neomoon-iroh: the proxy did not follow: run `claude-services proxy-config` in the manager container"
        );
    }
    Ok(())
}

#[tokio::main]
async fn main() -> Result<()> {
    // RUST_LOG (e.g. iroh=debug) prints iroh's own tracing on stderr: its candidates and hole punching
    if env::var_os("RUST_LOG").is_some() {
        tracing_subscriber::fmt()
            .with_env_filter(tracing_subscriber::EnvFilter::from_default_env())
            .with_writer(std::io::stderr)
            .with_ansi(false)
            .init();
    }
    let dir = env::current_dir()?;
    let key = secret(&dir)?;
    let args: Vec<String> = env::args().skip(1).collect();
    match args.iter().map(String::as_str).collect::<Vec<_>>()[..] {
        ["id"] => {
            println!("{}", key.public());
            return Ok(());
        }
        ["key"] => {
            // the device's Emacs has no random source of its own fit for a secret
            let bytes = SecretKey::generate().to_bytes();
            println!(
                "{}",
                bytes[..16]
                    .iter()
                    .map(|b| format!("{b:02x}"))
                    .collect::<String>()
            );
            return Ok(());
        }
        ["pair", ticket, code] => return client::pair(key, &dir, ticket, code).await,
        ["connect", ref ports @ ..] => return client::connect(key, &dir, ports).await,
        ["act", "deny", id] => return client::act(key, &dir, id).await,
        ["forward", ref rest @ ..] => return forward(&dir, rest),
        [] => {}
        _ => bail!(
            "usage: neomoon-iroh [id | key | pair <ticket> <code> | connect <port>[=<service>]... | act deny <id> | forward add|del <device> <service> | forward list [<device>]]"
        ),
    }
    let services = PathBuf::from(env::var_os("HOME").context("no HOME")?).join("claude/.services");
    let path =
        |var, default| env::var_os(var).map_or_else(|| services.join(default), PathBuf::from);
    let gateway = path("NEOMOON_IROH_GATEWAY", "neomoon-gateway/tunnel");
    let ctx = Arc::new(Ctx {
        allowed: Allowed(dir.join("allowed")),
        fwd: path("NEOMOON_IROH_FORWARDS", "proxy/fwd"),
        paths: Paths(dir.join("paths.json"), Mutex::default()),
        gateway,
    });
    let pairs = ctx.gateway.with_file_name("pair"); // the desktop's pairings, beside its socket
    ctx.paths.save(&BTreeMap::new()); // nobody is connected after a restart
    let mut builder = Endpoint::builder(presets::N0)
        .secret_key(key)
        .alpns(vec![
            ALPN.to_vec(),
            NEOMOON_ALPN.to_vec(),
            PAIR_ALPN.to_vec(),
        ])
        .hooks(Gate(ctx.clone()));
    if let Some(port) = env::var("NEOMOON_IROH_PORT").ok().filter(|p| !p.is_empty()) {
        let port: u16 = port.parse().context("NEOMOON_IROH_PORT is not a port")?;
        builder = builder.bind_addr(SocketAddr::from(([0, 0, 0, 0], port)))?;
    }
    let mut fixed = BTreeSet::new();
    for addr in env::var("NEOMOON_IROH_ADDRS")
        .unwrap_or_default()
        .split(',')
    {
        if !addr.trim().is_empty() {
            let addr = addr
                .trim()
                .parse()
                .with_context(|| format!("NEOMOON_IROH_ADDRS: {addr} is not ip:port"))?;
            fixed.insert(addr);
            builder = builder.external_addr(addr);
        }
    }
    let endpoint = builder.bind().await?;
    let mut offered = Offered::new(fixed);
    let lan = dir.join("lan-addrs");
    follow_lan_addrs(&endpoint, &lan, &mut offered).await;
    let watched = endpoint.clone();
    tokio::spawn(async move {
        loop {
            sleep(Duration::from_secs(5)).await;
            follow_lan_addrs(&watched, &lan, &mut offered).await;
        }
    });
    if timeout(Duration::from_secs(10), endpoint.online())
        .await
        .is_err()
    {
        eprintln!("neomoon-iroh: no home relay yet: the ticket names no relay");
    }
    // id and relay only: the container's own addresses mean nothing to a client (the
    // NEOMOON_IROH_ADDRS and lan-addrs' are offered when a client hole-punches)
    let mut addr = EndpointAddr::new(endpoint.id());
    for relay in endpoint.addr().relay_urls() {
        addr = addr.with_relay_url(relay.clone());
    }
    fs::write(
        dir.join("ticket"),
        format!("{}\n", EndpointTicket::new(addr)),
    )?;
    fs::write(dir.join("node-id"), format!("{}\n", endpoint.id()))?;
    eprintln!(
        "neomoon-iroh: node {}, clients from {}, to {} and {}",
        endpoint.id(),
        ctx.allowed.0.display(),
        ctx.gateway.display(),
        ctx.fwd.display()
    );
    loop {
        let incoming = tokio::select! {
            incoming = endpoint.accept() => incoming,
            _ = tokio::signal::ctrl_c() => None,
        };
        let Some(incoming) = incoming else { break };
        let (ctx, pairs) = (ctx.clone(), pairs.clone());
        tokio::spawn(async move {
            // a refused node ends here, with the Gate's line already logged
            let Ok(conn) = incoming.await else { return };
            let id = conn.remote_id();
            let done = if conn.alpn() == PAIR_ALPN {
                pair::serve(conn, &pairs, &ctx.allowed.0).await
            } else {
                serve(conn, ctx).await
            };
            if let Err(e) = done {
                eprintln!("neomoon-iroh: {id}: {e:#}");
            }
        });
    }
    endpoint.close().await;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn a_stream_names_its_target_in_one_short_line() {
        let mut ok = &b"neomoon 1 graphs\nGET / HTTP/1.1"[..];
        assert_eq!(ask(&mut ok).await.unwrap(), "graphs");
        assert_eq!(ok, b"GET / HTTP/1.1", "nothing past the line is read");
        let long = format!("neomoon 1 {}\n", "a".repeat(60));
        for bad in [
            "hello",
            "neomoon 2 graphs\n",
            "graphs\n",
            long.as_str(),
            "neomoon 1 x",
        ] {
            assert!(ask(&mut bad.as_bytes()).await.is_err(), "{bad:?}");
        }
    }

    #[tokio::test]
    async fn a_bound_endpoint_offers_what_lan_addrs_lists_now() {
        let dir = env::temp_dir().join(format!("nm-iroh-lan-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let file = dir.join("lan-addrs");
        let endpoint = Endpoint::builder(presets::N0DisableRelay)
            .bind()
            .await
            .unwrap();
        let mut offered = Offered::default();
        let has = async |addr: &str, want: bool| {
            let addr: SocketAddr = addr.parse().unwrap();
            timeout(Duration::from_secs(10), async {
                while endpoint.addr().ip_addrs().any(|a| *a == addr) != want {
                    sleep(Duration::from_millis(50)).await;
                }
            })
            .await
            .unwrap_or_else(|_| panic!("{addr} offered is not {want}"));
        };
        fs::write(&file, "192.0.2.1:47614\n").unwrap();
        follow_lan_addrs(&endpoint, &file, &mut offered).await;
        has("192.0.2.1:47614", true).await;
        fs::write(&file, "198.51.100.1:47614\n").unwrap();
        follow_lan_addrs(&endpoint, &file, &mut offered).await;
        has("198.51.100.1:47614", true).await;
        has("192.0.2.1:47614", false).await;
        fs::remove_file(&file).unwrap();
        follow_lan_addrs(&endpoint, &file, &mut offered).await;
        has("198.51.100.1:47614", false).await;
        endpoint.close().await;
        fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn paths_file_follows_path_and_rtt() {
        let dir = env::temp_dir().join(format!("nm-iroh-paths-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let p = Paths(dir.join("paths.json"), Mutex::default());
        let read =
            || -> serde_json::Value { serde_json::from_slice(&fs::read(&p.0).unwrap()).unwrap() };
        assert!(p.set("phone", "relay", "relay:x", 40));
        assert_eq!(read()["phone"]["path"], "relay");
        assert!(
            !p.set("phone", "relay", "relay:x", 44),
            "a small rtt change is no rewrite"
        );
        assert!(p.set("phone", "relay", "relay:x", 90));
        assert_eq!(read()["phone"]["rtt_ms"], 90);
        assert!(p.set("phone", "direct", "10.0.2.50:1", 90));
        assert_eq!(read()["phone"]["addr"], "10.0.2.50:1");
        p.remove("phone");
        assert!(read().as_object().unwrap().is_empty());
        fs::remove_dir_all(&dir).ok();
    }
}
