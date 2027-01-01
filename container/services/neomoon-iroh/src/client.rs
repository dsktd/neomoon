//! The client side, for a device with no dumbpipe of its own (the Neomoon APK ships this binary
//! as libneomoon-iroh.so). Run in the device's own directory, which holds its `secret` (0600,
//! made on the first run) and, once paired, `host-ticket`.
//!
//!   neomoon-iroh pair <ticket> <code>   send a pairing code to the host; prints the device name
//!   neomoon-iroh connect <port>[=<service>] ...
//!                                       serve 127.0.0.1:<port>: `<port>` as `dumbpipe connect-tcp` does
//!                                       (the gateway), `<port>=<service>` a service the host lists
//!   neomoon-iroh act deny <id>          deny the pending permission prompt <id>, once, and exit
//!
//! Any program on the device can open a local port; on a phone that is every other app. So
//! `connect` carries a TCP connection only when its first request has the header
//! `X-Neomoon-Key: $NEOMOON_TUNNEL_KEY`, a secret the device's Emacs made and passes in the
//! environment. The gateway ignores that header on the tunnel; it only proves the local caller.

use std::{
    collections::HashSet, env, fs, io::Write, os::unix::fs::OpenOptionsExt, path::Path,
    str::FromStr, sync::Mutex, time::Duration,
};

use anyhow::{Context, Result, anyhow, bail, ensure};
use iroh::{
    Endpoint, EndpointAddr, SecretKey,
    endpoint::{Connection, RecvStream, SendStream, presets},
};
use iroh_tickets::endpoint::EndpointTicket;
use tokio::{
    io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt, copy},
    net::{TcpListener, TcpStream},
    time::{Instant, timeout},
};

use crate::{
    ALPN, HANDSHAKE, NEOMOON_ALPN,
    allow::{GATEWAY, service_name},
    pair::{PAIR_ALPN, same},
};

/// The host's ticket, kept once a pairing went through.
const HOST_TICKET: &str = "host-ticket";
/// What `connect` leaves for the device's Emacs and its own next start: its service forwards, in the
/// client's directory.
const FORWARDS: &str = "forwards.json";

fn host(ticket: &str) -> Result<EndpointAddr> {
    let ticket = EndpointTicket::from_str(ticket.trim()).context("not an iroh ticket")?;
    Ok(ticket.endpoint_addr().clone())
}

async fn endpoint(key: SecretKey) -> Result<Endpoint> {
    let builder = Endpoint::builder(presets::N0).secret_key(key);
    // No resolv.conf on Android, and the system's resolver needs the JVM this process does not
    // have: the default public resolvers answer instead.
    #[cfg(target_os = "android")]
    let builder = builder.dns_resolver(iroh::dns::DnsResolver::builder().build());
    Ok(builder.bind().await?)
}

/// Send CODE to the host of TICKET; on success keep the ticket in DIR and print the device.
pub async fn pair(key: SecretKey, dir: &Path, ticket: &str, code: &str) -> Result<()> {
    let addr = host(ticket)?;
    let endpoint = endpoint(key).await?;
    let answer = timeout(Duration::from_secs(60), async {
        let conn = endpoint.connect(addr, PAIR_ALPN).await?;
        let (mut send, mut recv) = conn.open_bi().await?;
        send.write_all(format!("{}\n", code.trim()).as_bytes())
            .await?;
        send.finish()?;
        let answer = recv.read_to_end(256).await?;
        conn.close(0u32.into(), b"done");
        anyhow::Ok(String::from_utf8_lossy(&answer).trim().to_owned())
    })
    .await
    .map_err(|_| anyhow!("the host did not answer within a minute"))??;
    endpoint.close().await;
    let device = answer.strip_prefix("ok ").ok_or_else(|| {
        anyhow!(
            "the host refused: {}",
            answer.strip_prefix("no ").unwrap_or(&answer)
        )
    })?;
    fs::write(dir.join(HOST_TICKET), format!("{}\n", ticket.trim()))?;
    // the name only: the rights are the host's to hold
    println!("{}", device.split_whitespace().next().unwrap_or(device));
    Ok(())
}

