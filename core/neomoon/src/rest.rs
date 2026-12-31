//! A session whose spec says `rest` is ended when it was idle for long, and starts again only when
//! something is said to it, with a new conversation: an old one would be read again whole, for one
//! more message. Its role keeps its state in files.

use std::fs;
use std::fs::OpenOptions;
use std::os::unix::fs::OpenOptionsExt;
use std::path::Path;
use std::process::Command;
use std::time::Duration;
use std::time::SystemTime;

use anyhow::Context;
use anyhow::Result;
use anyhow::ensure;
use rusqlite::Connection;
use serde_json::Value;

use crate::Store;
use crate::immediate;
use crate::place;
use crate::start::Unit;
use crate::start::unit_state;

const IDLE: Duration = Duration::from_secs(600);
/// Tokens of a conversation that is not worth ending.
const SMALL: u64 = 40_000;
/// The readers of a heartbeat take one of ten minutes as stale.
const BEAT: Duration = Duration::from_secs(120);

/// Of the jobs that were lost, how many are named, and how much of each.
const NAMED: usize = 10;
const DESCRIPTION: usize = 200;

/// How much claude had read for its last answer.
pub(crate) fn holds(
    db: &Connection,
    session: &str,
    tokens: u64,
) -> Result<()> {
    db.execute(
        "INSERT INTO live (session, tokens, tasks) VALUES (?1, ?2, 0)
         ON CONFLICT (session) DO UPDATE SET tokens = excluded.tokens",
        (session, tokens as i64),
    )?;
    Ok(())
}

/// claude's list of what runs in the background; one that has ended may still be on it.
pub(crate) fn tasks(
    db: &Connection,
    session: &str,
    event: &Value,
) -> Result<()> {
    let runs = |task: &&Value| task["status"].as_str().is_none_or(|s| s == "running");
    let list = event["tasks"].as_array().map_or(&[][..], Vec::as_slice);
    db.execute(
        "INSERT INTO live (session, tokens, tasks) VALUES (?1, 0, ?2)
         ON CONFLICT (session) DO UPDATE SET tasks = excluded.tasks",
        (session, list.iter().filter(runs).count() as i64),
    )?;
    // A job that is gone from the list stays until a turn ends: on SIGTERM claude empties its
    // list before it ends, and gives no result.
    db.execute("UPDATE jobs SET listed = 0 WHERE session = ?1", [session])?;
    for task in list.iter().filter(runs) {
        let (Some(id), Some(kind @ ("local_bash" | "local_agent"))) =
            (task["task_id"].as_str(), task["task_type"].as_str())
        else {
            continue;
        };
        let what = task["description"].as_str().unwrap_or_default();
        db.execute(
            "INSERT INTO jobs VALUES (?1, ?2, ?3, ?4, 1)
             ON CONFLICT (session, id) DO UPDATE SET listed = 1",
            (session, id, kind, what),
        )?;
    }
    Ok(())
}

/// A turn has ended, so claude lived on: it knows of the jobs that left its list.
pub(crate) fn turn_ended(
    db: &Connection,
    session: &str,
) -> Result<()> {
    db.execute(
        "DELETE FROM jobs WHERE session = ?1 AND listed = 0",
        [session],
    )?;
    Ok(())
}

