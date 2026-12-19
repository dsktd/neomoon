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
//!   allowed   the clients, one a line: `<node id> <device> [readonly] [secrets] [approve] [alarms]`
//!
//! From the environment (the service's `env`): NEOMOON_IROH_PORT binds the UDP socket to that port
//! (else a random one), so a host relay of it (`neom port add <port>/udp --lan`) is a direct
//! path; NEOMOON_IROH_ADDRS, comma-separated `ip:port`, are the host's addresses of that relay,
//! offered to clients, since the container's own addresses mean nothing to them. Each client's
//! path (direct or relay) is logged when it changes, and the current ones of the connected clients
//! are in `paths.json` (Paths), which the gateway answers a device with.
//!
//! A node whose id is not in `allowed` is refused when its handshake ends, before any stream. An
//! allowed one is that device: each of its streams goes to the gateway's tunnel socket behind a
//! line naming the device, which the gateway trusts instead of a key. `allowed` is read again for
//! every connection and every few seconds while a stream is open, so removing a line ends that
//! device's streams. Nothing else is reachable through this node, but for pairing (pair.rs): any
//! node may send one pairing code, which adds it to `allowed` when the code is good.
//!
//!   neomoon-iroh                        serve
//!   neomoon-iroh id                     print this node's id (making the key when there is none)
//!   neomoon-iroh key                    print a fresh random secret, 32 hex digits
//!   neomoon-iroh pair <ticket> <code>   pair with a host (client.rs)
//!   neomoon-iroh connect <port>         the client's end of the tunnel (client.rs)
//!   neomoon-iroh act deny <id>          deny a permission prompt once, then exit (client.rs)

use std::{
    collections::BTreeMap,
    env, fs,
    io::Write,
    net::SocketAddr,
    os::unix::fs::OpenOptionsExt,
    path::{Path, PathBuf},
    str::FromStr,
    sync::{Arc, Mutex},
    time::{Duration, SystemTime, UNIX_EPOCH},
};

mod client;
mod pair;

use anyhow::{Context, Result, bail, ensure};
use iroh::{
    Endpoint, EndpointAddr, EndpointId, SecretKey,
    endpoint::{AfterHandshakeOutcome, Connection, EndpointHooks, VarInt, presets},
};
use iroh_tickets::endpoint::EndpointTicket;
use pair::PAIR_ALPN;
use tokio::{
    io::{AsyncWriteExt, copy},
    net::UnixStream,
    time::{sleep, timeout},
};

/// dumbpipe's ALPN and the bytes its connecting side sends first.
const ALPN: &[u8] = b"DUMBPIPEV0";
const HANDSHAKE: [u8; 5] = *b"hello";
const FLAGS: [&str; 4] = ["readonly", "secrets", "approve", "alarms"];
const REFUSED: u32 = 403;

/// The allowlist file. It is read on every question, so an edit applies at once.
#[derive(Debug)]
struct Allowed(PathBuf);

/// The gateway's device name: `[a-z0-9][a-z0-9-]{0,31}`.
fn device_name(s: &str) -> bool {
    let ok = |c: char| c.is_ascii_lowercase() || c.is_ascii_digit();
    (1..=32).contains(&s.len()) && s.starts_with(ok) && s.chars().all(|c| ok(c) || c == '-')
}

/// One line of the allowlist as (node id, "<device> <flags>"), the flags joined by commas or `-`.
fn parse_line(line: &str) -> Result<Option<(EndpointId, String)>> {
    let line = line.split('#').next().unwrap_or("");
    let mut words = line.split_whitespace();
    let Some(id) = words.next() else {
        return Ok(None);
    };
    let id = EndpointId::from_str(id).ok().context("bad node id")?;
    let name = words.next().context("no device name")?;
    ensure!(device_name(name), "bad device name {name:?}");
    let flags: Vec<&str> = words.collect();
    if let Some(bad) = flags.iter().find(|f| !FLAGS.contains(f)) {
        bail!("unknown flag {bad:?}");
    }
    let flags = if flags.is_empty() {
        "-".to_owned()
    } else {
        flags.join(",")
    };
    Ok(Some((id, format!("{name} {flags}"))))
}

