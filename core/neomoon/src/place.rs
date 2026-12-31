//! The agents at work, each with a place in Pueue's group `agents`. The journals say who is at work; a
//! place is a task that runs `neomoon place run <key>`, which only waits until its agent is over. One rule
//! makes the places from the table: an agent without one gets one at once, and one without its agent ends.

use std::env;
use std::io;
use std::io::Read;
use std::os::fd::AsRawFd;
use std::path::Path;
use std::process::Child;
use std::process::Command;
use std::process::Stdio;
use std::sync::mpsc;
use std::sync::mpsc::Receiver;
use std::sync::mpsc::RecvTimeoutError;
use std::sync::mpsc::Sender;
use std::thread;
use std::time::Duration;
use std::time::Instant;

use anyhow::Context;
use anyhow::Result;
use anyhow::ensure;
use rusqlite::Connection;
use serde_json::Value;

use crate::Store;
use crate::Watch;
use crate::sys;

const GROUP: &str = "agents";
/// So long one call of Pueue may take.
const PATIENCE: Duration = Duration::from_secs(10);
/// While an agent is at work or Pueue does not answer: a daemon that restarts has lost the places.
const AGAIN: Duration = Duration::from_secs(30);
/// Of more agents than this the oldest have a place: a role can write what it likes into its journal.
const MOST: usize = 100;
const DESCRIPTION: usize = 200;

/// An agent has begun, was woken or is over. An agent that is woken keeps its call and gets a new run.
pub(crate) fn heard(
    db: &Connection,
    session: &str,
    event: &Value,
) -> Result<()> {
    let Some(call) = event["tool_use_id"].as_str().or(event["task_id"].as_str()) else {
        return Ok(());
    };
    let run = event["run_id"].as_str();
    match (event["subtype"].as_str(), event["status"].as_str()) {
        (Some("task_started"), _) if event["task_type"] == "local_agent" => {
            let what = event["description"].as_str().unwrap_or_default();
            let what: String = what.chars().take(DESCRIPTION).collect();
            db.execute(
                "INSERT OR IGNORE INTO agents (session, call, run, kind, what) VALUES (?1, ?2, ?3, ?4, ?5)",
                (session, call, run.unwrap_or_default(), kind(event), what),
            )?;
        }
        (Some("task_notification"), Some("completed" | "failed" | "stopped")) => {
            db.execute(
                "DELETE FROM agents WHERE session = ?1 AND call = ?2 AND run = ifnull(?3, run)",
                (session, call, run),
            )?;
        }
        _ => {}
    }
    Ok(())
}

/// The last word of the agent's type, for the label; `agent` when it is not a plain one.
fn kind(event: &Value) -> &str {
    let plain = |c: char| c.is_ascii_alphanumeric() || c == '-' || c == '_';
    event["subagent_type"]
        .as_str()
        .and_then(|kind| kind.rsplit(':').next())
        .filter(|kind| (1..=30).contains(&kind.len()) && kind.chars().all(plain))
        .unwrap_or("agent")
}

/// No claude of the session is left, so none of its agents.
pub(crate) fn all_over(
    db: &Connection,
    session: &str,
) -> Result<()> {
    db.execute("DELETE FROM agents WHERE session = ?1", [session])?;
    Ok(())
}

impl Store {
    /// The session's run has ended.
    pub(crate) fn run_over(
        &mut self,
        session: &str,
    ) -> Result<()> {
        // an agent in a line that is read later would stay
        if let Err(e) = self.follow(session) {
            eprintln!("{session}: {e:#}");
        }
        all_over(&self.db, session)
    }

