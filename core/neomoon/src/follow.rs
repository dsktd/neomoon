//! What the journal says: which messages claude has, and whether a turn is open. And the step
//! from one run to the next, which rests on both.

use std::fs::File;
use std::io;
use std::io::BufRead;
use std::io::BufReader;
use std::io::Seek;
use std::io::SeekFrom;
use std::path::Path;

use anyhow::Result;
use anyhow::ensure;
use rusqlite::Connection;
use serde_json::Value;

use crate::Store;
use crate::compact;
use crate::immediate;
use crate::place;
use crate::rest;
use crate::run_of;
use crate::say::NEOMOON;
use crate::say::insert;
use crate::trouble;
use crate::usage;

/// What a new run is told when the turn before it has no result.
pub const CUT: &str =
    "Your last turn was cut: claude ended before it gave a result. It does not go on by itself.";

#[derive(Debug, Default, PartialEq)]
pub struct Followed {
    /// Complete lines read.
    pub lines: usize,
    /// The uuids these lines confirmed.
    pub confirmed: Vec<String>,
}

impl Store {
    /// Read the current run's journal from the stored place, complete lines only. The place and
    /// what the lines changed are committed together.
    pub fn follow(
        &mut self,
        session: &str,
    ) -> Result<Followed> {
        let tx = immediate(&self.db)?;
        let run = run_of(&tx, session)?;
        let followed = read_journal(&tx, session, run, &self.journal_path(session, run))?;
        tx.commit()?;
        Ok(followed)
    }

    /// Remember that the newest run's claude was started. One that never was, as this program was
    /// killed before it, says nothing about the conversation it was to go on with.
    pub fn started(
        &self,
        session: &str,
    ) -> Result<()> {
        self.db.execute(
            "INSERT OR REPLACE INTO started (session, run) VALUES (?1, ?2)",
            (session, self.run(session)?),
        )?;
        Ok(())
    }

    /// Have the next run of the session go on with the claude conversation `id`, whose transcript the caller has
    /// put into the role's home. One that claude cannot load is left as `new_run` leaves any such.
    pub fn adopt(
        &mut self,
        session: &str,
        role: &str,
        id: &str,
    ) -> Result<()> {
        ensure!(is_uuid(id), "not a claude session id: {id:?}");
        self.add_session(session, role)?;
        self.db.execute(
            "UPDATE runs SET claude = ?2 WHERE session = ?1 AND n = (SELECT max(n) FROM runs WHERE session = ?1)",
            (session, id),
        )?;
        Ok(())
    }

    /// Start the next run. The caller has seen to it that the old claude is gone and starts the
    /// new one on the new run's files.
    pub fn new_run(
        &mut self,
        session: &str,
    ) -> Result<i64> {
        let (old, _old_input, held) = self.lock_input(session)?;
        let run = old + 1;
        let tx = immediate(&self.db)?;
        // the old journal alone says what was confirmed
        read_journal(&tx, session, old, &self.journal_path(session, old))?;
        // The newest id a journal named. But a run that was to resume, was started, was said something
        // and never got to an init line may be one claude cannot resume: the next starts afresh. The
        // id is kept, so at least every other start is without it until one names a new one.
        tx.execute(
            "INSERT INTO runs (session, n, journal_read, resume)
             SELECT ?1, ?3, 0, CASE WHEN resume IS NOT NULL AND claude IS NULL
                     AND EXISTS (SELECT 1 FROM started WHERE session = ?1 AND run = ?2)
                     AND EXISTS (SELECT 1 FROM messages WHERE session = ?1 AND run = ?2)
                 THEN NULL
                 ELSE (SELECT claude FROM runs WHERE session = ?1 AND claude IS NOT NULL
                       ORDER BY n DESC LIMIT 1)
                 END
             FROM runs WHERE session = ?1 AND n = ?2",
            (session, old, run),
        )?;
        let state: String =
            tx.query_row("SELECT state FROM sessions WHERE id = ?1", [session], |r| {
                r.get(0)
            })?;
        let cut = (state == "running").then(|| CUT.to_owned());
        let notice: Vec<String> = cut.into_iter().chain(rest::lost(&tx, session)?).collect();
        if !notice.is_empty() {
            insert(&tx, session, run, NEOMOON, &notice.join("\n\n"), None)?;
            // it goes first: what is still unconfirmed moves right behind it, in its order
            let cut = tx.last_insert_rowid();
            tx.execute(
                "UPDATE messages SET id = id + 1 + ?2 -
                     (SELECT min(id) FROM messages WHERE session = ?1 AND state != 'confirmed')
                 WHERE session = ?1 AND state != 'confirmed' AND id < ?2",
                (session, cut),
            )?;
        }
        tx.execute(
            "UPDATE messages SET run = ?2, state = 'stored', input_len = NULL WHERE session = ?1 AND state != 'confirmed'",
            (session, run),
        )?;
        tx.execute(
            "UPDATE sessions SET state = 'idle' WHERE id = ?1",
            [session],
        )?;
        rest::begun(&tx, session)?;
        tx.commit()?;
        self.touch(session, run)?;
        // the new run is there for every writer; `flush` takes the lock itself
        drop(held);
        self.flush(session)?;
        Ok(run)
    }
}

