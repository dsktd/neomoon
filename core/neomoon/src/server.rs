//! The long-lived program: follows every session of the store, keeps the wanted ones running and answers on its socket. And the
//! checks that say whether it can do its work.

use std::collections::BTreeMap;
use std::env;
use std::fs;
use std::fs::OpenOptions;
use std::io::Read;
use std::io::Write;
use std::os::fd::AsRawFd;
use std::os::unix::net::UnixStream;
use std::path::Path;
use std::sync::atomic::AtomicUsize;
use std::sync::atomic::Ordering;
use std::thread;
use std::time::Duration;
use std::time::Instant;

use anyhow::Result;
use anyhow::ensure;
use serde_json::Map;
use serde_json::Value;
use serde_json::json;

use crate::NEOMOON;
use crate::Pipes;
use crate::Store;
use crate::Watch;
use crate::immediate;
use crate::keep::Keeper;
use crate::rest;
use crate::sys;
use crate::trouble::Recovery;

/// Each check by its name. None of them calls a model or touches a session of the store.
pub fn checks(dir: &Path) -> [(&'static str, Result<()>); 2] {
    [("store", store_check(dir)), ("message", message_check())]
}

/// The store can be read and written.
fn store_check(dir: &Path) -> Result<()> {
    let store = Store::open(dir)?;
    let tx = immediate(&store.db)?;
    tx.query_row("SELECT count(*) FROM sessions", [], |r| r.get::<_, i64>(0))?;
    // writes the header page, so the commit reaches the disk
    tx.execute_batch("PRAGMA user_version = 1")?;
    tx.commit()?;
    Ok(())
}

/// A message makes the whole way, in a state directory of its own.
fn message_check() -> Result<()> {
    static N: AtomicUsize = AtomicUsize::new(0);
    let n = N.fetch_add(1, Ordering::Relaxed);
    let dir = env::temp_dir().join(format!("neomoon-probe-{}-{n}", std::process::id()));
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir(&dir)?;
    let result = probe(&dir);
    let _ = fs::remove_dir_all(&dir);
    result
}

/// Said, in the input file, named by a journal line written here, confirmed.
fn probe(dir: &Path) -> Result<()> {
    const S: &str = "probe";
    let mut store = Store::open(dir)?;
    store.add_session(S, S)?;
    let uuid = store.say(S, NEOMOON, S)?;
    let input = fs::read_to_string(store.input_path(S, 1))?;
    let line: Value = serde_json::from_str(&input)?;
    ensure!(line["uuid"] == uuid.as_str(), "not in the input file");
    let replay = json!({"type": "user", "isReplay": true, "uuid": uuid});
    OpenOptions::new()
        .append(true)
        .open(store.journal_path(S, 1))?
        .write_all(format!("{replay}\n").as_bytes())?;
    ensure!(store.follow(S)?.confirmed == [uuid], "not confirmed");
    Ok(())
}

fn health(dir: &Path) -> Value {
    let mut all = true;
    let mut list = Map::new();
    for (name, result) in checks(dir) {
        all &= result.is_ok();
        let reason = result.err().map(|e| format!("{e:#}"));
        list.insert(
            name.to_owned(),
            json!({"ok": reason.is_none(), "reason": reason}),
        );
    }
    let generation = env::var("NEOMOON_GENERATION").ok();
    json!({"generation": generation, "ok": all, "checks": list})
}

/// The sessions whose last flush or follow failed: how often in a row, and why.
type Failing = BTreeMap<String, (u32, String)>;

/// The check that only `serve` has: it names the sessions that keep failing.
fn sessions_health(failing: &Failing) -> Value {
    let kept: Vec<(&String, &String)> = failing
        .iter()
        .filter(|(_, (times, _))| *times > 1)
        .map(|(id, (_, why))| (id, why))
        .collect();
    let failed: Vec<&String> = kept.iter().map(|(id, _)| *id).collect();
    let reason: Vec<String> = kept
        .iter()
        .map(|(id, why)| format!("{id}: {why}"))
        .collect();
    let reason = (!reason.is_empty()).then(|| reason.join("; "));
    json!({"ok": failed.is_empty(), "reason": reason, "failed": failed})
}

/// The question, all of it within 2 s: whoever says nothing, or a byte now and then, must not
/// hold up the sessions.
fn question(mut stream: &UnixStream) -> Result<Value> {
    let until = Instant::now() + Duration::from_secs(2);
    let mut line = Vec::new();
    let mut buffer = [0u8; 256];
    while !line.contains(&b'\n') && line.len() < 4096 {
        let left = until.saturating_duration_since(Instant::now());
        ensure!(!left.is_zero(), "no whole question in time");
        stream.set_read_timeout(Some(left))?;
        let n = stream.read(&mut buffer)?;
        if n == 0 {
            break;
        }
        line.extend_from_slice(&buffer[..n]);
    }
    let line = line.split(|&b| b == b'\n').next().unwrap_or_default();
    Ok(serde_json::from_slice(line)?)
}

/// One question, one answer.
fn answer(
    dir: &Path,
    failing: &Failing,
    keeper: &Keeper,
    mut stream: UnixStream,
) -> Result<()> {
    let question = question(&stream)?;
    stream.set_write_timeout(Some(Duration::from_secs(2)))?;
    let reply = if question["ask"] == "health" {
        let mut reply = health(dir);
        let sessions = sessions_health(failing);
        reply["ok"] = json!(reply["ok"] == true && sessions["ok"] == true);
        reply["checks"]["sessions"] = sessions;
        reply["wanted"] = keeper.report();
        reply
    } else {
        json!({"error": "unknown question"})
    };
    stream.write_all(format!("{reply}\n").as_bytes())?;
    Ok(())
}

/// When a session that failed is tried again, if nothing wakes this program before.
const AGAIN: Duration = Duration::from_secs(5);

/// Do for every session what its files ask for. One that fails does not stop the others. Gives the
/// time until the next look is due, if one is.
fn catch_up(
    store: &mut Store,
    watch: &Watch,
    pipes: &mut Pipes,
    failing: &mut Failing,
    keeper: &Keeper,
) -> Result<Option<Duration>> {
    let mut due = Vec::new();
    let wanted = store.wanted()?;
    pipes.keep(|id| wanted.contains_key(id));
    for session in store.sessions()? {
        let id = &session.id;
        // a spec that cannot be read is told of by the keeper
        let spec = wanted.get(id).and_then(|file| store.load_spec(file).ok());
        let rests = spec.as_ref().is_some_and(|spec| spec.rest);
        let bus = spec.and_then(|spec| spec.bus);
        // whatever fails below: a pipe that is not read would wake this program without end
        let asked = match &bus {
            Some(bus) => pipes.take(store, id, Path::new(&bus.stream)),
            None => {
                pipes.keep(|other| other != id);
                Ok(())
            }
        };
        // watched first and read then
        let done = watch.add(&store.session_dir(id)).and_then(|()| {
            let len = fs::metadata(store.journal_path(id, session.run))?.len();
            // a shorter one is damage, which `follow` says
            if len != session.journal_read as u64 {
                store.follow(id)?;
            }
            // what the journal gave cause to say, and what a killed `say` left
            store.flush(id)?;
            if let Some(bus) = &bus {
                // first what claude did, whatever becomes of what is said to it
                store.show(id, Path::new(&bus.stream))?;
                store.take_bus(id, bus, watch)?;
                if !keeper.is_failing(id) {
                    due.push(rest::beat(Path::new(&bus.heartbeat))?);
                }
            }
            if rests {
                due.extend(store.rest(id)?);
            }
            Ok(())
        });
        match done.and(asked) {
            Ok(()) => {
                failing.remove(id);
            }
            Err(e) => {
                due.push(AGAIN);
                let (times, why) = failing.entry(id.clone()).or_default();
                *times += 1;
                *why = format!("{e:#}");
                if *times == 1 {
                    eprintln!("{id}: {why}");
                }
            }
        }
    }
    Ok(due.into_iter().min())
}

/// Run until SIGTERM or SIGINT.
pub fn serve(dir: &Path) -> Result<()> {
    let signals = sys::signals(&[libc::SIGTERM, libc::SIGINT])?;
    let listener = sys::listener(dir)?;
    let mut store = Store::open(dir)?;
    let sessions = dir.join("sessions");
    fs::create_dir_all(&sessions)?;
    // a new session is a new folder here
    let mut watch = Watch::new(&sessions)?;
    let mut failing = Failing::new();
    let mut keeper = Keeper::default();
    let mut recovery = Recovery::default();
    let mut pipes = Pipes::default();
    let mut asked = false;
    loop {
        // at each wake: a question tries every session again, so what it is told is fresh
        let caught = catch_up(&mut store, &watch, &mut pipes, &mut failing, &keeper);
        let due = caught.unwrap_or_else(|e| {
            eprintln!("{e:#}");
            None
        });
        if let Err(e) = keeper.look(&mut store) {
            eprintln!("{e:#}");
        }
        if let Err(e) = recovery.look(&mut store) {
            eprintln!("{e:#}");
        }
        if asked {
            let answered = listener
                .accept()
                .map_err(Into::into)
                .and_then(|(stream, _)| answer(dir, &failing, &keeper, stream));
            if let Err(e) = answered {
                eprintln!("a question: {e:#}");
            }
        }
        let mut fds = vec![signals.as_raw_fd(), watch.as_raw_fd(), listener.as_raw_fd()];
        fds.extend(pipes.fds());
        let ready = sys::poll(
            &fds,
            [due, keeper.due(), recovery.due()]
                .into_iter()
                .flatten()
                .min(),
        )?;
        if ready[0] && !sys::taken(&signals).is_empty() {
            return Ok(());
        }
        if ready[1] || ready[3..].contains(&true) {
            // claude writes a reply in many small pieces: some at a time, not a commit for each
            thread::sleep(Duration::from_millis(100));
        }
        if ready[1] {
            watch.wait()?;
        }
        asked = ready[2];
    }
}
