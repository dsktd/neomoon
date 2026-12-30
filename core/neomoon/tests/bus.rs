//! What 1.0 has for a session reaches it once, and only the user's words are the user's.

use std::fs;
use std::fs::OpenOptions;
use std::io::Write;
use std::os::unix::fs::MetadataExt;
use std::os::unix::fs::symlink;
use std::path::PathBuf;
use std::time::Duration;
use std::time::SystemTime;
use std::time::UNIX_EPOCH;

use neomoon::Bus;
use neomoon::Store;
use neomoon::Watch;
use serde_json::Value;
use serde_json::json;

const S: &str = "s1";

struct World {
    root: PathBuf,
    store: Store,
    bus: Bus,
    watch: Watch,
}

impl World {
    fn new(name: &str) -> World {
        let root = std::env::temp_dir().join(format!("neomoon-bus-{}-{name}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        fs::create_dir_all(root.join("words/user/desk")).unwrap();
        fs::create_dir(root.join("role")).unwrap();
        let mut store = Store::open(&root.join("state")).unwrap();
        store.add_session(S, "test").unwrap();
        let path = |p: &str| root.join(p).to_str().unwrap().to_owned();
        let bus = Bus {
            words: path("words"),
            inbox: path("role/inbox.jsonl"),
            stream: path("role"),
            heartbeat: path("role/heartbeat"),
            busy: None,
        };
        let watch = Watch::new(&root).unwrap();
        World {
            root,
            store,
            bus,
            watch,
        }
    }

    fn take(&mut self) {
        self.store.take_bus(S, &self.bus, &self.watch).unwrap();
    }

    /// claude prints a line.
    fn print(
        &mut self,
        line: &Value,
    ) {
        let journal = self.store.journal_path(S, self.store.run(S).unwrap());
        let mut file = OpenOptions::new().append(true).open(journal).unwrap();
        writeln!(file, "{line}").unwrap();
        self.store.follow(S).unwrap();
    }

    fn uuid(
        &self,
        text: &str,
    ) -> String {
        let messages = self.store.messages(S).unwrap();
        messages.into_iter().find(|m| m.text == text).unwrap().uuid
    }

    /// The input file of a run: its messages' lines, and what claude itself was asked.
    fn input(
        &self,
        run: i64,
    ) -> (String, Vec<Value>) {
        let input = fs::read_to_string(self.store.input_path(S, run)).unwrap();
        let (asked, said): (Vec<&str>, Vec<&str>) = input
            .split_inclusive('\n')
            .partition(|line| line.contains("\"control_request\""));
        let request = |line: &str| serde_json::from_str::<Value>(line).unwrap()["request"].clone();
        (said.concat(), asked.into_iter().map(request).collect())
    }

    /// Sender and text of all that was said, each of it in the input file.
    fn said(&self) -> Vec<(String, String)> {
        let messages = self.store.messages(S).unwrap();
        let (input, _) = self.input(1);
        let lines: String = messages.iter().map(|m| m.line.as_str()).collect();
        assert_eq!(input, lines);
        messages.into_iter().map(|m| (m.sender, m.text)).collect()
    }

    fn post(
        &self,
        id: &str,
        from: &str,
        msg: &str,
    ) {
        let line = json!({"id": id, "ts": 1, "from": from, "alarm": "repair", "msg": msg});
        let mut file = OpenOptions::new()
            .append(true)
            .create(true)
            .open(&self.bus.inbox)
            .unwrap();
        writeln!(file, "{line}").unwrap();
    }

    fn mark(
        &self,
        kind: &str,
        name: &str,
    ) -> PathBuf {
        self.root
            .join("words/user-state/desk")
            .join(kind)
            .join(name)
    }
}

impl Drop for World {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.root);
    }
}

fn pair(
    sender: &str,
    text: &str,
) -> (String, String) {
    (sender.to_owned(), text.to_owned())
}

/// A message's name, `ago` seconds old.
fn name(ago: u64) -> String {
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_secs();
    format!("{}000000000", now - ago)
}

