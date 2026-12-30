//! What a session does, for the screens of 1.0: its journals copied into the one file that
//! `neomoond session follow` serves, in the shape the old broker gave it. It goes with `bus`.
//!
//! Each line written there says how far the journal is copied, so the file alone knows where to go
//! on, and a program that is killed in between neither loses a line nor writes one twice.

use std::fs;
use std::fs::File;
use std::fs::OpenOptions;
use std::io;
use std::io::BufRead;
use std::io::BufReader;
use std::io::Seek;
use std::io::SeekFrom;
use std::io::Write;
use std::os::unix::fs::FileExt;
use std::os::unix::fs::OpenOptionsExt;
use std::path::Path;
use std::time::SystemTime;
use std::time::UNIX_EPOCH;

use anyhow::Context;
use anyhow::Result;
use anyhow::ensure;
use rusqlite::OptionalExtension;
use serde_json::Map;
use serde_json::Value;
use serde_json::json;

use crate::Store;

/// The key of a line's mark: the run and the place in its journal behind the line.
const MARK: &str = "copied";
/// Bytes after which the file is put aside at the end of a turn, as the old broker does.
const ROTATE: u64 = 20 * 1024 * 1024;
/// The roles the launcher ships (`container/roles.json`): they may run outside this store.
const ROLES: [&str; 4] = ["intake", "manager", "mechanic", "runner"];

