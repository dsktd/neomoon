//! `serve` keeps a wanted session running. systemd is two shell scripts here: a file says the
//! unit's state (`ended`: inactive and still loaded), and each start adds a line to another.

use std::fs;
use std::io::BufRead;
use std::io::BufReader;
use std::io::Write;
use std::os::unix::fs::PermissionsExt;
use std::os::unix::net::UnixStream;
use std::path::PathBuf;
use std::process::Child;
use std::process::Command;
use std::time::Duration;
use std::time::Instant;

use neomoon::Store;
use serde_json::Value;
use serde_json::json;

const NEOMOON: &str = env!("CARGO_BIN_EXE_neomoon");

struct World {
    root: PathBuf,
    serve: Option<Child>,
}

impl World {
    fn new(name: &str) -> World {
        let root = std::env::temp_dir().join(format!("neomoon-keep-{}-{name}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        for dir in ["bin", "home", "state"] {
            fs::create_dir_all(root.join(dir)).unwrap();
        }
        let world = World {
            root: root.canonicalize().unwrap(),
            serve: None,
        };
        let root = world.root.display();
        world.script(
            "systemctl",
            &format!(
                "case $2 in stop) echo inactive >'{root}/unit' ;; *)
                 read -r state <'{root}/unit'; load=loaded
                 case $state in inactive|failed) state=inactive load=not-found ;; ended) state=inactive ;; esac
                 printf 'LoadState=%s\\nActiveState=%s\\n' $load $state ;; esac"
            ),
        );
        world.script(
            "systemd-run",
            &format!(
                "rm '{root}/refuse' 2>/dev/null && exit 1\necho active >'{root}/unit'; echo x >>'{root}/starts'"
            ),
        );
        world.script("busctl", &format!("echo \"$*\" >>'{root}/notified'"));
        world.end("inactive");
        let spec = json!({
            "role": "test", "model": "haiku", "home": format!("{root}/home"),
            "ro": [format!("{root}/bin:/t")], "rw": [], "ports": [],
            "limits": {"memory": "4G", "tasks": 512, "cpus": "0"},
            "env": {}, "links": {}, "claude": "/opt/claude",
            "tools": {"bwrap": "/t/bwrap", "pasta": "/t/pasta", "sh": "/t/sh", "cat": "/t/cat"},
            "filter": "/t/filter"
        });
        fs::write(world.root.join("role.json"), spec.to_string()).unwrap();
        world
    }

    /// Give the spec a bus in this folder; `more` are keys of it beside the four.
    fn bus(
        &self,
        more: Value,
    ) {
        let file = self.root.join("role.json");
        let mut spec: Value = serde_json::from_str(&fs::read_to_string(&file).unwrap()).unwrap();
        let path = |name: &str| self.root.join(name).to_str().unwrap().to_owned();
        for folder in ["words/user", "stream"] {
            fs::create_dir_all(self.root.join(folder)).unwrap();
        }
        spec["bus"] = json!({"words": path("words"), "inbox": path("inbox.jsonl"),
            "stream": path("stream"), "heartbeat": path("heartbeat")});
        for (key, name) in more.as_object().unwrap() {
            spec["bus"][key] = json!(path(name.as_str().unwrap()));
        }
        fs::write(&file, spec.to_string()).unwrap();
    }

    /// Put a program in claude's place.
    fn program(&self) {
        let file = self.root.join("role.json");
        let mut spec: Value = serde_json::from_str(&fs::read_to_string(&file).unwrap()).unwrap();
        let keys = spec.as_object_mut().unwrap();
        keys.remove("claude");
        keys.remove("model");
        spec["program"] = json!(["/opt/service"]);
        fs::write(&file, spec.to_string()).unwrap();
    }

    fn script(
        &self,
        name: &str,
        body: &str,
    ) {
        let path = self.root.join("bin").join(name);
        fs::write(&path, format!("#!/bin/sh\n{body}\n")).unwrap();
        fs::set_permissions(&path, fs::Permissions::from_mode(0o755)).unwrap();
    }

    fn neomoon(&self) -> Command {
        let mut command = Command::new(NEOMOON);
        let path = std::env::var("PATH").unwrap();
        command.env("PATH", format!("{}/bin:{path}", self.root.display()));
        command
    }

    fn by_hand(
        &self,
        verb: &str,
    ) -> bool {
        let mut command = self.neomoon();
        command.arg(verb).arg(self.root.join("state")).arg("s");
        if verb == "start" {
            command.arg(self.root.join("role.json"));
        }
        command.status().unwrap().success()
    }

    fn serve(&mut self) {
        self.serve_telling(None);
    }

    fn serve_telling(
        &mut self,
        session: Option<&str>,
    ) {
        let mut command = self.neomoon();
        command.arg("serve").arg(self.root.join("state"));
        command.envs(session.map(|session| ("NEOMOON_TELL", session)));
        self.serve = Some(command.spawn().unwrap());
        self.health();
    }

    fn end_serve(&mut self) {
        if let Some(mut serve) = self.serve.take() {
            let _ = serve.kill();
            let _ = serve.wait();
        }
    }

    /// The unit's end, as systemd does it.
    fn end(
        &self,
        state: &str,
    ) {
        fs::write(self.root.join("unit"), state).unwrap();
        let folder = self.root.join("state/sessions/s");
        if folder.exists() {
            let mut ended = fs::OpenOptions::new()
                .append(true)
                .create(true)
                .open(folder.join("ended"))
                .unwrap();
            ended.write_all(b"\n").unwrap();
        }
    }

    fn starts(&self) -> usize {
        fs::read_to_string(self.root.join("starts")).map_or(0, |s| s.lines().count())
    }

    fn started(
        &self,
        n: usize,
    ) {
        let until = Instant::now() + Duration::from_secs(30);
        while self.starts() < n {
            assert!(Instant::now() < until, "waited in vain for start {n}");
            std::thread::sleep(Duration::from_millis(10));
        }
        assert_eq!(self.starts(), n);
    }

    fn health(&self) -> Value {
        let path = self.root.join("state/neomoon.sock");
        let until = Instant::now() + Duration::from_secs(10);
        let mut stream = loop {
            match UnixStream::connect(&path) {
                Ok(stream) => break stream,
                Err(e) => assert!(Instant::now() < until, "{e}"),
            }
            std::thread::sleep(Duration::from_millis(10));
        };
        let patience = Some(Duration::from_secs(20));
        stream.set_read_timeout(patience).unwrap();
        stream.write_all(b"{\"ask\":\"health\"}\n").unwrap();
        let mut line = String::new();
        BufReader::new(stream).read_line(&mut line).unwrap();
        serde_json::from_str(&line).unwrap()
    }

    /// What the health answer says of the sessions that are wanted.
    fn wanted(&self) -> Value {
        let reply = self.health();
        // a session's own fault takes no generation down
        assert_eq!(reply["ok"], true, "{reply}");
        reply["wanted"].clone()
    }
}

