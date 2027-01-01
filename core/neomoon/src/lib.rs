//! Neomoon 2.0, first piece: what is said to a session and what its journal says back.
//!
//! A state directory holds `store.sqlite` and, per session, `sessions/<id>/<run>.input` and
//! `<run>.journal`. A run is one start of claude: it reads its input file (only ever appended to)
//! and appends its stream-json output to its journal. Both are plain files, so a crash of this
//! program costs nothing that the store and the files' lengths cannot say. claude runs in a
//! sandbox made from its role's spec.
//!
//! `neomoon serve` is the long-lived program: it follows all sessions, starts the wanted ones that
//! have no run and answers on a socket whether it can do its work. It keeps nothing in memory that
//! matters and that the store, the files and systemd do not say,
//! so another version can take its place at any time; claude is not its child.
//!
//! `neomoon-starter` changes rarely. It holds that socket, so that a call made during a swap waits
//! for the next version, and runs the newest generation: an entry `<number>` of a directory that
//! holds `bin/neomoon`. A number must be renamed or linked into place, complete. One that replaces
//! a running one must pass `check` first. It is asked for its health for ten minutes after a
//! start. One that fails is marked bad only by comparison, when another one then answers well;
//! when none does, the fault is the host's and they are tried again. `verdicts.json` in that
//! directory keeps who is bad and who proved good.
//!
//! What a later version must keep to: the store's schema and the input format only get additions,
//! as an old starter still writes both, and `check` of a new version opens the real store before
//! that version is accepted. A number is taken back only by a higher one; removing it does not
//! roll back. The starter's messages are `from="starter"` and those of `serve` about another
//! session `from="keeper"`, which the session prompt does not explain, so a session takes them as
//! information and no one's order.

mod bus;
mod compact;
mod control;
mod follow;
mod grant;
mod keep;
mod place;
mod rest;
mod sandbox;
mod say;
mod server;
mod show;
mod start;
pub mod sys;
mod tell;
mod trouble;
mod usage;
mod watch;

use std::fs;
use std::fs::OpenOptions;
use std::path::Path;
use std::path::PathBuf;
use std::time::Duration;
use std::time::SystemTime;
use std::time::UNIX_EPOCH;

use anyhow::Context;
use anyhow::Result;
use anyhow::ensure;
use rusqlite::Connection;
use rusqlite::OptionalExtension;
use rusqlite::Transaction;
use rusqlite::TransactionBehavior;

pub use bus::Bus;
pub use control::Pipes;
pub use follow::CUT;
pub use follow::Followed;
pub use grant::Grant;
pub use sandbox::Mode;
pub use sandbox::Spec;
pub use say::NEOMOON;
pub use say::envelope;
pub use server::checks;
pub use server::serve;
pub use start::host_config;
pub use start::host_device;
pub use tell::mention;
pub use tell::tell;
pub use watch::Watch;