    /// The key of each agent at work and the label of its place.
    fn at_work(&self) -> Result<Vec<(i64, String)>> {
        let mut query = self
            .db
            .prepare("SELECT key, session, kind FROM agents ORDER BY key LIMIT ?1")?;
        let rows = query.query_map([MOST as i64], |r| {
            let (key, session, kind): (i64, String, String) = (r.get(0)?, r.get(1)?, r.get(2)?);
            Ok((key, format!("{session}-{kind}-{key}")))
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// What Pueue runs for the agent `key`: return when it is over.
    pub fn place(
        &self,
        key: i64,
    ) -> Result<()> {
        // watched first and read then
        let mut watch = Watch::new(&self.dir)?;
        while self.db.query_row(
            "SELECT EXISTS (SELECT 1 FROM agents WHERE key = ?1)",
            [key],
            |r| r.get(0),
        )? {
            watch.wait()?;
            // the store is written many times a second while a session works
            thread::sleep(Duration::from_millis(200));
        }
        Ok(())
    }
}

/// Has the places follow the table. Pueue is only spoken to in a thread, as it may not answer.
pub(crate) struct Places {
    wake: Sender<()>,
    told: Option<Vec<(i64, String)>>,
}

impl Places {
    pub(crate) fn new(dir: &Path) -> Result<Places> {
        let (wake, woken) = mpsc::channel();
        let store = Store::open(dir)?;
        thread::spawn(move || keep(&store, &woken));
        Ok(Places { wake, told: None })
    }

    /// Wake the thread when the table has changed, and the first time.
    pub(crate) fn look(
        &mut self,
        store: &Store,
    ) -> Result<()> {
        let agents = Some(store.at_work()?);
        if self.told != agents {
            self.wake.send(())?;
            self.told = agents;
        }
        Ok(())
    }
}

fn keep(
    store: &Store,
    woken: &Receiver<()>,
) {
    let mut silent = false;
    let mut next = woken.recv().map_err(RecvTimeoutError::from);
    while next != Err(RecvTimeoutError::Disconnected) {
        // one look for all that has changed by now
        while woken.try_recv().is_ok() {}
        let result = repair(store);
        // a host without Pueue
        let none = |e: &anyhow::Error| {
            e.downcast_ref::<io::Error>()
                .is_some_and(|e| e.kind() == io::ErrorKind::NotFound)
        };
        match &result {
            Err(e) if none(e) => {}
            Err(e) if !silent => {
                eprintln!("the queue does not answer, agents are not counted there: {e:#}");
                silent = true;
            }
            Ok(_) if silent => {
                eprintln!("the queue answers again");
                silent = false;
            }
            _ => {}
        }
        next = if silent || result.is_ok_and(|agents| agents > 0) {
            woken.recv_timeout(AGAIN)
        } else {
            woken.recv().map_err(RecvTimeoutError::from)
        };
    }
}

/// Give each agent at work that has no place one, at once. A place whose agent is over ends by itself.
/// Says how many are at work.
fn repair(store: &Store) -> Result<usize> {
    let agents = store.at_work()?;
    pueue(&["clean", "--group", GROUP])?;
    let status: Value = serde_json::from_str(&pueue(&["status", "--json"])?)?;
    let tasks = status["tasks"].as_object().context("no list of tasks")?;
    let placed: Vec<&str> = tasks
        .values()
        .filter(|task| task["group"] == GROUP && task["status"].get("Done").is_none())
        .filter_map(|task| task["label"].as_str())
        .collect();
    for (key, label) in &agents {
        if !placed.contains(&label.as_str()) {
            let program = quoted(&env::current_exe()?)?;
            let dir = quoted(&store.real_dir()?)?;
            let label = format!("--label={label}");
            let place = format!("{program} place run {dir} {key}");
            pueue(&["add", "--immediate", "--group", GROUP, &label, "--", &place])?;
        }
    }
    Ok(agents.len())
}

/// For the shell that runs a task.
fn quoted(path: &Path) -> Result<String> {
    let path = path.to_str().context("a path is not UTF-8")?;
    Ok(format!("'{}'", path.replace('\'', r"'\''")))
}

fn pueue(args: &[&str]) -> Result<String> {
    // Pueue keeps the environment of who adds a task, and shows it
    let env = ["PATH", "HOME"].map(|key| (key, env::var_os(key).unwrap_or_default()));
    let mut child = Command::new("neomoon-pueue")
        .args(args)
        .env_clear()
        .envs(env)
        .current_dir("/")
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()?;
    let said = hear(&mut child);
    if said.is_err() {
        child.kill()?;
    }
    let status = child.wait()?;
    let said = said?;
    ensure!(status.success(), "pueue {}: {status}", args[0]);
    Ok(said)
}

/// All that it prints, if it ends in time.
fn hear(child: &mut Child) -> Result<String> {
    let mut out = child.stdout.take().context("no pipe")?;
    let until = Instant::now() + PATIENCE;
    let mut said = Vec::new();
    let mut buffer = [0; 4096];
    loop {
        let left = until.saturating_duration_since(Instant::now());
        ensure!(
            sys::poll(&[out.as_raw_fd()], Some(left))?[0],
            "no answer in {} s",
            PATIENCE.as_secs()
        );
        match out.read(&mut buffer)? {
            0 => return Ok(String::from_utf8(said)?),
            n => said.extend_from_slice(&buffer[..n]),
        }
    }
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::fs::OpenOptions;
    use std::io::Write;

    use serde_json::json;

    use super::*;

    const S: &str = "s1";

    fn started(
        call: &str,
        run: &str,
    ) -> Value {
        json!({"type": "system", "subtype": "task_started", "task_id": format!("a{call}"), "run_id": run,
            "tool_use_id": call, "description": "$(touch x)", "subagent_type": "neomoon:implementer",
            "task_type": "local_agent"})
    }

    fn ended(
        call: &str,
        run: Option<&str>,
        how: &str,
    ) -> Value {
        json!({"type": "system", "subtype": "task_notification", "task_id": format!("a{call}"), "run_id": run,
            "tool_use_id": call, "status": how})
    }

    /// Which agents are counted decides later who has to wait: each way one begins and ends.
    #[test]
    fn the_journal_says_who_is_at_work() {
        let root = env::temp_dir().join(format!("neomoon-place-{}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        let mut store = Store::open(&root).unwrap();
        store.add_session(S, "test").unwrap();
        let mut after = |lines: &[Value]| {
            let mut journal = OpenOptions::new()
                .append(true)
                .open(store.journal_path(S, 1))
                .unwrap();
            for line in lines {
                writeln!(journal, "{line}").unwrap();
            }
            store.follow(S).unwrap();
            let agents = store.at_work().unwrap();
            agents.into_iter().map(|(_, label)| label).collect()
        };
        let none: [&str; 0] = [];
        let labels: Vec<String> = after(&[started("c1", "r1"), started("c2", "r2")]);
        assert_eq!(labels, ["s1-implementer-1", "s1-implementer-2"]);
        // woken before the end of its last run is told; its key is a new one
        let labels = after(&[started("c1", "r3"), ended("c1", Some("r1"), "completed")]);
        assert_eq!(labels, ["s1-implementer-2", "s1-implementer-3"]);
        let labels = after(&[
            ended("c1", Some("r3"), "failed"),
            ended("c2", None, "stopped"),
        ]);
        assert_eq!(labels, none);

        // one that an agent started, whose kind is no plain word
        let mut nested = started("c4", "r4");
        nested["parent_tool_use_id"] = json!("c1");
        nested["subagent_type"] = json!("x; touch y");
        let mut shell = started("c5", "r5");
        shell["task_type"] = json!("local_bash");
        assert_eq!(after(&[nested, shell]), ["s1-agent-4"]);

        store.new_run(S).unwrap();
        assert_eq!(store.at_work().unwrap(), []);
        fs::remove_dir_all(&root).unwrap();
    }
}