impl Drop for World {
    fn drop(&mut self) {
        self.end_serve();
        let _ = fs::remove_dir_all(&self.root);
    }
}

/// Start "s" and let its runs end until it has failed three times in a row, with the pauses.
fn fail_thrice(world: &World) {
    assert!(world.by_hand("start"));
    // the end of a run that was started by hand is no failure
    world.end("inactive");
    world.started(2);
    for failed in 1..=3 {
        world.end("failed");
        assert_eq!(world.wanted()["s"]["failed"], failed);
        if failed < 3 {
            world.started(2 + failed);
        }
    }
}

#[test]
fn a_session_that_keeps_ending_is_told_of_once() {
    let mut world = World::new("told");
    let mut store = Store::open(&world.root.join("state")).unwrap();
    store.add_session("boss", "test").unwrap();
    world.serve_telling(Some("boss"));
    fail_thrice(&world);
    let told = store.messages("boss").unwrap();
    assert_eq!(told.len(), 1);
    assert_eq!(told[0].sender, "keeper");
    assert!(told[0].text.contains("session s failed 3 times"));
    assert!(told[0].text.contains("claude ended after"));
    world.started(5);
    world.end("failed");
    assert_eq!(world.wanted()["s"]["failed"], 4);
    assert_eq!(store.messages("boss").unwrap().len(), 1);
    // and once outside: that session may be down too
    let kept = fs::read_to_string(world.root.join("state/starter-failure")).unwrap();
    assert_eq!(
        kept.matches("session s failed 3 times").count(),
        1,
        "{kept}"
    );
}

