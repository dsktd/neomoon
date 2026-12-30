//! What 1.0 has for a session, brought to it: the user's words and the lines of its role's inbox. It
//! goes when the services that write there have moved.
//!
//! Who speaks is known by the place a message is in, never by its text. Every container of 1.0 can
//! write the inbox, so nothing from there is the user's. The words lie in a folder that only the
//! editor is given.

use std::collections::BTreeMap;
use std::collections::BTreeSet;
use std::fs;
use std::fs::File;
use std::fs::OpenOptions;
use std::io;
use std::io::Read;
use std::io::Write;
use std::os::unix::fs::FileExt;
use std::os::unix::fs::MetadataExt;
use std::os::unix::fs::OpenOptionsExt;
use std::path::Path;
use std::time::Duration;
use std::time::SystemTime;
use std::time::UNIX_EPOCH;

use anyhow::Context;
use anyhow::Result;
use anyhow::ensure;
use rusqlite::OptionalExtension;
use serde_json::Value;

use crate::Store;
use crate::Watch;
use crate::check_name;
use crate::envelope;
use crate::immediate;
use crate::say::insert_content;

/// Seconds the user's words may wait. The editor shows older ones as not sent and offers a retry.
const EXPIRES: u64 = 300;
/// Bytes of one message of the user, and of what is read of an inbox at once.
const LARGEST: u64 = 1024 * 1024;
/// Bytes of one line of an inbox.
const LINE: usize = 4096;

#[derive(Debug)]
pub struct Bus {
    /// Holds `user/<device>/<time in ns>`, a file for each message, and `user-state/<device>/`,
    /// where a mark in `claimed` or `failed` tells the editor what became of it.
    pub words: String,
    /// The role's `inbox.jsonl`.
    pub inbox: String,
    /// The role's folder `stream`, where the screens read what the session does.
    pub stream: String,
    /// The role's file `heartbeat`, by which other roles see that it is looked after.
    pub heartbeat: String,
    /// `busy/<role>.json` of 1.0, by which the phone's widget lists the role.
    pub busy: Option<String>,
}

/// Write the busy file if it says something else. No `pid`: 1.0's reader, which looks for that
/// process in its own container, then does not go by the file.
pub(crate) fn tell_busy(
    file: &Path,
    busy: bool,
) -> Result<()> {
    let state = if busy { "busy" } else { "idle" };
    let said = open_plain(file)
        .ok()
        .and_then(|file| serde_json::from_reader::<_, Value>(file.take(LARGEST)).ok());
    if said.is_some_and(|said| said["state"] == state) {
        return Ok(());
    }
    let folder = file.parent().context("the busy file is in no folder")?;
    fs::create_dir_all(folder)?;
    let new = file.with_extension("neomoon");
    // others can write there: a new file and a rename follow no link
    match fs::remove_file(&new) {
        Err(e) if e.kind() != io::ErrorKind::NotFound => return Err(e.into()),
        _ => {}
    }
    let since = SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs();
    let line = serde_json::json!({"state": state, "since": since});
    writeln!(File::create_new(&new)?, "{line}")?;
    fs::rename(&new, file).with_context(|| file.display().to_string())
}

/// Open a file that others can replace: no link, and no pipe that would hold up the caller.
fn open_plain(path: &Path) -> io::Result<File> {
    let file = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(path)?;
    if !file.metadata()?.is_file() {
        return Err(io::Error::other("not a file"));
    }
    Ok(file)
}

/// The message in a file, unless it is empty, too long or no text. Of dictated words, which come as
/// `{"meta":{..},"text":..}`, the words alone.
fn words(path: &Path) -> io::Result<Option<String>> {
    let mut bytes = Vec::new();
    open_plain(path)?
        .take(LARGEST + 1)
        .read_to_end(&mut bytes)?;
    if bytes.len() as u64 > LARGEST {
        return Ok(None);
    }
    let mut text = String::from_utf8(bytes).ok();
    if let Some(raw) = text.as_deref().filter(|t| t.starts_with("{\"meta\":"))
        && let Ok(Value::Object(mut envelope)) = serde_json::from_str(raw)
        && let Some(Value::String(words)) = envelope.remove("text")
    {
        text = Some(words);
    }
    Ok(text.filter(|t| !t.trim().is_empty()))
}

/// An inbox line's id, sender and text. The sender is only what the line claims, so it is marked.
fn inbox_line(line: &[u8]) -> Option<(String, String, String)> {
    if line.len() > LINE {
        return None;
    }
    let line: Value = serde_json::from_slice(line).ok()?;
    let field = |key: &str| line[key].as_str().filter(|s| !s.is_empty());
    let sender = match field("from").filter(|name| check_name(name).is_ok()) {
        Some(name) => format!("bus:{name}"),
        None => "bus".to_owned(),
    };
    let text = format!("{}: {}", field("alarm")?, field("msg")?);
    Some((field("id")?.to_owned(), sender, text))
}