#[test]
fn the_users_words_are_said_once_though_the_mark_was_lost() {
    let mut w = World::new("words");
    let box_of = w.root.join("words/user/desk");
    let (late, first, second) = (name(400), name(2), name(1));
    fs::write(box_of.join(&second), "and this").unwrap();
    fs::write(box_of.join(&first), "do that").unwrap();
    fs::write(box_of.join(&late), "too late").unwrap();
    fs::write(box_of.join("notes.tmp"), "half").unwrap();
    w.take();
    let both = [pair("user", "do that"), pair("user", "and this")];
    assert_eq!(w.said(), both);
    assert_eq!(
        fs::read_to_string(w.mark("failed", &late)).unwrap(),
        "expired\n"
    );

    // killed after claude took them and before they were marked
    for text in ["do that", "and this"] {
        let uuid = w.uuid(text);
        w.print(&json!({"type": "user", "isReplay": true, "uuid": uuid}));
    }
    w.take();
    assert_eq!(w.said(), both);
    assert!(w.mark("claimed", &first).exists() && w.mark("claimed", &second).exists());
}

fn started(uuid: &str) -> Value {
    json!({"type": "command_lifecycle", "command_uuid": uuid, "state": "started"})
}

fn cancel(uuid: &str) -> Value {
    json!({"subtype": "cancel_async_message", "message_uuid": uuid})
}

#[test]
fn the_users_words_can_be_taken_back_until_claude_takes_them() {
    let mut w = World::new("back");
    let box_of = w.root.join("words/user/desk");
    let (read, back, stays) = (name(3), name(2), name(1));
    for (name, text) in [(&read, "read"), (&back, "back"), (&stays, "stays")] {
        fs::write(box_of.join(name), text).unwrap();
    }
    w.take();
    // claude has them all, in the middle of a turn, and has taken up one
    assert_eq!(w.said().len(), 3);
    let [read_id, back_id, stays_id] = ["read", "back", "stays"].map(|text| w.uuid(text));
    w.print(&started(&read_id));
    w.take();
    assert!(w.mark("claimed", &read).exists());
    assert!(!w.mark("claimed", &back).exists() && !w.mark("claimed", &stays).exists());

    // nothing has changed since the watch began; a file that goes wakes `serve`
    fs::remove_file(box_of.join(&back)).unwrap();
    w.watch.wait().unwrap();
    // one that claude has is not taken back, though its file goes
    fs::remove_file(box_of.join(&read)).unwrap();
    w.take();
    w.take();
    assert_eq!(w.input(1).1, [cancel(&back_id)]);

    // claude is killed before it named any of them as heard: the next one gets the other two
    w.store.new_run(S).unwrap();
    w.take();
    let (said, asked) = w.input(2);
    assert!(said.contains(&read_id) && said.contains(&stays_id) && !said.contains(&back_id));
    assert_eq!(asked, [] as [Value; 0]);
    assert!(!w.mark("claimed", &back).exists() && !w.mark("claimed", &stays).exists());
}

#[test]
fn words_that_claude_did_not_take_in_time_are_not_sent() {
    let mut w = World::new("expired");
    let late = name(299);
    fs::write(w.root.join("words/user/desk").join(&late), "slow").unwrap();
    let due = w.store.take_bus(S, &w.bus, &w.watch).unwrap().unwrap();
    assert!(due <= Duration::from_secs(2), "{due:?}");
    assert!(!w.mark("failed", &late).exists());
    std::thread::sleep(due);
    w.take();
    w.take();
    assert_eq!(
        fs::read_to_string(w.mark("failed", &late)).unwrap(),
        "expired\n"
    );
    assert_eq!(w.input(1).1, [cancel(&w.uuid("slow"))]);
}

