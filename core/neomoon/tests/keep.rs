//! `serve` keeps a wanted session running. systemd is two shell scripts here: a file says the
//! unit's state, and each start adds a line to another.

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
    fn new() -> World {
        let root = std::env::temp_dir().join(format!("neomoon-keep-{}", std::process::id()));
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
                "case $2 in stop) echo inactive >'{root}/unit' ;; *) cat '{root}/unit' ;; esac"
            ),
        );
        world.script(
            "systemd-run",
            &format!(
                "rm '{root}/refuse' 2>/dev/null && exit 1\necho active >'{root}/unit'; echo x >>'{root}/starts'"
            ),
        );
        world.end("inactive");
        let spec = json!({
            "role": "test", "model": "haiku", "home": format!("{root}/home"),
            "ro": [], "rw": [], "ports": [],
            "limits": {"memory": "4G", "tasks": 512, "cpus": "0"},
            "env": {}, "links": {}, "claude": "/opt/claude",
            "tools": {"bwrap": "/t/bwrap", "pasta": "/t/pasta", "sh": "/t/sh", "cat": "/t/cat"},
            "filter": "/t/filter"
        });
        fs::write(world.root.join("role.json"), spec.to_string()).unwrap();
        world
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
        let mut command = self.neomoon();
        command.arg("serve").arg(self.root.join("state"));
        self.serve = Some(command.spawn().unwrap());
        self.wanted();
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
        let until = Instant::now() + Duration::from_secs(20);
        while self.starts() < n {
            assert!(Instant::now() < until, "waited in vain for start {n}");
            std::thread::sleep(Duration::from_millis(10));
        }
        assert_eq!(self.starts(), n);
    }

    /// What the health answer says of the sessions that are wanted.
    fn wanted(&self) -> Value {
        let path = self.root.join("state/neomoon.sock");
        let until = Instant::now() + Duration::from_secs(10);
        let mut stream = loop {
            match UnixStream::connect(&path) {
                Ok(stream) => break stream,
                Err(e) => assert!(Instant::now() < until, "{e}"),
            }
            std::thread::sleep(Duration::from_millis(10));
        };
        stream.write_all(b"{\"ask\":\"health\"}\n").unwrap();
        let mut line = String::new();
        BufReader::new(stream).read_line(&mut line).unwrap();
        let reply: Value = serde_json::from_str(&line).unwrap();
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

#[test]
fn a_wanted_session_is_started_again_until_it_is_stopped() {
    let mut world = World::new();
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