#[test]
fn a_program_is_kept_running_and_named_when_it_keeps_failing() {
    let mut world = World::new("program");
    world.program();
    let mut store = Store::open(&world.root.join("state")).unwrap();
    store.add_session("boss", "test").unwrap();
    world.serve_telling(Some("boss"));
    fail_thrice(&world);
    let reason = world.wanted()["s"]["reason"].as_str().unwrap().to_owned();
    assert!(reason.starts_with("the program ended"), "{reason}");
    assert!(
        store.messages("boss").unwrap()[0]
            .text
            .contains("session s failed 3 times")
    );
    // nothing would ever read it
    let refused = store.say("s", "user", "hi").unwrap_err().to_string();
    assert!(refused.contains("is a program"), "{refused}");
    assert!(store.messages("s").unwrap().is_empty());
    assert!(world.by_hand("stop"));
    assert_eq!(world.wanted(), json!({}));
}

#[test]
fn a_session_is_not_told_about_itself() {
    let mut world = World::new("itself");
    world.serve_telling(Some("s"));
    fail_thrice(&world);
    let store = Store::open(&world.root.join("state")).unwrap();
    assert!(store.messages("s").unwrap().is_empty());
    let file = fs::read_to_string(world.root.join("state/starter-failure")).unwrap();
    assert!(file.contains("session s failed 3 times"), "{file}");
    // the notification is not waited for
    let until = Instant::now() + Duration::from_secs(10);
    let notified = || fs::read_to_string(world.root.join("notified")).unwrap_or_default();
    while !notified().ends_with("0 0 -1\n") {
        assert!(Instant::now() < until, "no notification: {}", notified());
        std::thread::sleep(Duration::from_millis(10));
    }
    assert!(notified().contains("Notifications Notify"));
}

#[test]
fn a_wanted_session_is_started_again_until_it_is_stopped() {
    let mut world = World::new("kept");
    world.serve();
    assert_eq!(world.wanted(), json!({}));
    assert!(world.by_hand("start"));
    assert!(!world.by_hand("start"), "it is alive");
    assert_eq!(world.wanted()["s"]["alive"], true);
    assert_eq!(world.starts(), 1);

    // one that ends is started at once, when its unit is really gone
    world.end("deactivating");
    assert_eq!(world.wanted()["s"]["alive"], false);
    assert_eq!(world.starts(), 1);
    fs::write(world.root.join("unit"), "inactive").unwrap();
    world.started(2);

    // one that does not last waits longer
    let ended = Instant::now();
    world.end("failed");
    let seen = world.wanted()["s"].clone();
    assert_eq!(seen["failed"], 1);
    assert!(seen["reason"].as_str().unwrap().starts_with("claude ended"));
    world.started(3);
    assert!(ended.elapsed() >= Duration::from_secs(4));

    // The machine was off: the next `serve` starts it. A start that systemd refuses is tried again
    // and does not cost the conversation, though a message waits.
    world.end_serve();
    world.end("inactive");
    let mut store = Store::open(&world.root.join("state")).unwrap();
    let id = "0f8fad5b-d9cb-469f-a165-70867728950e";
    let init = json!({"type": "system", "subtype": "init", "session_id": id});
    fs::write(store.journal_path("s", 4), format!("{init}\n")).unwrap();
    store.say("s", "user", "still there?").unwrap();
    fs::write(world.root.join("refuse"), "").unwrap();
    world.serve();
    world.started(4);
    assert_eq!(store.run("s").unwrap(), 6);
    assert_eq!(store.resume_id("s").unwrap().as_deref(), Some(id));

    // a new `serve` leaves a living one alone
    world.end_serve();
    world.serve();
    assert_eq!(world.wanted()["s"]["alive"], true);
    assert_eq!(world.starts(), 4);

    assert!(world.by_hand("stop"));
    world.end("inactive");
    assert_eq!(world.wanted(), json!({}));
    std::thread::sleep(Duration::from_millis(1200));
    assert_eq!(world.starts(), 4);
    assert!(!world.by_hand("stop"), "it has no run");

    // a wish without a run can be taken back too
    assert!(world.by_hand("start"));
    world.end_serve();
    world.end("inactive");
    assert!(world.by_hand("stop"));
    world.serve();
    assert_eq!(world.wanted(), json!({}));
    assert_eq!(world.starts(), 5);
}

