//! What keeps a session from the API: the document's `trouble` field, the probe that tells a dead
//! resolver from a dead route, and when the broker sends the session on again.

use std::net::SocketAddr;
use std::net::TcpStream;
use std::net::ToSocketAddrs;
use std::sync::mpsc;
use std::thread;
use std::time::Duration;

use serde::Deserialize;
use serde::Serialize;
use serde_json::Value;

use crate::env;

#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    /// The API's name does not resolve.
    Dns,
    /// It resolves, and no connection to it comes up.
    Route,
    /// The API is reached and does not serve (5xx, 529).
    Api,
    Limit,
    Auth,
    #[default]
    Other,
}

impl Kind {
    pub fn of_status(status: u16) -> Kind {
        match status {
            401 | 403 => Kind::Auth,
            429 => Kind::Limit,
            500..=599 => Kind::Api,
            _ => Kind::Other,
        }
    }
}

/// One trouble, from its first failure to the next answer of the API.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Trouble {
    pub kind: Kind,
    /// The HTTP status; absent when there was no HTTP answer.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub status: Option<u16>,
    pub since: f64,
    pub attempt: u64,
    pub max: u64,
    /// When claude tries again; absent once the turn gave up.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub next: Option<f64>,
    /// When the turn gave up; absent while claude still retries.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ended: Option<f64>,
    /// How often the broker has sent the session on again by itself.
    pub sends: u32,
}

/// What the broker says once the API can be reached again. The transcript's Retry says the same.
pub const RESEND: &str = "The connection to the API is back. Go on with what my last message asked.";
/// The most automatic sends in one trouble; after them it waits for the user.
pub const SENDS_MAX: u32 = 3;
/// Seconds between two probes, and the longest the recovery sleeps before it looks again.
pub const PROBE_EVERY: f64 = 10.0;
/// Seconds after the end of a turn the API did not serve, by the sends already made.
const API_WAITS: [f64; SENDS_MAX as usize] = [60.0, 300.0, 900.0];

/// What the recovery does now.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Step {
    /// Nothing to recover from, or not by itself.
    Stop,
    Wait(f64),
    /// Send as soon as the API can be reached.
    Probe,
    Send,
}

/// The recovery's next step at `now`; `free` is whether no turn runs and the broker is not stopping.
pub fn step(
    trouble: Option<&Trouble>,
    free: bool,
    now: f64,
) -> Step {
    let Some(trouble) = trouble.filter(|t| free && t.sends < SENDS_MAX) else { return Step::Stop };
    let Some(ended) = trouble.ended else { return Step::Stop };
    match trouble.kind {
        Kind::Dns | Kind::Route => Step::Probe,
        Kind::Api => match ended + API_WAITS[trouble.sends as usize] - now {
            left if left > 0.0 => Step::Wait(left),
            _ => Step::Send,
        },
        Kind::Limit | Kind::Auth | Kind::Other => Step::Stop,
    }
}

/// Whether claude's line reports a failure without an HTTP answer, so that a probe has to find out why.
pub fn unanswered(event: &Value) -> bool {
    let is = |k: &str, v: &str| event.get(k).and_then(Value::as_str) == Some(v);
    let none = |k: &str| event.get(k).is_none_or(Value::is_null);
    none("parent_tool_use_id")
        && (is("subtype", "api_retry") && none("error_status")
            || is("api_error", "connection_failed") && none("api_error_status"))
}

/// The host and port of a URL: 80 for http without a port, else 443.
fn endpoint(url: &str) -> Option<(String, u16)> {
    let (scheme, rest) = url.split_once("://").unwrap_or(("https", url));
    let authority = rest.split(['/', '?', '#']).next()?;
    let host = authority.rsplit('@').next()?;
    let port = if scheme == "http" { 80 } else { 443 };
    let (host, port) = match host.rsplit_once(':') {
        Some((h, p)) if !p.contains(']') => (h, p.parse().ok()?),
        _ => (host, port),
    };
    let host = host.trim_start_matches('[').trim_end_matches(']');
    (!host.is_empty()).then(|| (host.to_owned(), port))
}

