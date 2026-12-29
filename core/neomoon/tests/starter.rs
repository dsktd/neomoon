//! `serve`, `check` and the starter as real processes. A generation is a shell script that runs
//! the built binary or fails in a chosen way.

use std::fs;
use std::fs::File;
use std::fs::OpenOptions;
use std::io::BufRead;
use std::io::BufReader;
use std::io::Write;
use std::os::unix::fs::PermissionsExt;
use std::os::unix::net::UnixStream;
use std::path::PathBuf;
use std::process::Child;
use std::process::Command;
use std::process::ExitStatus;
use std::sync::Mutex;
use std::sync::atomic::AtomicUsize;
use std::sync::atomic::Ordering;
use std::time::Duration;
use std::time::Instant;

use neomoon::Store;
use serde_json::Value;
use serde_json::json;

const NEOMOON: &str = env!("CARGO_BIN_EXE_neomoon");
const STARTER: &str = env!("CARGO_BIN_EXE_neomoon-starter");
const GOOD: &str = r#"exec "$real" "$@""#;
/// Passes its check and then ends.
const DIES: &str = r#"[ "$1" = check ] && exit 0; exit 3"#;

/// A script must not be open for writing in any process when it is run: a child forked here holds
/// every descriptor until its `exec`. So writing and spawning take turns.
static SPAWN: Mutex<()> = Mutex::new(());

fn spawn(command: &mut Command) -> Child {
    let _turn = SPAWN.lock().unwrap_or_else(|e| e.into_inner());
    command.spawn().unwrap()
}

fn wait_for<T>(
    what: &str,
    mut look: impl FnMut() -> Option<T>,
) -> T {
    let until = Instant::now() + Duration::from_secs(20);
    loop {
        if let Some(found) = look() {
            return found;
        }
        assert!(Instant::now() < until, "waited in vain for {what}");
        std::thread::sleep(Duration::from_millis(10));
    }
}

fn alive(pid: i32) -> bool {
    // SAFETY: no pointers
    unsafe { libc::kill(pid, 0) == 0 }
}

fn signal(
    pid: i32,
    signal: i32,
) {
    // SAFETY: no pointers
    unsafe { libc::kill(pid, signal) };
}

/// A state directory and a generations directory, with the programs on them; all gone at the end.
struct World {
    root: PathBuf,
    program: Option<Child>,
}