/// systemd refuses a name that it still has loaded, and has it for a moment after the unit's end.
#[test]
fn a_restart_waits_for_the_units_name_and_a_refused_one_leaves_the_session_kept() {
    let mut world = World::new("restart");
    let root = world.root.display().to_string();
    world.script(
        "systemd-run",
        &format!(
            "rm '{root}/refuse' 2>/dev/null && exit 1\ngrep -qx inactive '{root}/unit' || exit 1\necho active >'{root}/unit'; echo x >>'{root}/starts'"
        ),
    );
    let show = fs::read_to_string(world.root.join("bin/systemctl")).unwrap();
    world.script(
        "systemctl",
        &format!(
            "if [ $2 = stop ]; then echo ended >'{root}/unit'; echo >>'{root}/state/sessions/s/ended'\n(sleep 0.5; echo inactive >'{root}/unit') >/dev/null 2>&1 & exit; fi\n{show}"
        ),
    );
    let restart = |world: &World| {
        let new = world.root.join("new.json");
        fs::copy(world.root.join("role.json"), &new).unwrap();
        let mut command = world.neomoon();
        command.arg("start").arg(world.root.join("state")).arg("s");
        command
            .arg(world.root.join("role.json"))
            .arg("--new")
            .arg(new);
        command.status().unwrap().success()
    };
    assert!(world.by_hand("start"));
    assert!(restart(&world));
    assert_eq!(world.starts(), 2);
    world.serve();
    fs::write(world.root.join("refuse"), "").unwrap();
    assert!(!restart(&world));
    world.started(3);
}

#[test]
fn a_writer_stopped_under_the_lock_holds_up_its_own_session_alone() {
    let mut world = World::new("stopped");
    let mut store = Store::open(&world.root.join("state")).unwrap();
    store.add_session("s", "test").unwrap();
    store.add_session("t", "test").unwrap();
    store.store("s", "user", "left").unwrap();
    store.store("t", "user", "hi").unwrap();
    let held = fs::File::open(store.session_dir("s").join("input.lock")).unwrap();
    held.lock().unwrap();
    world.serve();
    let sessions = world.health()["checks"]["sessions"].clone();
    assert_eq!(sessions["failed"], json!(["s"]), "{sessions}");
    assert!(store.say("s", "user", "more").is_err());
    let state = |id| store.messages(id).unwrap()[0].state.clone();
    assert_eq!((&*state("s"), &*state("t")), ("stored", "written"));
    // nothing tells `serve` that the lock is free
    drop(held);
    let until = Instant::now() + Duration::from_secs(20);
    while state("s") != "written" {
        assert!(Instant::now() < until, "never tried again");
        std::thread::sleep(Duration::from_millis(50));
    }
}

