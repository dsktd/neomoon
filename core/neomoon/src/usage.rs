//! The plan's limits as claude's journal says them, for the file that usage-db reads in a role's
//! home. In 1.0 the status line writes that file, and a session of 2.0 has none.
//!
//! A sample waits in the store from the line that gave it until it is written. It is taken out
//! first: a program that is killed in between loses it, and the next one says the same again.

use std::fs;
use std::fs::OpenOptions;
use std::io;
use std::io::Write;
use std::os::fd::AsRawFd;
use std::os::unix::fs::OpenOptionsExt;
use std::path::Path;
use std::path::PathBuf;

use anyhow::Context;
use anyhow::Result;
use rusqlite::Connection;
use serde_json::Map;
use serde_json::Value;

use crate::Store;
use crate::now;
use crate::show;

/// A `rate_limit_event`: what it says of the two windows that usage-db knows.
pub(crate) fn limits(
    db: &Connection,
    session: &str,
    event: &Value,
) -> Result<()> {
    let windows = &event["rate_limit_info"]["unifiedWindows"];
    let mut sample = Map::new();
    for name in ["five_hour", "seven_day"] {
        let window = &windows[name];
        let Some(used) = window["utilization"].as_f64() else {
            continue;
        };
        // a fraction here, percent in the file
        let percent = (used * 10_000.0).round() / 100.0;
        sample.insert(format!("{name}_used"), percent.into());
        if let Some(at) = window["resetsAt"].as_i64() {
            sample.insert(format!("{name}_resets_at"), at.into());
        }
    }
    if sample.is_empty() {
        return Ok(());
    }
    sample.insert("ts".into(), now()?.into());
    if let Some(id) = event["session_id"].as_str() {
        sample.insert("session_id".into(), id.into());
    }
    db.execute(
        "INSERT INTO usage (session, sample) VALUES (?1, ?2)",
        (session, Value::Object(sample).to_string()),
    )?;
    Ok(())
}

impl Store {
    /// Append the waiting samples to `.claude/usage.jsonl` in the role's home. The role can write
    /// there, so no link is followed.
    pub fn write_usage(
        &self,
        session: &str,
        home: &Path,
    ) -> Result<()> {
        let mut query = self
            .db
            .prepare("DELETE FROM usage WHERE session = ?1 RETURNING sample")?;
        let samples = query
            .query_map([session], |r| r.get::<_, String>(0))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        if samples.is_empty() {
            return Ok(());
        }
        let folder = home.join(".claude");
        match fs::create_dir(&folder) {
            Err(e) if e.kind() != io::ErrorKind::AlreadyExists => return Err(e.into()),
            _ => {}
        }
        let held = OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW)
            .open(&folder)
            .with_context(|| folder.display().to_string())?;
        // the file in the folder that was opened, whatever has that name by now
        let file = PathBuf::from(format!("/proc/self/fd/{}/usage.jsonl", held.as_raw_fd()));
        show::open(&file)?.write_all((samples.join("\n") + "\n").as_bytes())?;
        Ok(())
    }
}