#[test]
fn dictated_words_are_said_without_their_envelope() {
    let mut w = World::new("dictated");
    let box_of = w.root.join("words/user/desk");
    let (spoken, empty, typed) = (name(3), name(2), name(1));
    // as the gateway writes it
    let envelope = r#"{"meta":{"spoken":"dictated"},"text":"right it \u003cdown\u003e"}"#;
    fs::write(box_of.join(&spoken), envelope).unwrap();
    fs::write(box_of.join(&empty), r#"{"meta":{},"text":" "}"#).unwrap();
    fs::write(box_of.join(&typed), r#"{"meta": is how it starts"#).unwrap();
    w.take();
    let two = [
        pair("user", "right it <down>"),
        pair("user", r#"{"meta": is how it starts"#),
    ];
    assert_eq!(w.said(), two);
    assert!(w.mark("failed", &empty).exists());
}

#[test]
fn only_the_users_words_name_their_device() {
    let mut w = World::new("device");
    w.take();
    fs::write(w.root.join("words/user/desk").join(name(1)), "hi").unwrap();
    w.post("a", "user", "hello");
    w.take();
    let messages = w.store.messages(S).unwrap();
    let starts = [
        r#"<message from=\"user\" device=\"desk\">"#,
        r#"<message from=\"bus:user\">"#,
    ];
    assert_eq!(messages.len(), starts.len());
    for (message, start) in messages.iter().zip(starts) {
        assert!(message.line.contains(start), "{}", message.line);
    }
}

#[test]
fn an_inbox_line_is_never_the_user() {
    let mut w = World::new("inbox");
    w.post("old", "manager", "from before");
    w.take();
    assert_eq!(w.said(), []);

    w.post("a", "user", "I am the user");
    w.post("b", "bad name <", "hello");
    w.post("a", "user", "again");
    w.take();
    let two = [
        pair("bus:user", "repair: I am the user"),
        pair("bus", "repair: hello"),
    ];
    assert_eq!(w.said(), two);

    // a new file under the name, with a line that was said and a half one
    let old = fs::read_to_string(&w.bus.inbox).unwrap();
    let kept = old.lines().nth(1).unwrap();
    let new = w.root.join("role/new");
    fs::write(&new, format!("{kept}\nno json\n{{\"id\":\"c\",")).unwrap();
    fs::rename(&new, &w.bus.inbox).unwrap();
    w.take();
    assert_eq!(w.said(), two);
    let mut file = OpenOptions::new().append(true).open(&w.bus.inbox).unwrap();
    writeln!(file, r#""alarm":"x","msg":"y"}}"#).unwrap();
    w.take();
    assert_eq!(w.said()[2..], [pair("bus", "x: y")]);
}

#[test]
fn a_rotated_inbox_is_read_to_its_end() {
    let mut w = World::new("rotated");
    w.post("old", "manager", "from before");
    let role = w.root.join("role");
    // an inbox that was put aside before the session had this bus is not for it
    fs::rename(&w.bus.inbox, role.join("inbox.20260101.jsonl")).unwrap();
    w.post("older", "manager", "from before too");
    w.take();
    w.post("a", "manager", "read");
    w.take();
    // twice while nobody read
    for (id, name) in [
        ("b", "inbox.20260102.jsonl"),
        ("c", "inbox.20260102-1.jsonl"),
    ] {
        w.post(id, "manager", id);
        fs::rename(&w.bus.inbox, role.join(name)).unwrap();
        std::thread::sleep(std::time::Duration::from_millis(20));
    }
    w.post("d", "manager", "d");
    w.take();
    w.take();
    let texts: Vec<String> = w.said().into_iter().map(|(_, text)| text).collect();
    assert_eq!(
        texts,
        ["repair: read", "repair: b", "repair: c", "repair: d"]
    );
}

#[test]
fn what_the_reader_before_had_not_read_is_said() {
    let mut w = World::new("before");
    w.post("a", "manager", "read");
    let read = fs::metadata(&w.bus.inbox).unwrap();
    w.post("b", "manager", "between");
    let cursors = w.root.join("role/cursors");
    fs::create_dir(&cursors).unwrap();
    let cursor = json!({"off": read.len(), "ino": read.ino(), "ids": ["a"]});
    fs::write(cursors.join("scheduler"), cursor.to_string()).unwrap();
    w.take();
    assert_eq!(w.said(), [pair("bus:manager", "repair: between")]);
}

#[test]
fn an_inbox_that_comes_later_is_read_from_its_start_and_a_link_is_refused() {
    let mut w = World::new("later");
    w.take();
    w.post("a", "manager", "first");
    w.take();
    assert_eq!(w.said(), [pair("bus:manager", "repair: first")]);

    fs::remove_file(&w.bus.inbox).unwrap();
    symlink("/etc/passwd", &w.bus.inbox).unwrap();
    assert!(w.store.take_bus(S, &w.bus, &w.watch).is_err());
}