fn read_journal(
    db: &Connection,
    session: &str,
    run: i64,
    path: &Path,
) -> Result<Followed> {
    let mut followed = Followed::default();
    let mut place: i64 = db.query_row(
        "SELECT journal_read FROM runs WHERE session = ?1 AND n = ?2",
        (session, run),
        |r| r.get(0),
    )?;
    let file = match File::open(path) {
        Ok(file) => file,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(followed),
        Err(e) => return Err(e.into()),
    };
    ensure!(
        file.metadata()?.len() >= place as u64,
        "{} is shorter than what was read of it",
        path.display()
    );
    let mut reader = BufReader::new(file);
    reader.seek(SeekFrom::Start(place as u64))?;
    // A run that was ended to rest may still begin with a message. It counts for nothing: the next
    // run has a new conversation and is to get that message.
    let over: bool = db.query_row(
        "SELECT EXISTS (SELECT 1 FROM resting WHERE session = ?1)",
        [session],
        |r| r.get(0),
    )?;
    let mut line = Vec::new();
    loop {
        line.clear();
        reader.read_until(b'\n', &mut line)?;
        // a half line waits
        if line.last() != Some(&b'\n') {
            break;
        }
        place += line.len() as i64;
        followed.lines += 1;
        if !over {
            apply(db, session, run, &line, &mut followed.confirmed)?;
        }
    }
    db.execute(
        "UPDATE runs SET journal_read = ?3 WHERE session = ?1 AND n = ?2",
        (session, run, place),
    )?;
    Ok(followed)
}

fn is_uuid(id: &str) -> bool {
    id.len() == 36
        && id.bytes().enumerate().all(|(i, b)| match i {
            8 | 13 | 18 | 23 => b == b'-',
            _ => b.is_ascii_hexdigit(),
        })
}

/// claude has begun with a message: from here on it cannot be taken back.
fn taken_up(
    db: &Connection,
    session: &str,
    uuid: &str,
) -> Result<()> {
    db.execute(
        "DELETE FROM unread WHERE session = ?1 AND uuid = ?2",
        (session, uuid),
    )?;
    Ok(())
}

/// One stream-json line. Lines of subagents and lines claude made up count only for who is at work.
fn apply(
    db: &Connection,
    session: &str,
    run: i64,
    line: &[u8],
    confirmed: &mut Vec<String>,
) -> Result<()> {
    let Ok(event) = serde_json::from_slice::<Value>(line) else {
        return Ok(());
    };
    if event["type"] == "system" {
        place::heard(db, session, &event)?;
    }
    if event["parent_tool_use_id"].is_string() || event["isSynthetic"] == true {
        return Ok(());
    }
    if event["type"] == "system" && event["subtype"] == "compact_boundary" {
        return compact::done(db, session, run, &event);
    }
    if event["type"] == "system" && event["subtype"] == "status" && event["status"] == "compacting"
    {
        return compact::begun(db, session);
    }
    if event["type"] == "system" && event["subtype"] == "background_tasks_changed" {
        return rest::tasks(db, session, &event);
    }
    if event["type"] == "system" && event["subtype"] == "init" {
        // claude's tools can write here, and the id becomes an argument
        if let Some(id) = event["session_id"].as_str().filter(|id| is_uuid(id)) {
            db.execute(
                "UPDATE runs SET claude = ?3 WHERE session = ?1 AND n = ?2",
                (session, run, id),
            )?;
        }
        return Ok(());
    }
    if event["type"] == "command_lifecycle" {
        // it comes before the replay, by seconds when claude thinks first
        if event["state"] == "started"
            && let Some(uuid) = event["command_uuid"].as_str()
        {
            taken_up(db, session, uuid)?;
        }
        return Ok(());
    }
    if event["type"] == "rate_limit_event" {
        return usage::limits(db, session, &event);
    }
    let state = match event["type"].as_str() {
        Some("user") => {
            if let Some(uuid) = event["uuid"].as_str().filter(|_| event["isReplay"] == true) {
                taken_up(db, session, uuid)?;
                let changed = db.execute(
                    "UPDATE messages SET state = 'confirmed' WHERE session = ?1 AND uuid = ?2 AND state != 'confirmed'",
                    (session, uuid),
                )?;
                if changed > 0 {
                    confirmed.push(uuid.to_owned());
                }
            }
            "running"
        }
        Some("assistant") => {
            compact::notice(db, session, run, &event)?;
            "running"
        }
        Some("result") => {
            compact::wish(db, session, run, &event)?;
            trouble::turn_ended(db, session, &event)?;
            rest::turn_ended(db, session)?;
            "idle"
        }
        _ => return Ok(()),
    };
    db.execute(
        "UPDATE sessions SET state = ?2 WHERE id = ?1",
        (session, state),
    )?;
    Ok(())
}