const SCHEMA: &str = "
CREATE TABLE IF NOT EXISTS sessions (
    id TEXT PRIMARY KEY,
    role TEXT NOT NULL,
    state TEXT NOT NULL            -- idle | running (a turn without a result)
);
CREATE TABLE IF NOT EXISTS runs (
    session TEXT NOT NULL,
    n INTEGER NOT NULL,
    journal_read INTEGER NOT NULL, -- bytes of the journal that are in this store
    resume TEXT,                   -- the claude session id this run was started to go on with
    claude TEXT,                   -- the one its journal's init line named
    PRIMARY KEY (session, n)
);
CREATE TABLE IF NOT EXISTS messages (
    id INTEGER PRIMARY KEY,        -- the order of writing
    session TEXT NOT NULL,
    uuid TEXT NOT NULL UNIQUE,
    sender TEXT NOT NULL,
    text TEXT NOT NULL,
    line TEXT NOT NULL,            -- the exact bytes for the input file
    state TEXT NOT NULL,           -- stored | written | confirmed (or taken back)
    run INTEGER NOT NULL,
    input_len INTEGER              -- the input file's length before the line; NULL: not begun
);
CREATE TABLE IF NOT EXISTS wanted (
    session TEXT PRIMARY KEY,      -- shall run: `serve` starts it when it has no run
    spec TEXT NOT NULL             -- its role's spec, a file
);
CREATE TABLE IF NOT EXISTS nearly_full ( -- was told that its context is, until the next compaction
    session TEXT PRIMARY KEY
);
CREATE TABLE IF NOT EXISTS live (      -- what its claude holds
    session TEXT PRIMARY KEY,
    tokens INTEGER NOT NULL,       -- read for the last answer
    tasks INTEGER NOT NULL         -- running in the background
);
CREATE TABLE IF NOT EXISTS jobs (      -- ran in the background: a new run is told of them
    session TEXT NOT NULL,
    id TEXT NOT NULL,
    kind TEXT NOT NULL,            -- local_bash | local_agent
    what TEXT NOT NULL,            -- claude's description of it
    listed INTEGER NOT NULL,       -- 0: off claude's list, and no turn has ended since
    PRIMARY KEY (session, id)
);
CREATE TABLE IF NOT EXISTS agents (    -- at work, also nested and in the foreground
    key INTEGER PRIMARY KEY AUTOINCREMENT, -- names its place in Pueue, so none is used twice
    session TEXT NOT NULL,
    call TEXT NOT NULL,            -- of the tool, the same each time it is woken
    run TEXT NOT NULL,             -- claude's run_id, new each time
    kind TEXT NOT NULL,            -- a plain word
    what TEXT NOT NULL,            -- claude's description of it: for no shell
    UNIQUE (session, call, run)
);
CREATE TABLE IF NOT EXISTS resting (   -- ended as it was idle: starts when something is said
    session TEXT PRIMARY KEY
);
CREATE TABLE IF NOT EXISTS troubles ( -- its last turn ended as the API did not answer
    session TEXT PRIMARY KEY,
    lost INTEGER NOT NULL,         -- 1: no connection, 0: it did not serve
    ended INTEGER NOT NULL,        -- when, in seconds since 1970
    sends INTEGER NOT NULL         -- how often the session was sent on since
);
CREATE TABLE IF NOT EXISTS taken ( -- what was brought from 1.0's bus
    session TEXT NOT NULL,
    source TEXT NOT NULL,          -- user/<device>/<time> or inbox/<id>
    uuid TEXT NOT NULL,            -- the message it became
    PRIMARY KEY (session, source)
);
CREATE TABLE IF NOT EXISTS unread (    -- the user's words that claude has not taken up: they can be taken back
    session TEXT NOT NULL,
    source TEXT NOT NULL,          -- as in taken
    uuid TEXT NOT NULL,
    PRIMARY KEY (session, source)
);
CREATE TABLE IF NOT EXISTS started (   -- the newest run whose claude was really started
    session TEXT PRIMARY KEY,
    run INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS usage (     -- limits a journal named that are not written to the role's home
    session TEXT NOT NULL,
    sample TEXT NOT NULL           -- the line
);
CREATE TABLE IF NOT EXISTS grants (    -- what the user gave a role beside its spec (`neom mount add`)
    role TEXT NOT NULL,
    path TEXT NOT NULL,
    rw INTEGER NOT NULL,
    until INTEGER,                 -- seconds since 1970; NULL: until it is taken back
    PRIMARY KEY (role, path)
);
CREATE TABLE IF NOT EXISTS given (     -- those of them that the newest run was started with
    session TEXT NOT NULL,
    path TEXT NOT NULL,
    rw INTEGER NOT NULL,
    until INTEGER,
    PRIMARY KEY (session, path)
);
CREATE TABLE IF NOT EXISTS inboxes (
    session TEXT PRIMARY KEY,
    inode INTEGER NOT NULL,        -- of the file that was read
    place INTEGER NOT NULL         -- how far
);
";

/// In a session's folder: gets a line each time a unit of it has ended.
const ENDED: &str = "ended";

#[derive(Debug, Clone, PartialEq)]
pub struct Session {
    pub id: String,
    pub role: String,
    pub state: String,
    pub run: i64,
    pub journal_read: i64,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Message {
    pub uuid: String,
    pub sender: String,
    pub text: String,
    pub line: String,
    pub state: String,
    pub run: i64,
    pub input_len: Option<i64>,
}

pub struct Store {
    db: Connection,
    dir: PathBuf,
}

impl Store {
    pub fn open(dir: &Path) -> Result<Store> {
        fs::create_dir_all(dir).with_context(|| format!("create {}", dir.display()))?;
        let db = Connection::open(dir.join("store.sqlite"))?;
        db.busy_timeout(Duration::from_secs(10))?;
        db.pragma_update_and_check(None, "journal_mode", "WAL", |_| Ok(()))?;
        db.pragma_update(None, "synchronous", "FULL")?;
        db.execute_batch(SCHEMA)?;
        Ok(Store {
            db,
            dir: dir.to_owned(),
        })
    }

    /// Make the session and its first run; nothing changes if it is there.
    pub fn add_session(
        &mut self,
        id: &str,
        role: &str,
    ) -> Result<()> {
        check_name(id)?;
        let tx = immediate(&self.db)?;
        tx.execute(
            "INSERT OR IGNORE INTO sessions VALUES (?1, ?2, 'idle')",
            (id, role),
        )?;
        tx.execute(
            "INSERT OR IGNORE INTO runs (session, n, journal_read) VALUES (?1, 1, 0)",
            [id],
        )?;
        tx.commit()?;
        self.touch(id, self.run(id)?)
    }

    /// The number of the session's newest run.
    pub fn run(
        &self,
        session: &str,
    ) -> Result<i64> {
        run_of(&self.db, session)
    }

    /// The claude session id that the newest run goes on with.
    pub fn resume_id(
        &self,
        session: &str,
    ) -> Result<Option<String>> {
        Ok(self.db.query_row(
            "SELECT resume FROM runs WHERE session = ?1 ORDER BY n DESC LIMIT 1",
            [session],
            |r| r.get(0),
        )?)
    }

    pub fn session_dir(
        &self,
        session: &str,
    ) -> PathBuf {
        self.dir.join("sessions").join(session)
    }

    pub fn input_path(
        &self,
        session: &str,
        run: i64,
    ) -> PathBuf {
        self.session_dir(session).join(format!("{run}.input"))
    }

    pub fn journal_path(
        &self,
        session: &str,
        run: i64,
    ) -> PathBuf {
        self.session_dir(session).join(format!("{run}.journal"))
    }

    pub fn sessions(&self) -> Result<Vec<Session>> {
        let mut query = self.db.prepare(
            "SELECT s.id, s.role, s.state, r.n, r.journal_read FROM sessions s JOIN runs r ON r.session = s.id
             WHERE r.n = (SELECT max(n) FROM runs WHERE session = s.id) ORDER BY s.id",
        )?;
        let rows = query.query_map([], |r| {
            Ok(Session {
                id: r.get(0)?,
                role: r.get(1)?,
                state: r.get(2)?,
                run: r.get(3)?,
                journal_read: r.get(4)?,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Whether a turn is open.
    pub(crate) fn in_turn(
        &self,
        session: &str,
    ) -> Result<bool> {
        Ok(self.db.query_row(
            "SELECT EXISTS (SELECT 1 FROM sessions WHERE id = ?1 AND state = 'running')",
            [session],
            |r| r.get(0),
        )?)
    }

    /// The session's messages in the order of writing.
    pub fn messages(
        &self,
        session: &str,
    ) -> Result<Vec<Message>> {
        let mut query = self
            .db
            .prepare("SELECT uuid, sender, text, line, state, run, input_len FROM messages WHERE session = ?1 ORDER BY id")?;
        let rows = query.query_map([session], |r| {
            Ok(Message {
                uuid: r.get(0)?,
                sender: r.get(1)?,
                text: r.get(2)?,
                line: r.get(3)?,
                state: r.get(4)?,
                run: r.get(5)?,
                input_len: r.get(6)?,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Make a run's two files, so that a watcher of the directory hears of a new run.
    fn touch(
        &self,
        session: &str,
        run: i64,
    ) -> Result<()> {
        fs::create_dir_all(self.session_dir(session))?;
        for path in [
            self.input_path(session, run),
            self.journal_path(session, run),
        ] {
            OpenOptions::new().append(true).create(true).open(&path)?;
        }
        Ok(())
    }
}

/// Seconds since 1970.
fn now() -> Result<i64> {
    Ok(SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs() as i64)
}

/// A transaction that takes SQLite's write lock at once, so what it reads stays true until commit.
fn immediate(db: &Connection) -> Result<Transaction<'_>> {
    Ok(Transaction::new_unchecked(
        db,
        TransactionBehavior::Immediate,
    )?)
}

fn run_of(
    db: &Connection,
    session: &str,
) -> Result<i64> {
    db.query_row(
        "SELECT max(n) FROM runs WHERE session = ?1",
        [session],
        |r| r.get::<_, Option<i64>>(0),
    )
    .optional()?
    .flatten()
    .with_context(|| format!("no session {session:?}"))
}

/// Session ids are path components and senders go into the envelope: a small set of characters.
fn check_name(name: &str) -> Result<()> {
    let ok = |c: char| c.is_ascii_alphanumeric() || "-_.@:".contains(c);
    ensure!(
        !name.is_empty() && !name.starts_with('.') && name.chars().all(ok),
        "not a name: {name:?}"
    );
    Ok(())
}