/// The bytes of TCP up to the end of its first request's head (and what came with it).
async fn head(tcp: &mut TcpStream) -> Result<Vec<u8>> {
    let (mut buf, mut chunk) = (Vec::new(), [0u8; 4096]);
    while !buf.windows(4).any(|w| w == b"\r\n\r\n") {
        ensure!(buf.len() < 16 << 10, "request head too long");
        let n = tcp.read(&mut chunk).await?;
        ensure!(n > 0, "closed before a request");
        buf.extend_from_slice(&chunk[..n]);
    }
    Ok(buf)
}

/// The header lines of the request head HEAD, as (name, value).
fn headers(head: &str) -> impl Iterator<Item = (&str, &str)> {
    head.split("\r\n")
        .skip(1)
        .take_while(|line| !line.is_empty())
        .filter_map(|line| line.split_once(':'))
        .map(|(name, value)| (name.trim(), value.trim()))
}

/// Whether the request head HEAD has the header `X-Neomoon-Key: KEY`.
fn has_key(head: &[u8], key: &str) -> bool {
    headers(&String::from_utf8_lossy(head)).any(|(name, value)| {
        name.eq_ignore_ascii_case("x-neomoon-key") && same(value.as_bytes(), key.as_bytes())
    })
}

/// What a local connection's first request gets.
#[derive(Debug, PartialEq)]
enum Door {
    /// Carried to the host.
    Pass,
    /// Answered here, with these bytes, and closed.
    Reply(String),
    /// Closed.
    Deny,
}

/// One local port: what it is for and the secret its callers show.
struct Port {
    port: u16,
    target: String,
    key: String,
}

impl Port {
    /// The door of the first request HEAD. The gateway's port wants the header `X-Neomoon-Key`; a
    /// service's own port also takes its cookie, which `GET /.neomoon/open?k=<key>` sets (a browser
    /// cannot send the header) and answers with a redirect to the service's path, or to the local
    /// path of a trailing `&to=/...`. The cookie is
    /// `Lax`, as it is another app that opens the link: a browser keeps a `Strict` one from the
    /// redirect, and from each reload of that tab.
    fn door(&self, head: &[u8]) -> Door {
        if has_key(head, &self.key) {
            return Door::Pass;
        }
        if self.target == GATEWAY {
            return Door::Deny;
        }
        let text = String::from_utf8_lossy(head);
        // named for the port: a browser keeps one jar for all ports of a name, and a second app on
        // the device, another host's, has the same services
        let ours = format!("neomoon_fwd_{}={}", self.port, self.key);
        let cookie = headers(&text).any(|(name, value)| {
            name.eq_ignore_ascii_case("cookie")
                && value
                    .split(';')
                    .any(|c| same(c.trim().as_bytes(), ours.as_bytes()))
        });
        let mut line = text.split("\r\n").next().unwrap_or("").split(' ');
        let opens = line
            .next()
            .filter(|method| *method == "GET")
            .and_then(|_| line.next())
            .and_then(|path| {
                let (open, to) = match path.split_once("&to=") {
                    Some((open, to)) => (open, Some(to)),
                    None => (path, None),
                };
                let link = format!("/.neomoon/open?k={}", self.key);
                if !same(open.as_bytes(), link.as_bytes()) {
                    return None;
                }
                match to {
                    Some(to) => local_path(to).then(|| to.to_owned()),
                    None => Some(format!("/{}/", self.target)),
                }
            });
        let status = |status: &str, more: &str, body: &str| {
            Door::Reply(format!(
                "HTTP/1.1 {status}\r\n{more}Content-Length: {}\r\nConnection: close\r\n\r\n{body}",
                body.len()
            ))
        };
        if let Some(to) = opens {
            status(
                "302 Found",
                &format!(
                    "Location: {to}\r\nSet-Cookie: {ours}; HttpOnly; SameSite=Lax; Path=/\r\n"
                ),
                "",
            )
        } else if cookie {
            Door::Pass
        } else {
            status(
                "403 Forbidden",
                "Content-Type: text/plain\r\n",
                "Open this page from Neomoon's Settings again.\n",
            )
        }
    }

    /// Where a browser starts: the port's open link.
    fn url(&self) -> String {
        format!(
            "http://{}.localhost:{}/.neomoon/open?k={}",
            self.target, self.port, self.key
        )
    }
}