/// What the next run is told of the jobs that ended with the old claude; they are then forgotten.
pub(crate) fn lost(
    db: &Connection,
    session: &str,
) -> Result<Option<String>> {
    let jobs = db
        .prepare("SELECT kind, what FROM jobs WHERE session = ?1 ORDER BY rowid")?
        .query_map([session], |r| {
            Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    db.execute("DELETE FROM jobs WHERE session = ?1", [session])?;
    if jobs.is_empty() {
        return Ok(None);
    }
    let mut text =
        "These ran in the background when the last claude ended, and may have been lost:"
            .to_owned();
    for (kind, what) in jobs.iter().take(NAMED) {
        let kind = if kind == "local_agent" {
            "agent"
        } else {
            "command"
        };
        let what = what.split_whitespace().collect::<Vec<_>>().join(" ");
        let what: String = what.chars().take(DESCRIPTION).collect();
        text += &format!("\n- {kind}: {what}");
    }
    if let Some(more) = jobs.len().checked_sub(NAMED).filter(|more| *more > 0) {
        text += &format!("\n- and {more} more");
    }
    text += "\nCheck before you start them again.";
    Ok(Some(text))
}

/// A new run has begun: what ran in the background ended with the old one.
pub(crate) fn begun(
    db: &Connection,
    session: &str,
) -> Result<()> {
    db.execute("UPDATE live SET tasks = 0 WHERE session = ?1", [session])?;
    db.execute("DELETE FROM resting WHERE session = ?1", [session])?;
    place::all_over(db, session)
}

/// Tell 1.0's roles that somebody looks after this one. Gives the time until the next beat.
pub(crate) fn beat(file: &Path) -> Result<Duration> {
    let last = fs::symlink_metadata(file).and_then(|m| m.modified());
    let age = last.ok().and_then(|at| at.elapsed().ok());
    if let Some(left) = age
        .and_then(|age| BEAT.checked_sub(age))
        .filter(|left| !left.is_zero())
    {
        return Ok(left);
    }
    // others can write there: no link, and no pipe that would hold up the caller
    OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(false)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(file)
        .and_then(|file| file.set_modified(SystemTime::now()))
        .with_context(|| file.display().to_string())?;
    Ok(BEAT)
}

impl Store {
    /// End the session's run if it was idle for long. Gives the time until it may be, if it is idle.
    pub(crate) fn rest(
        &self,
        session: &str,
    ) -> Result<Option<Duration>> {
        // what is said from here on waits for the commit, and then for the next run
        let tx = immediate(&self.db)?;
        let idle: bool = tx.query_row(
            "SELECT EXISTS (SELECT 1 FROM sessions JOIN live ON live.session = id
                     WHERE id = ?1 AND state = 'idle' AND tokens >= ?2 AND tasks = 0)
                 AND NOT EXISTS (SELECT 1 FROM messages WHERE session = ?1 AND state != 'confirmed')
                 AND NOT EXISTS (SELECT 1 FROM troubles WHERE session = ?1)",
            (session, SMALL as i64),
            |r| r.get(0),
        )?;
        if !idle {
            return Ok(None);
        }
        let journal = fs::metadata(self.journal_path(session, self.run(session)?))?;
        let quiet = journal.modified()?.elapsed().unwrap_or_default();
        if quiet < IDLE {
            return Ok(Some(IDLE - quiet));
        }
        tx.execute("INSERT OR REPLACE INTO resting VALUES (?1)", [session])?;
        // the next run finds no conversation to go on with
        tx.execute(
            "UPDATE runs SET claude = NULL WHERE session = ?1",
            [session],
        )?;
        tx.execute("DELETE FROM live WHERE session = ?1", [session])?;
        // none runs: what is left here ended long ago
        tx.execute("DELETE FROM jobs WHERE session = ?1", [session])?;
        place::all_over(&tx, session)?;
        tx.execute("DELETE FROM nearly_full WHERE session = ?1", [session])?;
        let unit = self.unit_name(session)?;
        if unit_state(&unit)? == Unit::Alive {
            let status = Command::new("systemctl")
                .args(["--user", "stop", "--no-block", &unit])
                .status()?;
            ensure!(status.success(), "systemctl stop {unit} failed");
        }
        tx.commit()?;
        eprintln!("{session}: idle, rests until something is said to it");
        Ok(None)
    }

    /// Whether it rests and nothing calls for it.
    pub(crate) fn rests(
        &self,
        session: &str,
    ) -> Result<bool> {
        Ok(self.db.query_row(
            "SELECT EXISTS (SELECT 1 FROM resting JOIN sessions ON id = session
                     WHERE session = ?1 AND state = 'idle')
                 AND NOT EXISTS (SELECT 1 FROM messages WHERE session = ?1 AND state != 'confirmed')",
            [session],
            |r| r.get(0),
        )?)
    }
}