/// Where claude connects first: its proxy, else ANTHROPIC_BASE_URL, else the API itself.
fn target() -> (String, u16) {
    ["HTTPS_PROXY", "https_proxy", "ANTHROPIC_BASE_URL"]
        .iter()
        .find_map(|k| endpoint(&env(k)?))
        .unwrap_or_else(|| ("api.anthropic.com".into(), 443))
}

/// Look the API's host up and connect to it, at most about 10 s: the step that fails, or `Api` when
/// both work.
pub fn probe() -> Kind {
    let (tx, rx) = mpsc::channel();
    // the resolver has no timeout to set: its thread may outlast the wait for it
    thread::spawn(move || {
        let _ = tx.send(target().to_socket_addrs().map(Iterator::collect::<Vec<SocketAddr>>));
    });
    let Ok(Ok(found)) = rx.recv_timeout(Duration::from_secs(5)) else { return Kind::Dns };
    let up = |a: &SocketAddr| TcpStream::connect_timeout(a, Duration::from_millis(1500)).is_ok();
    if found.iter().take(4).any(up) { Kind::Api } else { Kind::Route }
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    fn ended(
        kind: Kind,
        sends: u32,
    ) -> Trouble {
        Trouble { kind, sends, since: 50.0, ended: Some(100.0), ..Trouble::default() }
    }

    #[test]
    fn a_lost_connection_is_probed_and_the_api_is_given_time() {
        assert_eq!(step(Some(&ended(Kind::Dns, 0)), true, 101.0), Step::Probe);
        assert_eq!(step(Some(&ended(Kind::Route, 2)), true, 101.0), Step::Probe);
        for (sends, wait) in [(0, 60.0), (1, 300.0), (2, 900.0)] {
            let t = ended(Kind::Api, sends);
            assert_eq!(step(Some(&t), true, 100.0), Step::Wait(wait));
            assert_eq!(step(Some(&t), true, 100.0 + wait), Step::Send);
        }
    }

    #[test]
    fn nothing_is_sent_without_need_while_a_turn_runs_or_past_the_third_time() {
        let late = 10_000.0;
        assert_eq!(step(None, true, late), Step::Stop);
        for kind in [Kind::Dns, Kind::Route, Kind::Api] {
            assert_eq!(step(Some(&ended(kind, 0)), false, late), Step::Stop);
            assert_eq!(step(Some(&ended(kind, 3)), true, late), Step::Stop);
            assert_eq!(step(Some(&Trouble { ended: None, ..ended(kind, 0) }), true, late), Step::Stop, "claude still retries");
        }
        for kind in [Kind::Limit, Kind::Auth, Kind::Other] {
            assert_eq!(step(Some(&ended(kind, 0)), true, late), Step::Stop);
        }
    }

    #[test]
    fn only_a_failure_without_an_http_answer_needs_a_probe() {
        assert!(unanswered(&json!({"type": "system", "subtype": "api_retry", "error_status": null})));
        assert!(!unanswered(&json!({"type": "system", "subtype": "api_retry", "error_status": 529})));
        assert!(!unanswered(&json!({"type": "system", "subtype": "api_retry", "error_status": null, "parent_tool_use_id": "t"})));
        assert!(unanswered(&json!({"type": "result", "api_error": "connection_failed", "api_error_status": null})));
        assert!(!unanswered(&json!({"type": "result", "subtype": "success"})));
    }

    #[test]
    fn the_endpoint_of_a_url() {
        let of = |u: &str| endpoint(u).map(|(h, p)| format!("{h} {p}"));
        assert_eq!(of("https://api.example.com/v1").as_deref(), Some("api.example.com 443"));
        assert_eq!(of("http://127.0.0.1:8080").as_deref(), Some("127.0.0.1 8080"));
        assert_eq!(of("http://user:pw@proxy/").as_deref(), Some("proxy 80"));
        assert_eq!(of("https://[::1]:9/x").as_deref(), Some("::1 9"));
        assert_eq!(of("https://[::1]").as_deref(), Some("::1 443"));
        assert_eq!(of("https://"), None);
    }
}