impl Store {
    /// Say to the session what is new on its bus, and watch for more. Gives the time until words
    /// that claude has not taken up are too old.
    pub fn take_bus(
        &mut self,
        session: &str,
        bus: &Bus,
        watch: &Watch,
    ) -> Result<Option<Duration>> {
        let due = self.take_words(session, Path::new(&bus.words), watch)?;
        self.take_inbox(session, Path::new(&bus.inbox), watch)?;
        Ok(due)
    }

    fn take_words(
        &mut self,
        session: &str,
        folder: &Path,
        watch: &Watch,
    ) -> Result<Option<Duration>> {
        let user = folder.join("user");
        // watched first and read then
        watch
            .add(&user)
            .with_context(|| user.display().to_string())?;
        let mut waiting = BTreeSet::new();
        for device in fs::read_dir(&user)? {
            let device = device?;
            let Some(name) = plain_name(&device, |n| check_name(n).is_ok()) else {
                continue;
            };
            if !device.file_type()?.is_dir() {
                continue;
            }
            watch.add(&device.path())?;
            for file in fs::read_dir(device.path())? {
                let is_time =
                    |n: &str| (10..=20).contains(&n.len()) && n.bytes().all(|b| b.is_ascii_digit());
                if let Some(time) = plain_name(&file?, is_time) {
                    waiting.insert((time, name.clone()));
                }
            }
        }
        let unread = self.unread(session)?;
        let mut due = None;
        for (time, device) in waiting {
            let marks = folder.join("user-state").join(&device);
            if ["claimed", "failed"]
                .iter()
                .any(|kind| marks.join(kind).join(&time).exists())
            {
                continue;
            }
            let source = format!("user/{device}/{time}");
            let written: u64 = time[..10].parse()?;
            let now = SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs();
            // the oldest is the first one here
            let left = (written + EXPIRES + 1)
                .checked_sub(now)
                .map(Duration::from_secs);
            let is_unread = unread.contains_key(&source);
            let failed = if !is_unread && self.is_taken(session, &source)? {
                // only now, as the editor lets the user take back what has no mark
                None
            } else if written + EXPIRES < now {
                Some("expired\n")
            } else if is_unread {
                due = due.or(left);
                continue;
            } else {
                match words(&user.join(&device).join(&time)) {
                    Ok(Some(text)) => {
                        self.take(session, "user", &text, &source)?;
                        due = due.or(left);
                        continue;
                    }
                    Ok(None) => Some("not a text of at most 1 MB\n"),
                    // the user took it back
                    Err(e) if e.kind() == io::ErrorKind::NotFound => continue,
                    Err(e) => return Err(e.into()),
                }
            };
            let kind = marks.join(failed.map_or("claimed", |_| "failed"));
            fs::create_dir_all(&kind)?;
            fs::write(kind.join(&time), failed.unwrap_or_default())?;
        }
        // after the marks: a program killed in between finds here what is still to be withdrawn
        for (source, uuid) in self.unread(session)? {
            let file = folder.join(&source);
            let (Some(box_of), Some(time)) = (file.parent(), file.file_name()) else {
                continue;
            };
            let gone = box_of.is_dir() && !file.try_exists()?;
            let marks = folder.join(source.replacen("user/", "user-state/", 1));
            if gone || marks.with_file_name("failed").join(time).exists() {
                self.withdraw(session, &uuid)?;
            }
        }
        Ok(due)
    }