#[test]
fn an_idle_session_rests_until_something_is_said_to_it() {
    let mut world = World::new("rests");
    let file = world.root.join("role.json");
    let mut spec: Value = serde_json::from_str(&fs::read_to_string(&file).unwrap()).unwrap();
    spec["rest"] = json!(true);
    fs::write(&file, spec.to_string()).unwrap();
    world.bus(json!({}));
    let beat = world.root.join("heartbeat");

    assert!(world.by_hand("start"));
    let state = world.root.join("state");
    let mut store = Store::open(&state).unwrap();
    // claude prints these, `ago` seconds ago
    let print = |run: i64, ago: u64, lines: &[Value]| {
        let mut file = fs::OpenOptions::new()
            .append(true)
            .open(state.join(format!("sessions/s/{run}.journal")))
            .unwrap();
        for line in lines {
            writeln!(file, "{line}").unwrap();
        }
        file.set_modified(std::time::SystemTime::now() - Duration::from_secs(ago))
            .unwrap();
    };
    let tasks = |list: Value| json!({"type": "system", "subtype": "background_tasks_changed", "tasks": list});
    let id = "0f8fad5b-d9cb-469f-a165-70867728950e";
    let usage = json!({"input_tokens": 1000, "cache_read_input_tokens": 49_000});
    print(
        2,
        700,
        &[
            json!({"type": "system", "subtype": "init", "session_id": id}),
            json!({"type": "assistant", "message": {"content": [], "usage": usage}}),
            tasks(json!([{"task_id": "a"}, {"task_id": "b", "status": "completed"}])),
            json!({"type": "result", "subtype": "success", "result": "ok"}),
        ],
    );
    world.serve();
    let alive = json!({"alive": true, "rests": false, "failed": 0, "reason": null});
    assert_eq!(world.wanted()["s"], alive, "it has a job in the background");
    assert!(beat.exists());
    print(2, 500, &[tasks(json!([]))]);
    assert_eq!(world.wanted()["s"], alive, "not idle for long enough");
    print(2, 700, &[]);
    let rests = json!({"alive": false, "rests": true, "failed": 0, "reason": null});
    assert_eq!(world.wanted()["s"], rests);
    let unit = fs::read_to_string(world.root.join("unit")).unwrap();
    assert_eq!(unit.trim(), "inactive");
    world.end("inactive");
    assert_eq!(world.wanted()["s"], rests);
    assert_eq!(world.starts(), 1);

    // the old claude is still ending: it gets the message, begins with it and is gone
    world.end("deactivating");
    let uuid = store.say("s", "user", "are you there?").unwrap();
    print(
        2,
        0,
        &[
            json!({"type": "user", "isReplay": true, "uuid": uuid}),
            json!({"type": "system", "subtype": "init", "session_id": id}),
        ],
    );
    assert_eq!(world.starts(), 1);
    world.end("inactive");
    world.started(2);
    assert_eq!(store.resume_id("s").unwrap(), None, "a new conversation");
    let input = fs::read_to_string(store.input_path("s", 3)).unwrap();
    assert_eq!(input.lines().count(), 1);
    assert!(input.contains("are you there?"));
}

#[test]
fn a_refused_new_spec_leaves_the_session_running() {
    let mut world = World::new("refused");
    world.serve();
    assert!(world.by_hand("start"));
    let file = world.root.join("role.json");
    let old = fs::read_to_string(&file).unwrap();
    let new = world.root.join("role.json.new");
    let replace = |text: &str| {
        fs::write(&new, text).unwrap();
        let mut command = world.neomoon();
        command.arg("start").arg(world.root.join("state")).arg("s");
        command.arg(&file).arg("--new").arg(&new);
        command.output().unwrap()
    };
    let mut spec: Value = serde_json::from_str(&old).unwrap();
    spec["ro"] = json!([]);
    let refused = replace(&spec.to_string());
    let why = String::from_utf8_lossy(&refused.stderr);
    assert!(
        !refused.status.success() && why.contains("make the spec anew"),
        "{why}"
    );
    assert_eq!(fs::read_to_string(&file).unwrap(), old);
    assert_eq!(world.wanted()["s"]["alive"], true);
    let unit = fs::read_to_string(world.root.join("unit")).unwrap();
    assert_eq!((unit.trim(), world.starts()), ("active", 1));

    // an accepted one takes the place of the run
    spec = serde_json::from_str(&old).unwrap();
    spec["rest"] = json!(false);
    assert!(replace(&spec.to_string()).status.success());
    assert_eq!(fs::read_to_string(&file).unwrap(), spec.to_string());
    assert_eq!(world.starts(), 2);
}