impl Allowed {
    /// The "<device> <flags>" of the node ID, or None when no good line names it.
    fn device(&self, id: &EndpointId) -> Option<String> {
        let text = fs::read_to_string(&self.0).ok()?;
        for (n, line) in text.lines().enumerate() {
            match parse_line(line) {
                Ok(Some((allowed, device))) if allowed == *id => return Some(device),
                Ok(_) => {}
                Err(e) => eprintln!(
                    "neomoon-iroh: {}:{}: {e:#}, line ignored",
                    self.0.display(),
                    n + 1
                ),
            }
        }
        None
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
        let time = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs());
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
struct Gate(Arc<Allowed>);

impl EndpointHooks for Gate {
    async fn after_handshake(&self, conn: &Connection) -> AfterHandshakeOutcome {
        let id = conn.remote_id();
        if conn.alpn() == PAIR_ALPN || self.0.device(&id).is_some() {
            return AfterHandshakeOutcome::Accept;
        }
        eprintln!("neomoon-iroh: refused {id}: not in {}", self.0.0.display());
        AfterHandshakeOutcome::Reject {
            error_code: VarInt::from_u32(REFUSED),
            reason: b"this node is not allowed".to_vec(),
        }
    }
}

/// Carry the one stream of CONN to the gateway's tunnel socket, as the device ALLOWED names.
async fn serve(
    conn: Connection,
    allowed: Arc<Allowed>,
    gateway: PathBuf,
    paths: Arc<Paths>,
) -> Result<()> {
    let id = conn.remote_id();
    let Some(device) = allowed.device(&id) else {
        conn.close(VarInt::from_u32(REFUSED), b"this node is not allowed");
        return Ok(());
    };
    let (mut send, mut recv) = conn.accept_bi().await?;
    let mut hello = [0u8; HANDSHAKE.len()];
    recv.read_exact(&mut hello).await?;
    ensure!(hello == HANDSHAKE, "not a dumbpipe stream");
    let mut sock = UnixStream::connect(&gateway)
        .await
        .with_context(|| format!("the gateway's tunnel socket {}", gateway.display()))?;
    // The gateway reads who this is from here, before any byte of the remote client
    sock.write_all(format!("neomoon-tunnel 1 {device}\n").as_bytes())
        .await?;
    let (mut from_gateway, mut to_gateway) = sock.into_split();
    let up = async {
        let _ = copy(&mut recv, &mut to_gateway).await;
        let _ = to_gateway.shutdown().await;
    };
    let down = async {
        let _ = copy(&mut from_gateway, &mut send).await;
        let _ = send.finish();
    };
    let revoked = async {
        let name = device.split_whitespace().next().unwrap_or(&device);
        let mut path = String::new();
        while allowed.device(&id).as_deref() == Some(&device) {
            let (kind, addr, rtt) = selected_path(&conn);
            let now = format!("{kind} {addr}");
            if now != path {
                eprintln!("neomoon-iroh: {device}: path {now}, rtt {rtt} ms");
                path = now;
            }
            if kind != "none" {
                paths.set(name, kind, &addr, rtt);
            }
            sleep(Duration::from_secs(5)).await;
        }
    };
    tokio::select! {
        _ = async { tokio::join!(up, down) } => {
            // let the last bytes reach the client before the connection goes
            let _ = timeout(Duration::from_secs(5), conn.closed()).await;
        }
        _ = revoked => {
            eprintln!("neomoon-iroh: closed {id}: no longer allowed as {device}");
            conn.close(VarInt::from_u32(REFUSED), b"this node is no longer allowed");
        }
    }
    paths.remove(device.split_whitespace().next().unwrap_or(&device));
    Ok(())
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

#[tokio::main]
async fn main() -> Result<()> {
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
        ["connect", port] => {
            return client::connect(key, &dir, port.parse().context("bad port")?).await;
        }
        ["act", "deny", id] => return client::act(key, &dir, id).await,
        [] => {}
        _ => bail!(
            "usage: neomoon-iroh [id | key | pair <ticket> <code> | connect <port> | act deny <id>]"
        ),
    }
    let gateway = match env::var_os("NEOMOON_IROH_GATEWAY") {
        Some(path) => PathBuf::from(path),
        None => PathBuf::from(env::var_os("HOME").context("no HOME")?)
            .join("claude/.services/neomoon-gateway/tunnel"),
    };
    // the desktop's pairings, beside the gateway's socket
    let pairs = gateway.with_file_name("pair");
    let allowed = Arc::new(Allowed(dir.join("allowed")));
    let paths = Arc::new(Paths(dir.join("paths.json"), Mutex::default()));
    paths.save(&BTreeMap::new()); // nobody is connected after a restart
    let mut builder = Endpoint::builder(presets::N0)
        .secret_key(key)
        .alpns(vec![ALPN.to_vec(), PAIR_ALPN.to_vec()])
        .hooks(Gate(allowed.clone()));
    if let Some(port) = env::var("NEOMOON_IROH_PORT").ok().filter(|p| !p.is_empty()) {
        let port: u16 = port.parse().context("NEOMOON_IROH_PORT is not a port")?;
        builder = builder.bind_addr(SocketAddr::from(([0, 0, 0, 0], port)))?;
    }
    for addr in env::var("NEOMOON_IROH_ADDRS").unwrap_or_default().split(',') {
        if !addr.trim().is_empty() {
            builder = builder.external_addr(
                addr.trim()
                    .parse()
                    .with_context(|| format!("NEOMOON_IROH_ADDRS: {addr} is not ip:port"))?,
            );
        }
    }
    let endpoint = builder.bind().await?;
    if timeout(Duration::from_secs(10), endpoint.online())
        .await
        .is_err()
    {
        eprintln!("neomoon-iroh: no home relay yet: the ticket names no relay");
    }
    // id and relay only: the container's own addresses mean nothing to a client (the
    // NEOMOON_IROH_ADDRS are offered when a client hole-punches)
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
        "neomoon-iroh: node {}, clients from {}, to {}",
        endpoint.id(),
        allowed.0.display(),
        gateway.display()
    );
    loop {
        let incoming = tokio::select! {
            incoming = endpoint.accept() => incoming,
            _ = tokio::signal::ctrl_c() => None,
        };
        let Some(incoming) = incoming else { break };
        let (allowed, gateway, pairs, paths) =
            (allowed.clone(), gateway.clone(), pairs.clone(), paths.clone());
        tokio::spawn(async move {
            // a refused node ends here, with the Gate's line already logged
            let Ok(conn) = incoming.await else { return };
            let id = conn.remote_id();
            let done = if conn.alpn() == PAIR_ALPN {
                pair::serve(conn, &pairs, &allowed.0).await
            } else {
                serve(conn, allowed, gateway, paths).await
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

    #[test]
    fn paths_file_follows_path_and_rtt() {
        let dir = env::temp_dir().join(format!("nm-iroh-paths-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let p = Paths(dir.join("paths.json"), Mutex::default());
        let read = || -> serde_json::Value {
            serde_json::from_slice(&fs::read(&p.0).unwrap()).unwrap()
        };
        assert!(p.set("phone", "relay", "relay:x", 40));
        assert_eq!(read()["phone"]["path"], "relay");
        assert!(!p.set("phone", "relay", "relay:x", 44), "a small rtt change is no rewrite");
        assert!(p.set("phone", "relay", "relay:x", 90));
        assert_eq!(read()["phone"]["rtt_ms"], 90);
        assert!(p.set("phone", "direct", "10.0.2.50:1", 90));
        assert_eq!(read()["phone"]["addr"], "10.0.2.50:1");
        p.remove("phone");
        assert!(read().as_object().unwrap().is_empty());
        fs::remove_dir_all(&dir).ok();
    }
}