impl World {
    fn new() -> World {
        static N: AtomicUsize = AtomicUsize::new(0);
        let n = N.fetch_add(1, Ordering::Relaxed);
        let root = std::env::temp_dir().join(format!("neomoon-st-{}-{n}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        for dir in ["gens", "state", "staging"] {
            fs::create_dir_all(root.join(dir)).unwrap();
        }
        World {
            root,
            program: None,
        }
    }

    fn state(&self) -> PathBuf {
        self.root.join("state")
    }

    /// Made aside and renamed into place. `$real` is the built binary, `$root` the world.
    fn generation(
        &self,
        name: &str,
        body: &str,
    ) {
        let made = self.root.join("staging").join(name);
        fs::create_dir_all(made.join("bin")).unwrap();
        let script = made.join("bin/neomoon");
        let text = format!(
            "#!/bin/sh\nreal='{NEOMOON}'\nroot='{}'\n[ \"$1\" = serve ] && echo $$ >>\"$root/{name}.pids\"\n{body}\n",
            self.root.display()
        );
        {
            let _turn = SPAWN.lock().unwrap_or_else(|e| e.into_inner());
            fs::write(&script, text).unwrap();
            fs::set_permissions(&script, fs::Permissions::from_mode(0o755)).unwrap();
        }
        fs::rename(made, self.root.join("gens").join(name)).unwrap();
    }

    fn run(
        &mut self,
        command: &mut Command,
    ) {
        let log = File::create(self.root.join("log")).unwrap();
        self.program = Some(spawn(command.stderr(log)));
    }

    fn starter(
        &mut self,
        more: &[&str],
    ) {
        let mut command = Command::new(STARTER);
        command
            .arg(self.root.join("gens"))
            .arg(self.state())
            .args(["--health-ms", "3000", "--every-ms", "100"])
            .args(["--delay-ms", "50", "--kill-ms", "2000"])
            .args(more);
        self.run(&mut command);
    }

    fn connect(&self) -> Option<UnixStream> {
        let mut stream = UnixStream::connect(self.state().join("neomoon.sock")).ok()?;
        stream
            .set_read_timeout(Some(Duration::from_secs(10)))
            .unwrap();
        stream.write_all(b"{\"ask\":\"health\"}\n").ok()?;
        Some(stream)
    }

    fn read(stream: UnixStream) -> Option<Value> {
        let mut line = String::new();
        BufReader::new(stream).read_line(&mut line).ok()?;
        serde_json::from_str(&line).ok()
    }

    /// Wait until this generation answers that all is well.
    fn serving(
        &self,
        name: &str,
    ) {
        wait_for(name, || {
            let reply = World::read(self.connect()?)?;
            (reply["generation"] == name && reply["ok"] == true).then_some(())
        });
    }

    /// The process of the generation's newest `serve`.
    fn pid(
        &self,
        name: &str,
    ) -> Option<i32> {
        let pids = fs::read_to_string(self.root.join(format!("{name}.pids"))).ok()?;
        pids.lines().last()?.parse().ok()
    }

    fn bad(
        &self,
        name: &str,
    ) -> String {
        wait_for("bad.json", || {
            let bad = fs::read(self.root.join("gens/bad.json")).ok()?;
            let bad: Value = serde_json::from_slice(&bad).ok()?;
            assert!(bad[name].is_null() || bad[name]["time"].as_u64() > Some(0));
            bad[name]["reason"].as_str().map(str::to_owned)
        })
    }

    /// What the starter has said to the session `s`.
    fn told(&self) -> Vec<String> {
        let store = Store::open(&self.state()).unwrap();
        let messages = store.messages("s").unwrap();
        messages
            .into_iter()
            .filter(|m| m.sender == "starter")
            .map(|m| m.text)
            .collect()
    }

    fn add_session(&self) {
        let mut store = Store::open(&self.state()).unwrap();
        store.add_session("s", "operator").unwrap();
    }

    /// SIGTERM to the program, and its end.
    fn stop(&mut self) -> Option<ExitStatus> {
        let mut child = self.program.take()?;
        signal(child.id() as i32, libc::SIGTERM);
        let until = Instant::now() + Duration::from_secs(5);
        while Instant::now() < until {
            if let Ok(Some(status)) = child.try_wait() {
                return Some(status);
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        let _ = child.kill();
        let _ = child.wait();
        None
    }
}

impl Drop for World {
    fn drop(&mut self) {
        self.stop();
        if std::thread::panicking() {
            eprintln!(
                "{}",
                fs::read_to_string(self.root.join("log")).unwrap_or_default()
            );
        }
        // whatever a failed test left
        for entry in fs::read_dir(&self.root).into_iter().flatten().flatten() {
            if entry.path().extension().is_some_and(|e| e == "pids") {
                let pids = fs::read_to_string(entry.path()).unwrap_or_default();
                for pid in pids.lines().filter_map(|l| l.parse::<i32>().ok()) {
                    signal(-pid, libc::SIGKILL);
                }
            }
        }
        let _ = fs::remove_dir_all(&self.root);
    }
}

#[test]
fn check_and_serve_on_their_own() {
    let mut world = World::new();
    let check = |dir: PathBuf| {
        let mut command = Command::new(NEOMOON);
        command.arg("check").arg(dir);
        command.stderr(std::process::Stdio::piped());
        spawn(&mut command).wait_with_output().unwrap()
    };
    assert!(check(world.state()).status.success());
    assert!(
        Store::open(&world.state())
            .unwrap()
            .sessions()
            .unwrap()
            .is_empty()
    );
    let file = world.root.join("a-file");
    fs::write(&file, "").unwrap();
    let out = check(file);
    assert_eq!(out.status.code(), Some(1));
    assert!(String::from_utf8_lossy(&out.stderr).starts_with("store: "));

    let mut command = Command::new(NEOMOON);
    command.arg("serve").arg(world.state());
    command.env_remove("NEOMOON_GENERATION");
    world.run(&mut command);
    let reply = wait_for("an answer", || World::read(world.connect()?));
    assert_eq!(reply["generation"], Value::Null);
    assert_eq!(reply["ok"], true);
    assert_eq!(
        reply["checks"]["store"],
        json!({"ok": true, "reason": null})
    );
    assert_eq!(reply["checks"]["message"]["ok"], true);
    assert!(world.stop().unwrap().success());
}

#[test]
fn the_newest_number_is_started_and_sigterm_leaves_nothing() {
    let mut world = World::new();
    world.generation("2", GOOD);
    world.generation("10", GOOD);
    world.generation("x", GOOD);
    world.starter(&[]);
    world.serving("10");
    assert_eq!(world.pid("2"), None);
    assert_eq!(world.pid("x"), None);
    let pid = world.pid("10").unwrap();
    assert!(alive(pid));
    assert!(world.stop().unwrap().success());
    assert!(!alive(pid));
}

#[test]
fn a_swap_loses_no_call_and_no_journal_line() {
    let mut world = World::new();
    world.generation("1", GOOD);
    world.starter(&[]);
    world.serving("1");
    let old = world.pid("1").unwrap();
    world.add_session();
    let mut store = Store::open(&world.state()).unwrap();
    let uuid = store.say("s", "user", "hi").unwrap();
    // the new one does not serve before the test says so
    world.generation(
        "2",
        r#"if [ "$1" = serve ]; then : >"$root/held"; while [ ! -e "$root/go" ]; do sleep 0.02; done; fi
exec "$real" "$@""#,
    );
    wait_for("the swap", || {
        world.root.join("held").exists().then_some(())
    });
    assert!(!alive(old));
    let line = format!(
        "{}\n",
        json!({"type": "user", "isReplay": true, "uuid": uuid})
    );
    let journal = store.journal_path("s", 1);
    OpenOptions::new()
        .append(true)
        .open(&journal)
        .unwrap()
        .write_all(line.as_bytes())
        .unwrap();
    let call = world.connect().unwrap();
    fs::write(world.root.join("go"), "").unwrap();
    let reply = World::read(call).unwrap();
    assert_eq!(reply["generation"], "2");
    assert_eq!(reply["ok"], true);
    // it had caught up before it answered
    let messages = store.messages("s").unwrap();
    assert_eq!(messages.len(), 1);
    assert_eq!(messages[0].state, "confirmed");
    assert_eq!(store.sessions().unwrap()[0].journal_read, line.len() as i64);
}

#[test]
fn a_failed_check_never_replaces_the_old_one() {
    let mut world = World::new();
    world.generation("1", GOOD);
    world.starter(&[]);
    world.serving("1");
    let old = world.pid("1").unwrap();
    world.generation(
        "2",
        r#"if [ "$1" = check ]; then echo broken-here >&2; exit 1; fi
exec "$real" "$@""#,
    );
    assert!(world.bad("2").contains("broken-here"));
    world.serving("1");
    assert_eq!(world.pid("1"), Some(old));
    assert_eq!(world.pid("2"), None);
    // nobody was named to be told
    let failure = world.state().join("starter-failure");
    wait_for("starter-failure", || {
        let said = fs::read_to_string(&failure).ok()?;
        said.contains("broken-here").then_some(())
    });
}

#[test]
fn one_that_dies_or_hangs_is_taken_back() {
    let mut world = World::new();
    world.add_session();
    world.generation("1", GOOD);
    world.starter(&["--tell", "s"]);
    world.serving("1");
    world.generation("2", DIES);
    assert!(world.bad("2").starts_with("ended"));
    world.serving("1");
    world.generation("3", r#"[ "$1" = check ] && exit 0; exec sleep 60"#);
    assert_eq!(world.bad("3"), "no answer in time");
    world.serving("1");
    assert!(!alive(world.pid("3").unwrap()));
    wait_for("both told", || (world.told().len() == 2).then_some(()));
}

#[test]
fn with_all_bad_it_is_told_and_a_later_number_is_started() {
    let mut world = World::new();
    world.add_session();
    world.generation("1", DIES);
    world.starter(&["--tell", "s"]);
    world.bad("1");
    wait_for("the message", || {
        world
            .told()
            .iter()
            .any(|text| text.contains("No generation is left"))
            .then_some(())
    });
    world.generation("2", GOOD);
    world.serving("2");
    assert!(!world.state().join("starter-failure").exists());
}

#[test]
fn a_proved_one_is_started_again_until_it_fails_three_times() {
    let mut world = World::new();
    world.generation("1", GOOD);
    world.starter(&["--watched-ms", "200"]);
    world.serving("1");
    // the time of watching, which nothing outside shows
    std::thread::sleep(Duration::from_secs(1));
    for _ in 0..2 {
        let old = world.pid("1").unwrap();
        signal(old, libc::SIGKILL);
        wait_for("a new start", || world.pid("1").filter(|&p| p != old));
        world.serving("1");
        assert!(!world.root.join("gens/bad.json").exists());
    }
    signal(world.pid("1").unwrap(), libc::SIGKILL);
    assert!(world.bad("1").starts_with("failed 3 times"));
}