/// A new version may ask more of a spec than the one that made it.
#[test]
fn a_session_from_an_old_spec_is_served_until_it_ends() {
    let mut world = World::new("old");
    world.bus(json!({}));
    assert!(world.by_hand("start"));
    let file = world.root.join("role.json");
    let mut spec: Value = serde_json::from_str(&fs::read_to_string(&file).unwrap()).unwrap();
    spec["ro"] = json!([]);
    spec["rest"] = json!(true);
    fs::write(&file, spec.to_string()).unwrap();
    let journal = world.root.join("state/sessions/s/2.journal");
    let usage = json!({"input_tokens": 50_000});
    let lines = [
        json!({"type": "assistant", "message": {"content": [], "usage": usage}}),
        json!({"type": "result", "subtype": "success", "result": "ok"}),
    ];
    fs::write(&journal, lines.map(|l| format!("{l}\n")).concat()).unwrap();
    let long_ago = std::time::SystemTime::now() - Duration::from_secs(700);
    let journal = fs::OpenOptions::new().append(true).open(journal).unwrap();
    journal.set_modified(long_ago).unwrap();

    world.serve();
    let seen = world.wanted()["s"].clone();
    assert_eq!(
        (&seen["alive"], &seen["rests"]),
        (&json!(true), &json!(false))
    );
    assert!(world.root.join("reader-ok").exists(), "its bus is read");
    world.end("inactive");
    let seen = world.wanted()["s"].clone();
    assert_eq!(seen["failed"], 1);
    let why = seen["reason"].as_str().unwrap();
    assert!(why.contains("make the spec anew"), "{why}");
}

/// Another host's notes are answered with "not reading" when this file is old.
#[test]
fn a_bus_that_is_read_says_so() {
    let mut world = World::new("reader");
    world.bus(json!({}));
    assert!(world.by_hand("start"));
    world.serve();
    world.wanted();
    let ok = world.root.join("reader-ok");
    let age = fs::metadata(ok)
        .unwrap()
        .modified()
        .unwrap()
        .elapsed()
        .unwrap();
    assert!(age < Duration::from_secs(180));
}

/// The phone's widget lists a role by this file.
#[test]
fn a_turn_is_told_in_the_busy_file() {
    let mut world = World::new("busy");
    world.bus(json!({"busy": "busy/test.json"}));
    assert!(world.by_hand("start"));
    world.serve();
    let file = world.root.join("busy/test.json");
    // `serve` may answer before it has read what was printed
    let state = |want: &str| {
        let until = Instant::now() + Duration::from_secs(20);
        loop {
            world.wanted();
            let text = fs::read_to_string(&file).unwrap();
            if serde_json::from_str::<Value>(&text).unwrap()["state"] == want {
                break;
            }
            assert!(Instant::now() < until, "never {want}: {text}");
            std::thread::sleep(Duration::from_millis(50));
        }
    };
    let print = |line: Value| {
        let journal = world.root.join("state/sessions/s/2.journal");
        let mut file = fs::OpenOptions::new().append(true).open(journal).unwrap();
        writeln!(file, "{line}").unwrap();
    };
    state("idle");
    print(json!({"type": "assistant", "message": {"content": []}}));
    state("busy");
    print(json!({"type": "result", "subtype": "success", "result": "ok"}));
    state("idle");
    print(json!({"type": "assistant", "message": {"content": []}}));
    state("busy");
    assert!(world.by_hand("stop"));
    let text = fs::read_to_string(&file).unwrap();
    assert!(text.contains("idle"), "{text}");
}
