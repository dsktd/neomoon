//! The client side, for a device with no dumbpipe of its own (the Neomoon APK ships this binary
//! as libneomoon-iroh.so). Run in the device's own directory, which holds its `secret` (0600,
//! made on the first run) and, once paired, `host-ticket`.
//!
//!   neomoon-iroh pair <ticket> <code>   send a pairing code to the host; prints the device name
//!   neomoon-iroh connect <port>         serve 127.0.0.1:<port> as `dumbpipe connect-tcp` does
//!   neomoon-iroh act deny <id>          deny the pending permission prompt <id>, once, and exit
//!
//! Any program on the device can open a local port; on a phone that is every other app. So
//! `connect` carries a TCP connection only when its first request has the header
//! `X-Neomoon-Key: $NEOMOON_TUNNEL_KEY`, a secret the device's Emacs made and passes in the
//! environment. The gateway ignores that header on the tunnel; it only proves the local caller.

use std::{env, fs, path::Path, str::FromStr, time::Duration};

use anyhow::{Context, Result, anyhow, ensure};
use iroh::{
    Endpoint, EndpointAddr, SecretKey,
    endpoint::{Connection, RecvStream, SendStream, presets},
};
use iroh_tickets::endpoint::EndpointTicket;
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt, copy},
    net::{TcpListener, TcpStream},
    time::timeout,
};

use crate::{
    ALPN, HANDSHAKE,
    pair::{PAIR_ALPN, same},
};

/// The host's ticket, kept once a pairing went through.
const HOST_TICKET: &str = "host-ticket";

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

/// Whether the request head HEAD has the header `X-Neomoon-Key: KEY`.
fn has_key(head: &[u8], key: &str) -> bool {
    String::from_utf8_lossy(head)
        .split("\r\n")
        .skip(1)
        .take_while(|line| !line.is_empty())
        .filter_map(|line| line.split_once(':'))
        .any(|(name, value)| {
            name.trim().eq_ignore_ascii_case("x-neomoon-key")
                && same(value.trim().as_bytes(), key.as_bytes())
        })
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

/// Carry TCP over a new connection to ADDR, one stream, behind dumbpipe's handshake, once its
/// first request shows KEY.
async fn carry(
    mut tcp: TcpStream,
    key: &str,
    endpoint: Endpoint,
    addr: EndpointAddr,
) -> Result<()> {
    let head = timeout(Duration::from_secs(30), head(&mut tcp))
        .await
        .map_err(|_| anyhow!("no request within 30 s"))??;
    ensure!(
        has_key(&head, key),
        "a local connection without the tunnel's key, refused"
    );
    let (conn, mut send, mut recv) = open(&endpoint, addr).await?;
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
    conn.close(0u32.into(), b"done");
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

/// Serve 127.0.0.1:PORT: each TCP connection is one connection to the host DIR's ticket names.
pub async fn connect(key: SecretKey, dir: &Path, port: u16) -> Result<()> {
    let ticket = fs::read_to_string(dir.join(HOST_TICKET))
        .with_context(|| format!("not paired: no {HOST_TICKET} in {}", dir.display()))?;
    let addr = host(&ticket)?;
    let local = env::var("NEOMOON_TUNNEL_KEY").unwrap_or_default();
    ensure!(
        local.len() >= 16,
        "NEOMOON_TUNNEL_KEY is not set: no local caller could be checked"
    );
    let local: &'static str = local.leak();
    let listener = TcpListener::bind(("127.0.0.1", port)).await?;
    let endpoint = endpoint(key).await?;
    // the line the starter waits for before it sends a request
    println!("listening 127.0.0.1:{port} for {}", addr.id);
    loop {
        let tcp = tokio::select! {
            accepted = listener.accept() => accepted?.0,
            _ = tokio::signal::ctrl_c() => break,
        };
        let (endpoint, addr) = (endpoint.clone(), addr.clone());
        tokio::spawn(async move {
            if let Err(e) = carry(tcp, local, endpoint, addr).await {
                eprintln!("neomoon-iroh: {e:#}");
            }
        });
    }
    endpoint.close().await;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::{has_key, outcome};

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