/// A path of the service itself: a browser reads `//host` and `/\host` as another site, and drops
/// tabs and line ends before it does.
fn local_path(to: &str) -> bool {
    to.starts_with('/')
        && !to.starts_with("//")
        && !to.starts_with("/\\")
        && to.bytes().all(|b| b.is_ascii_graphic())
}

/// The ports of connect's arguments: `<port>` is the gateway, `<port>=<service>` a service.
/// The gateway's key is the caller's; a service's is the one it has in KEPT, the last start's
/// `forwards.json`, so a browser's open tabs last over a restart, else a fresh random one.
fn ports(args: &[&str], gateway_key: &str, kept: &serde_json::Value) -> Result<Vec<Port>> {
    let mut all: Vec<Port> = Vec::new();
    for arg in args {
        let (port, target) = arg.split_once('=').unwrap_or((arg, GATEWAY));
        let port = port
            .parse()
            .with_context(|| format!("bad port in {arg:?}"))?;
        ensure!(
            target == GATEWAY && !arg.contains('=') || service_name(target),
            "bad service name in {arg:?}"
        );
        ensure!(
            all.iter()
                .all(|p| p.port != port && (p.target != target || target == GATEWAY)),
            "{arg:?} repeats a port or a service"
        );
        let key = if target == GATEWAY {
            gateway_key.to_owned()
        } else {
            kept[target]["key"]
                .as_str()
                .filter(|key| key.len() == 32)
                .map_or_else(random_key, str::to_owned)
        };
        all.push(Port {
            port,
            target: target.to_owned(),
            key,
        });
    }
    ensure!(!all.is_empty(), "no port");
    Ok(all)
}

fn random_key() -> String {
    SecretKey::generate().to_bytes()[..16]
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect()
}

/// The `forwards.json` of DIR, null when there is none.
fn read_forwards(dir: &Path) -> serde_json::Value {
    fs::read(dir.join(FORWARDS))
        .ok()
        .and_then(|text| serde_json::from_slice(&text).ok())
        .unwrap_or_default()
}

/// `forwards.json` in DIR: each service's name to its port, key and the link to open it with. A
/// service that is not among PORTS loses its key. Written (0600, atomically) before `listening` is
/// printed.
fn write_forwards(dir: &Path, ports: &[Port]) -> Result<()> {
    let map: serde_json::Map<_, _> = ports
        .iter()
        .filter(|p| p.target != GATEWAY)
        .map(|p| {
            let one = serde_json::json!({"port": p.port, "key": p.key, "url": p.url()});
            (p.target.clone(), one)
        })
        .collect();
    let (file, tmp) = (dir.join(FORWARDS), dir.join(format!("{FORWARDS}.tmp")));
    fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(&tmp)
        .and_then(|mut f| f.write_all(&serde_json::to_vec(&map)?))
        .and_then(|()| fs::rename(&tmp, &file))
        .with_context(|| format!("writing {}", file.display()))
}

/// What the host said to a stream's first line, `ok` or `no <reason>`, up to 16 bytes.
async fn exchange(
    send: &mut (impl AsyncWrite + Unpin),
    recv: &mut (impl AsyncRead + Unpin),
    target: &str,
) -> Result<()> {
    send.write_all(format!("neomoon 1 {target}\n").as_bytes())
        .await?;
    let mut line = Vec::new();
    timeout(Duration::from_secs(10), async {
        loop {
            match recv.read_u8().await? {
                b'\n' => break,
                b => line.push(b),
            }
            ensure!(line.len() < 16, "answer too long");
        }
        anyhow::Ok(())
    })
    .await
    .map_err(|_| anyhow!("no answer within 10 s"))??;
    match &line[..] {
        b"ok" => Ok(()),
        other => bail!(
            "{}",
            String::from_utf8_lossy(other)
                .strip_prefix("no ")
                .unwrap_or("bad answer")
        ),
    }
}

/// A new connection to ADDR with its one stream, behind dumbpipe's handshake.
async fn open(
    endpoint: &Endpoint,
    addr: EndpointAddr,
) -> Result<(Connection, SendStream, RecvStream)> {
    let conn = endpoint.connect(addr, ALPN).await?;
    let (mut send, recv) = conn.open_bi().await?;
    send.write_all(&HANDSHAKE).await?;
    Ok((conn, send, recv))
}