    /// The user's words that claude has not taken up, each source with its message.
    fn unread(
        &self,
        session: &str,
    ) -> Result<BTreeMap<String, String>> {
        let mut query = self
            .db
            .prepare("SELECT source, uuid FROM unread WHERE session = ?1")?;
        let rows = query.query_map([session], |r| Ok((r.get(0)?, r.get(1)?)))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    fn take_inbox(
        &mut self,
        session: &str,
        path: &Path,
        watch: &Watch,
    ) -> Result<()> {
        let folder = path.parent().context("the inbox is in no folder")?;
        watch
            .add(folder)
            .with_context(|| folder.display().to_string())?;
        let stored: Option<(i64, i64)> = self
            .db
            .query_row(
                "SELECT inode, place FROM inboxes WHERE session = ?1",
                [session],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()?;
        // at the first start: where the reader before this program was
        let known = stored.or_else(|| place_of_reader(folder));
        let file = match open_plain(path) {
            // what comes into a new one is read from its start
            Err(e) if e.kind() == io::ErrorKind::NotFound => {
                return known.map_or_else(|| self.set_place(session, 0, 0), |_| Ok(()));
            }
            file => file.with_context(|| path.display().to_string())?,
        };
        let meta = file.metadata()?;
        let (inode, len) = (meta.ino() as i64, meta.len() as i64);
        let place = match known {
            // what was there before the session was given this bus is not for it
            None => len,
            Some((old, place)) if old == inode && place <= len => place,
            // another file, or a shorter one: the ids keep it from saying a line twice
            Some((old, place)) => {
                if old != inode {
                    self.take_rotated(session, folder, inode, old, place)?;
                }
                0
            }
        };
        let place = self.take_lines(session, &file, place, len)?;
        // `stored` and not `known`: the other reader's place becomes this one's
        if stored != Some((inode, place)) {
            self.set_place(session, inode, place)?;
        }
        Ok(())
    }

    /// Say what was not read of the inbox `old` before it got another name, and of those after it.
    /// `current` is the one that has the name now.
    fn take_rotated(
        &mut self,
        session: &str,
        folder: &Path,
        current: i64,
        old: i64,
        place: i64,
    ) -> Result<()> {
        let mut files = Vec::new();
        for entry in fs::read_dir(folder)? {
            let is_inbox = |n: &str| n.starts_with("inbox.") && n.ends_with(".jsonl");
            let entry = entry?;
            if plain_name(&entry, is_inbox).is_none() {
                continue;
            }
            // a link, or gone by now
            let Ok(file) = open_plain(&entry.path()) else {
                continue;
            };
            let meta = file.metadata()?;
            if meta.ino() as i64 != current {
                files.push((meta.modified()?, meta.ino() as i64, meta.len() as i64, file));
            }
        }
        files.sort_by_key(|(written, ..)| *written);
        let unread = files.iter().position(|(_, inode, ..)| *inode == old);
        for (_, inode, len, file) in files.drain(unread.unwrap_or(files.len())..) {
            let from = if inode == old { place } else { 0 };
            self.take_lines(session, &file, from, len)?;
        }
        Ok(())
    }

    /// Say the whole lines of an inbox from `place` on; returns how far that was.
    fn take_lines(
        &mut self,
        session: &str,
        file: &File,
        mut place: i64,
        len: i64,
    ) -> Result<i64> {
        while place < len {
            let mut bytes = vec![0; (len - place).min(LARGEST as i64) as usize];
            file.read_exact_at(&mut bytes, place as u64)?;
            let whole = bytes.iter().rposition(|&b| b == b'\n').map(|i| i + 1);
            // a half line waits, but not one that no message can be
            let read = match whole {
                Some(n) => n,
                None if bytes.len() as u64 == LARGEST => bytes.len(),
                None => break,
            };
            for line in bytes[..read].split(|&b| b == b'\n') {
                if let Some((id, sender, text)) = inbox_line(line) {
                    self.take(session, &sender, &text, &format!("inbox/{id}"))?;
                }
            }
            place += read as i64;
        }
        Ok(place)
    }

    fn set_place(
        &self,
        session: &str,
        inode: i64,
        place: i64,
    ) -> Result<()> {
        self.db.execute(
            "INSERT OR REPLACE INTO inboxes (session, inode, place) VALUES (?1, ?2, ?3)",
            (session, inode, place),
        )?;
        Ok(())
    }

    fn is_taken(
        &self,
        session: &str,
        source: &str,
    ) -> Result<bool> {
        Ok(self.db.query_row(
            "SELECT EXISTS (SELECT 1 FROM taken WHERE session = ?1 AND source = ?2)",
            (session, source),
            |r| r.get(0),
        )?)
    }

    /// Say what lies at `source`, once: the message and its source are stored together.
    fn take(
        &mut self,
        session: &str,
        sender: &str,
        text: &str,
        source: &str,
    ) -> Result<()> {
        check_name(sender)?;
        ensure!(
            sender != "user" || source.starts_with("user/"),
            "{source} is not the user's"
        );
        if self.is_taken(session, source)? {
            return Ok(());
        }
        // an older message first, so that this one's place is behind it
        self.flush(session)?;
        {
            let (run, input, _held) = self.lock_input(session)?;
            let len = input.metadata()?.len() as i64;
            let tx = immediate(&self.db)?;
            // the folder the user's words lay in, a checked name
            let device = source
                .strip_prefix("user/")
                .and_then(|s| s.split('/').next());
            let content = envelope(sender, device, text);
            let uuid = insert_content(&tx, session, run, sender, text, &content, Some(len))?;
            tx.execute(
                "INSERT INTO taken (session, source, uuid) VALUES (?1, ?2, ?3)",
                (session, source, &uuid),
            )?;
            if device.is_some() {
                tx.execute(
                    "INSERT INTO unread (session, source, uuid) VALUES (?1, ?2, ?3)",
                    (session, source, &uuid),
                )?;
            }
            tx.commit()?;
        }
        self.flush(session)
    }
}

/// Inode and place that 1.0's reader of this inbox stored last. Its file has the reader's name,
/// which differs from role to role: the newest one.
fn place_of_reader(folder: &Path) -> Option<(i64, i64)> {
    let cursors = fs::read_dir(folder.join("cursors")).ok()?;
    let places = cursors.filter_map(|entry| {
        let file = open_plain(&entry.ok()?.path()).ok()?;
        let written = file.metadata().ok()?.modified().ok()?;
        let cursor: Value = serde_json::from_reader(file.take(LARGEST)).ok()?;
        Some((written, (cursor["ino"].as_i64()?, cursor["off"].as_i64()?)))
    });
    places
        .max_by_key(|(written, _)| *written)
        .map(|(_, place)| place)
}

/// The entry's name, if it is one that `is` takes.
fn plain_name(
    entry: &fs::DirEntry,
    is: impl Fn(&str) -> bool,
) -> Option<String> {
    entry.file_name().into_string().ok().filter(|n| is(n))
}
