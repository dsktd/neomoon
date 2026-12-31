//! `serve`, `check` and the starter as real processes. A generation is a shell script that runs
//! the built binary or fails in a chosen way.

use std::fs;
use std::fs::File;
use std::fs::OpenOptions;
use std::io::BufRead;
use std::io::BufReader;
use std::io::Write;
use std::os::fd::FromRawFd;
use std::os::unix::fs::PermissionsExt;
use std::os::unix::net::UnixListener;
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
    let until = Instant::now() + Duration::from_secs(30);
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

/// Not a test of its own: a generation's `serve` that answers as `FAKE_ANSWERS` says, one word
/// for each question, the last one for all that follow. While `<name>.sick` is there, it says bad;
/// while `<name>.hold` is there, it keeps the answer it has. At the word `die` it ends, at `hang`
/// it takes no call any more.
#[test]
fn fake_serve() {
    let Ok(answers) = std::env::var("FAKE_ANSWERS") else {
        return;
    };
    let log = std::env::var("FAKE_LOG").unwrap();
    let words: Vec<&str> = answers.split(' ').collect();
    // SAFETY: the starter passed the socket to be owned here, once
    let listener = unsafe { UnixListener::from_raw_fd(3) };
    let mut given = 0;
    for stream in listener.incoming() {
        let mut stream = stream.unwrap();
        let mut line = String::new();
        BufReader::new(&stream).read_line(&mut line).unwrap();
        let sick = std::path::Path::new(&log).with_extension("sick").exists();
        let word = words[given.min(words.len() - 1)];
        match word {
            "die" => std::process::exit(3),
            "hang" => loop {
                std::thread::sleep(Duration::from_secs(60));
            },
            _ => {}
        }
        let ok = !sick && word == "ok";
        let hold = std::path::Path::new(&log).with_extension("hold");
        while hold.exists() {
            std::thread::sleep(Duration::from_millis(10));
        }
        let reply = json!({"ok": ok, "checks": {"store": {"ok": ok, "reason": "fake"}}});
        // one whose asker is gone does not count
        if stream.write_all(format!("{reply}\n").as_bytes()).is_ok() {
            given += 1;
            let mut log = OpenOptions::new()
                .append(true)
                .create(true)
                .open(&log)
                .unwrap();
            writeln!(log, "{ok}").unwrap();
        }
    }
}