/// How the client reaches the host: one connection over neomoon/1 for every stream, or, when the
/// host does not speak it, dumbpipe's protocol, a connection per stream, to the gateway only.
struct Link {
    endpoint: Endpoint,
    addr: EndpointAddr,
    state: tokio::sync::Mutex<State>,
    told: Mutex<HashSet<String>>,
}

struct State {
    conn: Option<Connection>,
    /// the host has no neomoon/1
    old: bool,
    /// no new attempt before this, after a failed one
    retry: Instant,
    delay: Duration,
}

/// Whether a failed connect means the host knows no such ALPN (an older host).
fn no_alpn(e: &anyhow::Error) -> bool {
    let text = format!("{e:#}").to_lowercase();
    ["alpn", "application protocol", "any known protocol"]
        .iter()
        .any(|m| text.contains(m))
}

impl Link {
    /// OLD starts a link that never tries neomoon/1: a client with nothing but the gateway.
    fn new(endpoint: Endpoint, addr: EndpointAddr, old: bool) -> Self {
        let state = State {
            conn: None,
            old,
            retry: Instant::now(),
            delay: Duration::from_secs(1),
        };
        Link {
            endpoint,
            addr,
            state: state.into(),
            told: Mutex::default(),
        }
    }

    /// Print MSG the first time only.
    fn tell(&self, msg: String) {
        if self.told.lock().unwrap().insert(msg.clone()) {
            eprintln!("neomoon-iroh: {msg}");
        }
    }

    /// The live neomoon/1 connection, made when there is none and the backoff allows; None when
    /// the host is an older one.
    async fn conn(&self) -> Result<Option<Connection>> {
        let mut st = self.state.lock().await;
        if st.old {
            return Ok(None);
        }
        if let Some(c) = &st.conn {
            match c.close_reason() {
                None => return Ok(Some(c.clone())),
                Some(why) => eprintln!("neomoon-iroh: connection closed: {why}"),
            }
            st.conn = None;
        }
        ensure!(
            Instant::now() >= st.retry,
            "the host is not reachable, retrying"
        );
        let made = timeout(
            Duration::from_secs(30),
            self.endpoint.connect(self.addr.clone(), NEOMOON_ALPN),
        )
        .await;
        let made = made
            .map_err(|_| anyhow!("no connection within 30 s"))
            .and_then(|r| r.map_err(Into::into));
        match made {
            Ok(c) => {
                st.delay = Duration::from_secs(1);
                st.conn = Some(c.clone());
                Ok(Some(c))
            }
            Err(e) if no_alpn(&e) => {
                eprintln!(
                    "neomoon-iroh: this host is older: only the gateway, service forwards need a newer host"
                );
                st.old = true;
                Ok(None)
            }
            Err(e) => {
                st.retry = Instant::now() + st.delay;
                st.delay = (st.delay * 2).min(Duration::from_secs(30));
                Err(e.context("connecting to the host"))
            }
        }
    }

    /// A stream to TARGET, with the connection to close after it when it is a connection of its own.
    async fn open(&self, target: &str) -> Result<(Option<Connection>, SendStream, RecvStream)> {
        let Some(conn) = self.conn().await? else {
            ensure!(target == GATEWAY, "service forwards need a newer host");
            let (conn, send, recv) = open(&self.endpoint, self.addr.clone()).await?;
            return Ok((Some(conn), send, recv));
        };
        let (mut send, mut recv) = conn.open_bi().await?;
        match exchange(&mut send, &mut recv, target).await {
            Ok(()) => Ok((None, send, recv)),
            Err(e) => {
                self.tell(format!("{target}: the host said no: {e}"));
                Err(e)
            }
        }
    }
}

/// Carry one local connection to the host, once its first request passes the door of PORT.
async fn carry(mut tcp: TcpStream, port: &Port, link: &Link) -> Result<()> {
    let head = timeout(Duration::from_secs(30), head(&mut tcp))
        .await
        .map_err(|_| anyhow!("no request within 30 s"))??;
    match port.door(&head) {
        Door::Pass => {}
        Door::Reply(reply) => {
            tcp.write_all(reply.as_bytes()).await?;
            return Ok(());
        }
        Door::Deny => bail!("a local connection without the tunnel's key, refused"),
    }
    let (conn, mut send, mut recv) = link.open(&port.target).await?;
    send.write_all(&head).await?;
    let (mut from_tcp, mut to_tcp) = tcp.into_split();
    let up = async {
        let _ = copy(&mut from_tcp, &mut send).await;
        let _ = send.finish();
    };
    let down = async {
        let _ = copy(&mut recv, &mut to_tcp).await;
        let _ = to_tcp.shutdown().await;
    };
    tokio::join!(up, down);
    if let Some(conn) = conn {
        conn.close(0u32.into(), b"done");
    }
    Ok(())
}

