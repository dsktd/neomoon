//! A turn that ended because the API could not be reached, or did not serve: the session is sent on
//! once it can go on, three times at most until a turn works. A limit or a refused login is the
//! user's to settle, so nothing is sent then.

use std::net::SocketAddr;
use std::net::TcpStream;
use std::net::ToSocketAddrs;
use std::thread;
use std::thread::JoinHandle;
use std::time::Duration;
use std::time::Instant;
use std::time::SystemTime;
use std::time::UNIX_EPOCH;

use anyhow::Result;
use rusqlite::Connection;
use serde_json::Value;

use crate::Store;
use crate::immediate;
use crate::run_of;
use crate::say::NEOMOON;
use crate::say::insert;

const BACK: &str = "The connection to the API is back. Go on with what the last message asked.";
/// Seconds to give an API that does not serve, by how often the session was sent on.
const PAUSES: [i64; 3] = [60, 300, 900];
const PROBE_EVERY: Duration = Duration::from_secs(10);
/// How soon to look whether a probe is done.
const SOON: Duration = Duration::from_secs(1);

fn now() -> Result<i64> {
    Ok(SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs() as i64)
}

/// The end of a turn: a trouble that lasts, or none any more.
pub(crate) fn turn_ended(
    db: &Connection,
    session: &str,
    event: &Value,
) -> Result<()> {
    let status = event["api_error_status"].as_u64();
    let lost = status.is_none() && event["api_error"] == "connection_failed";
    let down = status.is_some_and(|s| (500..600).contains(&s));
    if event["terminal_reason"] == "api_error" && (lost || down) {
        db.execute(
            "INSERT INTO troubles (session, lost, ended, sends) VALUES (?1, ?2, ?3, 0)
             ON CONFLICT (session) DO UPDATE SET lost = excluded.lost, ended = excluded.ended",
            (session, lost, now()?),
        )?;
    } else {
        db.execute("DELETE FROM troubles WHERE session = ?1", [session])?;
    }
    Ok(())
}

/// Whether a connection to the API comes up, in at most 6 s once its name is found.
fn reachable() -> bool {
    let found = ("api.anthropic.com", 443).to_socket_addrs();
    let up = |a: &SocketAddr| TcpStream::connect_timeout(a, Duration::from_millis(1500)).is_ok();
    found.is_ok_and(|mut all| all.by_ref().take(4).any(|a| up(&a)))
}

/// Sends the sessions on. The probe is a thread of its own, as a dead network answers slowly.
pub(crate) struct Recovery {
    probe: fn() -> bool,
    probing: Option<JoinHandle<bool>>,
    /// When to look again.
    again: Option<Instant>,
}

impl Default for Recovery {
    fn default() -> Recovery {
        Recovery {
            probe: reachable,
            probing: None,
            again: None,
        }
    }
}

impl Recovery {
    pub(crate) fn look(
        &mut self,
        store: &mut Store,
    ) -> Result<()> {
        let early = self.again.is_some_and(|at| at > Instant::now());
        let waiting = store.troubles()?;
        let mut next = Vec::new();
        for (session, _, due) in waiting.iter().filter(|(_, lost, _)| !lost) {
            match due - now()? {
                left if left > 0 => next.push(Duration::from_secs(left as u64)),
                _ => store.send_on(session)?,
            }
        }
        let lost: Vec<&String> = waiting
            .iter()
            .filter(|(_, lost, _)| *lost)
            .map(|(session, ..)| session)
            .collect();
        let probed = self.probing.take_if(|p| p.is_finished());
        match probed.map(|p| p.join().unwrap_or(false)) {
            Some(true) => {
                for session in lost {
                    store.send_on(session)?;
                }
            }
            Some(_) if !lost.is_empty() => next.push(PROBE_EVERY),
            Some(_) => {}
            None if self.probing.is_some() => next.push(SOON),
            None if lost.is_empty() => {}
            // another wake in between: the pause still counts
            None if early => {
                next.extend(
                    self.again
                        .map(|at| at.saturating_duration_since(Instant::now())),
                );
            }
            None => {
                self.probing = Some(thread::spawn(self.probe));
                next.push(SOON);
            }
        }
        self.again = next.into_iter().min().map(|left| Instant::now() + left);
        Ok(())
    }

    /// How long until the next look is due, if one is.
    pub(crate) fn due(&self) -> Option<Duration> {
        let left = self.again?.saturating_duration_since(Instant::now());
        // one that is overdue could not be looked at: no faster than this
        Some(if left.is_zero() { SOON } else { left })
    }
}

impl Store {
    /// The wanted sessions that wait for the API and for nothing else: whether the connection was
    /// lost, and when an API that did not serve may be asked again.
    fn troubles(&self) -> Result<Vec<(String, bool, i64)>> {
        let mut query = self.db.prepare(
            "SELECT t.session, t.lost, t.ended, t.sends FROM troubles t
             JOIN sessions s ON s.id = t.session JOIN wanted w ON w.session = t.session
             WHERE s.state = 'idle' AND NOT EXISTS
                 (SELECT 1 FROM messages m WHERE m.session = t.session AND m.state != 'confirmed')",
        )?;
        let rows = query.query_map([], |r| {
            Ok((
                r.get(0)?,
                r.get(1)?,
                r.get::<_, i64>(2)?,
                r.get::<_, usize>(3)?,
            ))
        })?;
        let mut list = Vec::new();
        for row in rows {
            let (session, lost, ended, sends): (String, bool, i64, usize) = row?;
            if let Some(pause) = PAUSES.get(sends) {
                list.push((session, lost, ended + pause));
            }
        }
        Ok(list)
    }