/// Open what others can replace: no link, and no pipe that would hold up the caller.
pub(crate) fn open(path: &Path) -> Result<File> {
    let file = OpenOptions::new()
        .read(true)
        .append(true)
        .create(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(path)
        .with_context(|| path.display().to_string())?;
    ensure!(
        file.metadata()?.is_file(),
        "{} is not a file",
        path.display()
    );
    Ok(file)
}

/// The mark of the last whole line that has one.
fn last_mark(file: &File) -> Result<Option<(i64, u64)>> {
    let len = file.metadata()?.len();
    let mut size = 64 * 1024;
    loop {
        let start = len.saturating_sub(size);
        let mut bytes = vec![0; (len - start) as usize];
        file.read_exact_at(&mut bytes, start)?;
        let mark = bytes.split(|&b| b == b'\n').rev().find_map(|line| {
            // the first one may be the end of a line, which is no JSON object
            let line: Value = serde_json::from_slice(line).ok()?;
            Some((line[MARK][0].as_i64()?, line[MARK][1].as_u64()?))
        });
        if mark.is_some() || start == 0 {
            return Ok(mark);
        }
        size *= 8;
    }
}

impl Store {
    /// Bring the file in `folder` up to what the session's journals say.
    pub fn show(
        &self,
        session: &str,
        folder: &Path,
    ) -> Result<()> {
        let path = folder.join("stream.jsonl");
        let aside = folder.join("stream.jsonl.1");
        let mut out = open(&path)?;
        let len = out.metadata()?.len();
        let newest = self.run(session)?;
        let mark = match last_mark(&out)? {
            // it was just put aside
            None if len == 0 && aside.exists() => last_mark(&open(&aside)?)?,
            mark => mark,
        };
        // others can write there too: a mark that cannot be is none
        let known = mark.filter(|&(run, place)| {
            let journal = fs::metadata(self.journal_path(session, run));
            (1..=newest).contains(&run) && place <= journal.map_or(0, |m| m.len())
        });
        let (mut run, mut place) = known.unwrap_or((newest, 0));
        if len > 0 {
            let mut last = [0];
            out.read_exact_at(&mut last, len - 1)?;
            if last != [b'\n'] {
                out.write_all(b"\n")?;
            }
        }
        // what another program left there ends here
        if known.is_none() && len > 0 {
            restart(&mut out, run)?;
        }
        loop {
            match File::open(self.journal_path(session, run)) {
                Ok(file) => {
                    let mut reader = BufReader::new(file);
                    reader.seek(SeekFrom::Start(place))?;
                    let mut line = Vec::new();
                    // a half line waits
                    while reader.read_until(b'\n', &mut line)? > 0 && line.ends_with(b"\n") {
                        place += line.len() as u64;
                        if let Some(event) = self.shown(session, &line)? {
                            let field = |key| event.get(key).and_then(Value::as_str);
                            let end = field("type") == Some("result")
                                && field("parent_tool_use_id").is_none();
                            write(&mut out, event, run, place)?;
                            if end && out.metadata()?.len() > ROTATE {
                                fs::rename(&path, &aside)?;
                                out = open(&path)?;
                            }
                        }
                        line.clear();
                    }
                }
                Err(e) if e.kind() == io::ErrorKind::NotFound => {}
                Err(e) => return Err(e.into()),
            }
            if run == newest {
                return Ok(());
            }
            run += 1;
            place = 0;
            restart(&mut out, run)?;
        }
    }

    /// Whether a bus message from `from` is another agent's: another role's or another host's.
    /// The rest are service alarms and the session's own role.
    fn is_peer(
        &self,
        session: &str,
        from: &str,
    ) -> Result<bool> {
        let (own, known): (String, bool) = self.db.query_row(
            "SELECT role, EXISTS (SELECT 1 FROM sessions WHERE role = ?2)
             FROM sessions WHERE id = ?1",
            (session, from),
            |r| Ok((r.get(0)?, r.get(1)?)),
        )?;
        Ok(from != own && (from.starts_with("host:") || ROLES.contains(&from) || known))
    }

    /// A line of the journal as the old code knows it, or `None` for one that is not to be shown.
    fn shown(
        &self,
        session: &str,
        line: &[u8],
    ) -> Result<Option<Map<String, Value>>> {
        let Ok(Value::Object(mut event)) = serde_json::from_slice(line) else {
            return Ok(None);
        };
        // only the store says who another agent is
        event.remove("peer");
        let kind = event.get("type").and_then(Value::as_str).unwrap_or("");
        // the old broker's own lines: claude has no say in them
        if kind == "broker" || kind.starts_with("shim_") {
            return Ok(None);
        }
        if kind == "user" {
            // only the store knows what the user said, whatever the line claims
            if event.get("origin").is_some_and(|o| o["kind"] == "channel") {
                event.remove("origin");
            }
            let uuid = event.get("uuid").and_then(Value::as_str).unwrap_or("");
            let said: Option<(String, String, Option<String>)> = self
                .db
                .query_row(
                    "SELECT sender, text, source FROM messages LEFT JOIN taken USING (session, uuid)
                     WHERE session = ?1 AND uuid = ?2",
                    (session, uuid),
                    |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
                )
                .optional()?;
            let Some((sender, text, source)) = said else {
                return Ok(Some(event));
            };
            if let Some(from) = sender.strip_prefix("bus:")
                && self.is_peer(session, from)?
            {
                // beside the envelope: a reader that does not know `peer` must not get the bare text
                event.insert("peer".into(), json!({"from": from, "text": text}));
            } else if sender == "user" {
                let device = source.as_deref().and_then(|s| s.split('/').nth(1));
                // the old code ends the message there
                let text = text.replace("</channel>", "</channel >");
                let content = format!(
                    "<channel source=\"user\" device=\"{}\">{text}</channel>",
                    device.unwrap_or_default()
                );
                event.insert(
                    "message".into(),
                    json!({"role": "user", "content": content}),
                );
                event.insert("origin".into(), json!({"kind": "channel"}));
            }
        }
        Ok(Some(event))
    }
}

/// The old code's line for a claude that was started again: it ends a turn that is still open.
/// It also opens one for its note, which would run until the next message: that one ends too.
fn restart(
    out: &mut File,
    run: i64,
) -> Result<()> {
    for line in [
        json!({"type": "shim_restart"}),
        json!({"type": "result", "subtype": "success"}),
    ] {
        if let Value::Object(event) = line {
            write(out, event, run, 0)?;
        }
    }
    Ok(())
}

fn write(
    out: &mut File,
    mut event: Map<String, Value>,
    run: i64,
    place: u64,
) -> Result<()> {
    let now = SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs_f64();
    event.entry("at").or_insert(json!(now));
    event.insert(MARK.to_owned(), json!([run, place]));
    out.write_all(format!("{}\n", Value::Object(event)).as_bytes())?;
    Ok(())
}