/// What the host's answer to a deny means: the line to print, or why it failed.
fn outcome(status: u16, body: &str) -> Result<&'static str> {
    match status {
        200 if body.contains("\"ok\":true") => Ok("denied"),
        200 if body.contains("no such pending request") => Ok("already answered"),
        403 => Err(anyhow!("this device may not answer prompts")),
        _ => Err(anyhow!("the host said {status}: {}", body.trim())),
    }
}

/// Deny the permission prompt ID on the host: one connection, one request, as the device that
/// holds this key. The host acts once per request id. This is the one place a notification's
/// action goes through; a biometric check (#542) belongs in the Java before it calls this.
pub async fn act(key: SecretKey, dir: &Path, id: &str) -> Result<()> {
    ensure!(
        (1..=50).contains(&id.len())
            && id
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"._-".contains(&b)),
        "not a prompt id"
    );
    let ticket = fs::read_to_string(dir.join(HOST_TICKET))
        .with_context(|| format!("not paired: no {HOST_TICKET} in {}", dir.display()))?;
    let addr = host(&ticket)?;
    let body = format!(
        r#"{{"id":"push-deny-{id}","kind":"approve","args":{{"id":"{id}","answer":"deny"}}}}"#
    );
    let request = format!(
        "POST /act HTTP/1.1\r\nHost: neomoon\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
        body.len()
    );
    let endpoint = endpoint(key).await?;
    let reply = timeout(Duration::from_secs(15), async {
        let (conn, mut send, mut recv) = open(&endpoint, addr).await?;
        send.write_all(request.as_bytes()).await?;
        send.finish()?;
        let reply = recv.read_to_end(64 << 10).await?;
        conn.close(0u32.into(), b"done");
        anyhow::Ok(String::from_utf8_lossy(&reply).into_owned())
    })
    .await
    .map_err(|_| anyhow!("the host did not answer within 15 s"))??;
    endpoint.close().await;
    let (head, body) = reply.split_once("\r\n\r\n").unwrap_or((&reply, ""));
    let status = head
        .split(' ')
        .nth(1)
        .and_then(|s| s.parse().ok())
        .unwrap_or(0);
    println!("{}", outcome(status, body)?);
    Ok(())
}