    /// Say that it is back, unless somebody else has spoken in between.
    fn send_on(
        &mut self,
        session: &str,
    ) -> Result<()> {
        let tx = immediate(&self.db)?;
        let sent = tx.execute(
            "UPDATE troubles SET sends = sends + 1 WHERE session = ?1 AND NOT EXISTS
                 (SELECT 1 FROM messages WHERE session = ?1 AND state != 'confirmed')",
            [session],
        )?;
        if sent > 0 {
            insert(&tx, session, run_of(&tx, session)?, NEOMOON, BACK, None)?;
        }
        tx.commit()?;
        self.flush(session)
    }
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::fs::OpenOptions;
    use std::io::Write;
    use std::path::PathBuf;

    use serde_json::json;

    use super::*;

    const S: &str = "s1";

    fn world(name: &str) -> (PathBuf, Store) {
        let root =
            std::env::temp_dir().join(format!("neomoon-trouble-{}-{name}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        let mut store = Store::open(&root).unwrap();
        store.add_session(S, "test").unwrap();
        store
            .db
            .execute("INSERT INTO wanted VALUES (?1, 'spec')", [S])
            .unwrap();
        (root, store)
    }

    /// claude has what it was given, and its turn ends so.
    fn ends(
        store: &mut Store,
        how: Value,
    ) {
        let mut file = OpenOptions::new()
            .append(true)
            .open(store.journal_path(S, 1))
            .unwrap();
        for message in store.messages(S).unwrap() {
            let heard = json!({"type": "user", "isReplay": true, "uuid": message.uuid});
            writeln!(file, "{heard}").unwrap();
        }
        writeln!(file, "{how}").unwrap();
        store.follow(S).unwrap();
    }

    fn failed(status: Option<u16>) -> Value {
        let error = status.map_or("connection_failed", |_| "server_error");
        json!({"type": "result", "subtype": "success", "is_error": true, "result": "API Error",
            "terminal_reason": "api_error", "api_error": error, "api_error_status": status})
    }

    fn sent(store: &Store) -> usize {
        let all = store.messages(S).unwrap();
        all.iter().filter(|m| m.text == BACK).count()
    }

    /// Look until the probe that this starts was heard.
    fn probed(
        recovery: &mut Recovery,
        store: &mut Store,
    ) {
        recovery.again = None;
        recovery.look(store).unwrap();
        while recovery.probing.is_some() {
            thread::sleep(Duration::from_millis(5));
            recovery.look(store).unwrap();
        }
    }

    #[test]
    fn a_lost_connection_is_probed_and_the_session_sent_on_three_times_at_most() {
        let (root, mut store) = world("lost");
        let mut recovery = Recovery {
            probe: || false,
            ..Recovery::default()
        };
        recovery.look(&mut store).unwrap();
        assert!(recovery.due().is_none(), "nothing to do");

        ends(&mut store, failed(None));
        probed(&mut recovery, &mut store);
        assert_eq!(sent(&store), 0);
        assert!(recovery.due().unwrap() > Duration::from_secs(8));
        recovery.look(&mut store).unwrap();
        assert!(recovery.probing.is_none(), "not before the pause is over");

        recovery.probe = || true;
        for n in 1..=3 {
            probed(&mut recovery, &mut store);
            assert_eq!(sent(&store), n);
            recovery.again = None;
            recovery.look(&mut store).unwrap();
            assert!(recovery.probing.is_none(), "it was sent and not heard yet");
            ends(&mut store, failed(None));
        }
        probed(&mut recovery, &mut store);
        assert_eq!(sent(&store), 3);

        // a turn that works ends the trouble, and the next one counts anew
        ends(&mut store, json!({"type": "result", "subtype": "success"}));
        ends(&mut store, failed(None));
        store.store(S, "user", "never mind").unwrap();
        probed(&mut recovery, &mut store);
        assert_eq!(sent(&store), 3, "the user was first");
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn an_api_that_does_not_serve_is_given_time_and_a_limit_is_not_ours() {
        let (root, mut store) = world("down");
        let mut recovery = Recovery::default();
        ends(&mut store, failed(Some(529)));
        recovery.look(&mut store).unwrap();
        assert_eq!(sent(&store), 0);
        assert!(recovery.due().unwrap() > Duration::from_secs(55));
        store
            .db
            .execute("UPDATE troubles SET ended = ended - 60", [])
            .unwrap();
        recovery.look(&mut store).unwrap();
        assert_eq!(sent(&store), 1);

        for status in [429, 401, 400] {
            ends(&mut store, failed(Some(status)));
            recovery.look(&mut store).unwrap();
            assert!(recovery.due().is_none(), "{status}");
        }
        let _ = fs::remove_dir_all(&root);
    }
}