/// A generation whose `serve` is `fake_serve` above.
fn fake(
    name: &str,
    answers: &str,
) -> String {
    let test = std::env::current_exe().unwrap();
    format!(
        "[ \"$1\" = check ] && exit 0\nFAKE_ANSWERS='{answers}' FAKE_LOG=\"$root/{name}.answers\" exec '{}' fake_serve --exact --nocapture",
        test.display()
    )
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
        let log = OpenOptions::new()
            .append(true)
            .create(true)
            .open(self.root.join("log"))
            .unwrap();
        // nothing told here reaches the desktop of who runs the tests
        command.env("DBUS_SESSION_BUS_ADDRESS", "unix:path=/dev/null");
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

    /// The processes of the generation's `serve`, oldest first.
    fn pids(
        &self,
        name: &str,
    ) -> Vec<i32> {
        let pids = fs::read_to_string(self.root.join(format!("{name}.pids")));
        let pids = pids.unwrap_or_default();
        pids.lines().filter_map(|l| l.parse().ok()).collect()
    }

    /// The newest of them.
    fn pid(
        &self,
        name: &str,
    ) -> Option<i32> {
        self.pids(name).last().copied()
    }

    fn verdicts(&self) -> Value {
        let bytes = fs::read(self.root.join("gens/verdicts.json")).unwrap_or_default();
        serde_json::from_slice(&bytes).unwrap_or_default()
    }

    fn nobody_is_bad(&self) -> bool {
        self.verdicts()["bad"]
            .as_object()
            .is_none_or(|bad| bad.is_empty())
    }

    /// Wait until the generation is marked bad; why it is.
    fn bad(
        &self,
        name: &str,
    ) -> String {
        wait_for(&format!("{name} to be bad"), || {
            let bad = &self.verdicts()["bad"][name];
            assert!(bad.is_null() || bad["time"].as_u64() > Some(0));
            bad["reason"].as_str().map(str::to_owned)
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
    assert_eq!(reply["checks"]["sessions"]["ok"], true);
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
fn a_failed_check_beside_a_sick_old_one_marks_nobody_and_is_tried_again() {
    let mut world = World::new();
    world.add_session();
    world.generation("1", &fake("1", "ok"));
    world.starter(&["--tell", "s", "--watched-ms", "200"]);
    wait_for("1 to prove good", || {
        (world.verdicts()["good"] == json!([1])).then_some(())
    });
    let sick = world.root.join("1.sick");
    fs::write(&sick, "").unwrap();
    world.generation(
        "2",
        r#"if [ "$1" = check ]; then echo >>"$root/checks"; exit 1; fi"#,
    );
    wait_for("three checks", || {
        let checks = fs::read_to_string(world.root.join("checks")).ok()?;
        (checks.lines().count() >= 3).then_some(())
    });
    assert!(world.nobody_is_bad());
    // that 1 proved good, then the fault
    let told = world.told();
    assert_eq!(told.len(), 2, "{told:?}");
    assert!(told[1].contains("not well either"), "{told:?}");
    assert_eq!(world.pids("1").len(), 1);
    fs::remove_file(&sick).unwrap();
    assert!(world.bad("2").starts_with("check failed"));
}

/// The answer on the way was made before the fault that failed the check.
#[test]
fn a_failed_check_is_not_compared_with_an_older_answer() {
    let mut world = World::new();
    world.add_session();
    world.generation("1", &fake("1", "ok"));
    world.starter(&["--tell", "s"]);
    wait_for("an answer", || {
        world.root.join("1.answers").exists().then_some(())
    });
    let hold = world.root.join("1.hold");
    fs::write(&hold, "").unwrap();
    std::thread::sleep(Duration::from_millis(500));
    world.generation(
        "2",
        r#"[ "$1" = check ] && { : >"$root/1.sick"; : >"$root/checked"; exit 1; }"#,
    );
    wait_for("the check", || {
        world.root.join("checked").exists().then_some(())
    });
    std::thread::sleep(Duration::from_millis(200));
    fs::remove_file(&hold).unwrap();
    wait_for("the message", || (!world.told().is_empty()).then_some(()));
    let told = world.told();
    assert!(told[0].contains("not well either"), "{told:?}");
    assert!(world.nobody_is_bad());
}

#[test]
fn one_that_answers_once_and_dies_is_told_of_once() {
    let mut world = World::new();
    world.add_session();
    world.generation("1", &fake("1", "ok die"));
    world.starter(&["--tell", "s"]);
    wait_for("retries", || (world.pids("1").len() >= 5).then_some(()));
    let told = world.told();
    assert_eq!(told.len(), 1, "{told:?}");
    assert!(world.nobody_is_bad());
}

/// A full queue makes a blocking `connect` wait for a place.
#[test]
fn one_that_takes_no_call_is_ended_though_its_queue_is_full() {
    let mut world = World::new();
    world.generation("1", &fake("1", "ok hang"));
    world.starter(&[]);
    wait_for("an answer", || {
        world.root.join("1.answers").exists().then_some(())
    });
    let socket = world.state().join("neomoon.sock");
    let stop = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
    let stopped = stop.clone();
    // blocks once the queue is full
    std::thread::spawn(move || {
        while !stopped.load(Ordering::Relaxed) {
            let _ = UnixStream::connect(&socket);
        }
    });
    wait_for("a new start", || (world.pids("1").len() >= 2).then_some(()));
    stop.store(true, Ordering::Relaxed);
}

#[test]
fn a_byte_now_and_then_does_not_hold_up_an_answer() {
    let mut world = World::new();
    let mut command = Command::new(NEOMOON);
    command.arg("serve").arg(world.state());
    world.run(&mut command);
    wait_for("an answer", || World::read(world.connect()?));
    let mut slow = UnixStream::connect(world.state().join("neomoon.sock")).unwrap();
    std::thread::spawn(move || {
        for _ in 0..20 {
            if slow.write_all(b"a").is_err() {
                return;
            }
            std::thread::sleep(Duration::from_millis(500));
        }
    });
    let asked = Instant::now();
    assert!(World::read(world.connect().unwrap()).is_some());
    assert!(asked.elapsed() < Duration::from_secs(5));
}

/// The first number is below what `serve` holds at once, the second far above it.
#[test]
fn silent_clients_do_not_hold_up_an_answer() {
    let mut world = World::new();
    let mut command = Command::new(NEOMOON);
    command.arg("serve").arg(world.state());
    world.run(&mut command);
    wait_for("an answer", || World::read(world.connect()?));
    let socket = world.state().join("neomoon.sock");
    for count in [4, 200] {
        let silent: Vec<UnixStream> = (0..count)
            .map(|_| UnixStream::connect(&socket).unwrap())
            .collect();
        let asked = Instant::now();
        let reply = World::read(world.connect().unwrap());
        let waited = asked.elapsed();
        eprintln!("{count} silent clients: {waited:?}");
        assert!(
            reply.is_some(),
            "{count} silent clients: none in {waited:?}"
        );
        assert!(
            waited < Duration::from_secs(1),
            "{count} silent clients: {waited:?}"
        );
        drop(silent);
    }
}

#[test]
fn a_check_that_does_not_end_counts_as_failed() {
    let mut world = World::new();
    world.generation("1", GOOD);
    world.starter(&["--check-ms", "500"]);
    world.serving("1");
    world.generation(
        "2",
        r#"[ "$1" = check ] && exec sleep 60; exec "$real" "$@""#,
    );
    assert_eq!(world.bad("2"), "check did not end in time");
    world.serving("1");
    assert_eq!(world.pid("2"), None);
}

/// The hanging one ignores SIGTERM, so it goes only by SIGKILL.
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
    world.generation(
        "3",
        r#"[ "$1" = check ] && exit 0; trap '' TERM; exec sleep 60"#,
    );
    assert_eq!(world.bad("3"), "no answer in time");
    world.serving("1");
    assert!(!alive(world.pid("3").unwrap()));
    wait_for("both told", || (world.told().len() == 2).then_some(()));
}

#[test]
fn three_bad_answers_in_a_row_count_and_fewer_do_not() {
    let mut world = World::new();
    world.generation("1", GOOD);
    world.starter(&[]);
    world.serving("1");
    world.generation("2", &fake("2", "ok bad bad bad"));
    assert!(world.bad("2").contains("fake"));
    world.serving("1");
    world.generation("3", &fake("3", "ok bad bad ok"));
    wait_for("six answers", || {
        let log = fs::read_to_string(world.root.join("3.answers")).ok()?;
        (log.lines().count() >= 6).then_some(())
    });
    assert_eq!(world.pids("3").len(), 1);
    assert!(world.verdicts()["bad"]["3"].is_null());
}

#[test]
fn one_that_always_fails_alone_is_retried_and_a_later_number_is_started() {
    let mut world = World::new();
    world.add_session();
    world.generation("1", DIES);
    world.starter(&["--tell", "s"]);
    wait_for("retries", || (world.pids("1").len() >= 4).then_some(()));
    let told = world.told();
    assert_eq!(told.len(), 1, "{told:?}");
    assert!(told[0].contains("fault of the host"));
    assert!(world.nobody_is_bad());
    world.generation("2", GOOD);
    world.serving("2");
    // the session may be down with it, so it is kept outside too
    let kept = fs::read_to_string(world.state().join("starter-failure")).unwrap();
    assert!(kept.contains("fault of the host"));
}

#[test]
fn a_fault_of_the_host_marks_nobody_and_passes() {
    let mut world = World::new();
    // no store can be opened here, by any generation
    let store = world.state().join("store.sqlite");
    fs::create_dir(&store).unwrap();
    world.generation("1", GOOD);
    world.generation("2", GOOD);
    // the session cannot be told: there is no store
    world.starter(&["--tell", "s"]);
    let failure = world.state().join("starter-failure");
    wait_for("three rounds", || {
        (world.pids("1").len() >= 3).then_some(())
    });
    assert!(world.nobody_is_bad());
    let said = fs::read_to_string(&failure).unwrap();
    assert_eq!(said.lines().count(), 1, "{said}");
    assert!(said.contains("fault of the host"));
    // mend it just after a round has ended, in the delay before the next one
    let seen = world.pids("1").len();
    let last = wait_for("the end of a round", || world.pids("1").get(seen).copied());
    wait_for("its end", || (!alive(last)).then_some(()));
    fs::remove_dir(&store).unwrap();
    world.serving("2");
    assert!(world.nobody_is_bad());
}

#[test]
fn a_damaged_session_is_told_and_takes_nobody_down() {
    let mut world = World::new();
    world.add_session();
    let mut store = Store::open(&world.state()).unwrap();
    store.add_session("broken", "test").unwrap();
    // its journal is shorter than what was read of it
    let journal = store.journal_path("broken", 1);
    fs::write(&journal, "{}\n").unwrap();
    store.follow("broken").unwrap();
    File::create(&journal).unwrap();
    world.generation("1", GOOD);
    world.generation("2", GOOD);
    world.starter(&["--tell", "s"]);
    wait_for("the message", || (!world.told().is_empty()).then_some(()));
    wait_for("the newest again", || {
        (world.pids("2").len() == 2).then_some(())
    });
    // many questions later it is the same process
    std::thread::sleep(Duration::from_secs(1));
    assert_eq!(world.pids("2").len(), 2);
    assert_eq!(world.pids("1").len(), 1);
    assert!(alive(world.pid("2").unwrap()));
    assert!(world.nobody_is_bad());
    let told = world.told();
    assert_eq!(told.len(), 1, "{told:?}");
    assert!(told[0].contains("broken"));
    let reply = World::read(world.connect().unwrap()).unwrap();
    assert_eq!(reply["checks"]["sessions"]["failed"], json!(["broken"]));
    // the sound one is served
    let uuid = store.say("s", "user", "hi").unwrap();
    let line = format!(
        "{}\n",
        json!({"type": "user", "isReplay": true, "uuid": uuid})
    );
    OpenOptions::new()
        .append(true)
        .open(store.journal_path("s", 1))
        .unwrap()
        .write_all(line.as_bytes())
        .unwrap();
    wait_for("confirmed", || {
        let messages = store.messages("s").unwrap();
        messages
            .iter()
            .any(|m| m.uuid == uuid && m.state == "confirmed")
            .then_some(())
    });
}

#[test]
fn proving_good_is_told_once() {
    let mut world = World::new();
    world.add_session();
    world.generation("1", GOOD);
    world.starter(&["--tell", "s", "--watched-ms", "200"]);
    wait_for("the message", || (!world.told().is_empty()).then_some(()));
    assert!(world.stop().unwrap().success());
    world.starter(&["--tell", "s", "--watched-ms", "200"]);
    world.serving("1");
    // well past the time of watching
    std::thread::sleep(Duration::from_secs(1));
    assert_eq!(world.told(), ["Neomoon generation 1 proved good."]);
}

/// A host where no role has moved: good news is no failure.
#[test]
fn proving_good_with_no_session_to_tell_is_no_failure() {
    let mut world = World::new();
    world.generation("1", GOOD);
    world.starter(&["--tell", "s", "--watched-ms", "200"]);
    wait_for("1 to prove good", || {
        (world.verdicts()["good"] == json!([1])).then_some(())
    });
    // it ends only after what it was doing is done
    assert!(world.stop().unwrap().success());
    assert!(!world.state().join("starter-failure").exists());
}

#[test]
fn what_proved_good_is_kept_and_fails_three_times_before_it_is_compared() {
    let mut world = World::new();
    world.generation("1", GOOD);
    world.generation("2", GOOD);
    world.starter(&["--watched-ms", "200"]);
    wait_for("2 to prove good", || {
        (world.verdicts()["good"] == json!([2])).then_some(())
    });
    assert!(world.stop().unwrap().success());
    world.starter(&["--watched-ms", "200"]);
    world.serving("2");
    for _ in 0..2 {
        let old = world.pid("2").unwrap();
        signal(old, libc::SIGKILL);
        wait_for("a new start", || world.pid("2").filter(|&p| p != old));
        world.serving("2");
        assert!(world.nobody_is_bad());
        assert_eq!(world.pid("1"), None);
    }
    signal(world.pid("2").unwrap(), libc::SIGKILL);
    assert!(world.bad("2").starts_with("failed 3 times"));
    world.serving("1");
}