/// Serve 127.0.0.1 on each of ARGS, `<port>` (the gateway) or `<port>=<service>`, for the host DIR's
/// ticket names. A service's open link is kept, with its key, in `forwards.json` and nowhere else.
pub async fn connect(key: SecretKey, dir: &Path, args: &[&str]) -> Result<()> {
    let ticket = fs::read_to_string(dir.join(HOST_TICKET))
        .with_context(|| format!("not paired: no {HOST_TICKET} in {}", dir.display()))?;
    let addr = host(&ticket)?;
    let local = env::var("NEOMOON_TUNNEL_KEY").unwrap_or_default();
    let ports: &'static [Port] = ports(args, &local, &read_forwards(dir))?.leak();
    ensure!(
        local.len() >= 16 || ports.iter().all(|p| p.target != GATEWAY),
        "NEOMOON_TUNNEL_KEY is not set: no local caller could be checked"
    );
    let mut listeners = Vec::new();
    for p in ports {
        listeners.push(TcpListener::bind(("127.0.0.1", p.port)).await?);
    }
    write_forwards(dir, ports)?;
    let endpoint = endpoint(key).await?;
    let only_gateway = ports.iter().all(|p| p.target == GATEWAY);
    let link: &'static Link = Box::leak(Box::new(Link::new(
        endpoint.clone(),
        addr.clone(),
        only_gateway,
    )));
    for (p, listener) in ports.iter().zip(listeners) {
        // the line the starter waits for before it sends a request
        println!("listening 127.0.0.1:{} for {}", p.port, addr.id);
        tokio::spawn(async move {
            while let Ok((tcp, _)) = listener.accept().await {
                tokio::spawn(async move {
                    if let Err(e) = carry(tcp, p, link).await {
                        eprintln!("neomoon-iroh: {e:#}");
                    }
                });
            }
        });
    }
    let _ = tokio::signal::ctrl_c().await;
    endpoint.close().await;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ask;
    use iroh::endpoint::presets;

    const KEY: &str = "0123456789abcdef0123";

    fn service() -> Port {
        Port {
            port: 18444,
            target: "graphs".into(),
            key: KEY.into(),
        }
    }

    #[test]
    fn a_service_port_takes_the_header_or_the_cookie_and_opens_by_its_link() {
        let p = service();
        let get = |path: &str, more: &str| {
            format!("GET {path} HTTP/1.1\r\nHost: graphs.localhost\r\n{more}\r\n")
        };
        let pass = |h: String| p.door(h.as_bytes()) == Door::Pass;
        assert!(pass(get("/graphs/", &format!("X-Neomoon-Key: {KEY}\r\n"))));
        assert!(pass(get(
            "/graphs/",
            &format!("Cookie: a=b; neomoon_fwd_18444={KEY}\r\n")
        )));
        for bad in [
            get("/graphs/", ""),
            get("/graphs/", "Cookie: neomoon_fwd_18444=other\r\n"),
            get("/graphs/", &format!("Cookie: xneomoon_fwd_18444={KEY}\r\n")),
            get("/graphs/?x=/.neomoon/open?k=", ""),
        ] {
            let Door::Reply(r) = p.door(bad.as_bytes()) else {
                panic!("{bad:?}")
            };
            assert!(r.starts_with("HTTP/1.1 403"), "{r}");
        }
        let Door::Reply(r) = p.door(get(&format!("/.neomoon/open?k={KEY}"), "").as_bytes()) else {
            panic!("open")
        };
        assert!(
            r.starts_with("HTTP/1.1 302 Found\r\nLocation: /graphs/\r\n"),
            "{r}"
        );
        assert!(r.contains(&format!(
            "Set-Cookie: neomoon_fwd_18444={KEY}; HttpOnly; SameSite=Lax; Path=/"
        )));
        let open = |to: &str| {
            let head = get(&format!("/.neomoon/open?k={KEY}&to={to}"), "");
            match p.door(head.as_bytes()) {
                Door::Reply(r) => r,
                other => panic!("{other:?}"),
            }
        };
        assert!(open("/a/b.md?raw=1").contains("\r\nLocation: /a/b.md?raw=1\r\n"));
        for far in [
            "//evil.example",
            "/\\evil.example",
            "http://evil.example",
            "/\t/x",
        ] {
            assert!(open(far).starts_with("HTTP/1.1 403"), "{far}");
        }
        let wrong = get("/.neomoon/open?k=nope", "");
        assert!(matches!(p.door(wrong.as_bytes()), Door::Reply(r) if r.contains("403")));
    }

    #[test]
    fn the_gateway_port_takes_the_header_only() {
        let g = Port {
            port: 1,
            target: GATEWAY.into(),
            key: KEY.into(),
        };
        let with = format!("GET / HTTP/1.1\r\nX-Neomoon-Key: {KEY}\r\n\r\n");
        assert_eq!(g.door(with.as_bytes()), Door::Pass);
        let cookie = format!("GET / HTTP/1.1\r\nCookie: neomoon_fwd_1={KEY}\r\n\r\n");
        assert_eq!(g.door(cookie.as_bytes()), Door::Deny);
    }

    #[test]
    fn arguments_name_the_gateway_and_services() {
        let none = serde_json::Value::Null;
        let all = ports(&["18443", "18444=graphs", "18445=design"], KEY, &none).unwrap();
        assert_eq!(all[0].target, GATEWAY);
        assert_eq!(all[0].key, KEY);
        assert_eq!((all[1].port, all[1].target.as_str()), (18444, "graphs"));
        assert_ne!(all[1].key, all[2].key);
        assert_eq!(
            all[1].url(),
            format!(
                "http://graphs.localhost:18444/.neomoon/open?k={}",
                all[1].key
            )
        );
        for bad in [
            &["x"][..],
            &["1=Graphs"],
            &["1=gateway"],
            &["1=a", "1=b"],
            &["1=a", "2=a"],
            &["1="],
            &[],
        ] {
            assert!(ports(bad, KEY, &none).is_err(), "{bad:?}");
        }
    }

    #[test]
    fn a_service_keeps_its_key_over_restarts_until_it_is_off_the_list() {
        let dir = env::temp_dir().join(format!("nm-iroh-forwards-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let start = |args: &[&str]| {
            let all = ports(args, KEY, &read_forwards(&dir)).unwrap();
            write_forwards(&dir, &all).unwrap();
            all.last().unwrap().key.clone()
        };
        let first = start(&["1", "2=graphs"]);
        assert_eq!(start(&["1", "2=design", "3=graphs"]), first);
        start(&["1", "2=design"]);
        assert_ne!(start(&["1", "2=graphs"]), first);
        // no key is taken that a caller could show by guessing
        fs::write(dir.join(FORWARDS), r#"{"graphs":{"key":""}}"#).unwrap();
        assert_eq!(start(&["2=graphs"]).len(), 32);
        fs::remove_dir_all(&dir).ok();
    }

    #[tokio::test]
    async fn the_line_exchange_meets_the_hosts_reading() {
        for (answer, want) in [
            ("ok\n", None),
            ("no refused\n", Some("refused")),
            ("no busy\n", Some("busy")),
        ] {
            let (mut c_send, mut s_recv) = tokio::io::duplex(256);
            let (mut s_send, mut c_recv) = tokio::io::duplex(256);
            let host = async {
                assert_eq!(ask(&mut s_recv).await.unwrap(), "graphs");
                s_send.write_all(answer.as_bytes()).await.unwrap();
            };
            let (got, ()) = tokio::join!(exchange(&mut c_send, &mut c_recv, "graphs"), host);
            match want {
                None => got.unwrap(),
                Some(why) => assert_eq!(got.unwrap_err().to_string(), why),
            }
        }
    }

    /// A host that serves dumbpipe's ALPN only, as an older one does.
    #[tokio::test]
    async fn an_older_host_is_told_by_its_missing_alpn() {
        let server = Endpoint::builder(presets::N0DisableRelay)
            .alpns(vec![ALPN.to_vec()])
            .bind_addr("127.0.0.1:0")
            .unwrap()
            .bind()
            .await
            .unwrap();
        let addr = EndpointAddr::new(server.id()).with_ip_addr(server.bound_sockets()[0]);
        let accepting = tokio::spawn(async move {
            let _ = server.accept().await.unwrap().await;
        });
        let me = Endpoint::builder(presets::N0DisableRelay)
            .bind()
            .await
            .unwrap();
        let link = Link::new(me, addr, false);
        assert!(
            link.conn().await.unwrap().is_none(),
            "no neomoon/1: the old path"
        );
        assert!(
            link.open("graphs")
                .await
                .unwrap_err()
                .to_string()
                .contains("newer host")
        );
        accepting.abort();
    }

    #[test]
    fn a_deny_is_told_by_its_status_and_body() {
        assert_eq!(outcome(200, r#"{"ok":true}"#).unwrap(), "denied");
        let gone = r#"{"ok":false,"error":"approve: no such pending request"}"#;
        assert_eq!(outcome(200, gone).unwrap(), "already answered");
        assert!(outcome(403, "{}").is_err());
        assert!(outcome(502, "bad").is_err());
    }

    #[test]
    fn only_a_request_with_the_key_is_carried() {
        let key = "0123456789abcdef0123";
        let ok =
            format!("GET /client/bundle HTTP/1.1\r\nHost: x\r\nx-neomoon-key:  {key} \r\n\r\nbody");
        assert!(has_key(ok.as_bytes(), key));
        for bad in [
            "GET / HTTP/1.1\r\nHost: x\r\n\r\n".to_owned(),
            "GET / HTTP/1.1\r\nX-Neomoon-Key: tunnel\r\n\r\n".to_owned(),
            format!("GET / HTTP/1.1\r\nHost: x\r\n\r\nX-Neomoon-Key: {key}\r\n"),
            format!("X-Neomoon-Key: {key}\r\n\r\n"),
        ] {
            assert!(!has_key(bad.as_bytes(), key), "{bad:?}");
        }
    }
}
