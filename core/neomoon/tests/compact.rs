//! A session is told once that its context is nearly full, and is compacted when it asks.

use std::fs;
use std::fs::OpenOptions;
use std::io::Write;
use std::path::PathBuf;

use neomoon::Store;
use serde_json::Value;
use serde_json::json;

const S: &str = "s1";

struct World(PathBuf);

impl World {
    fn new(name: &str) -> World {
        let root =
            std::env::temp_dir().join(format!("neomoon-compact-{}-{name}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        Store::open(&root).unwrap().add_session(S, "test").unwrap();
        World(root)
    }

    /// claude prints these lines and a program that was just started reads them.
    fn print(
        &self,
        lines: &[Value],
    ) -> Store {
        let mut store = Store::open(&self.0).unwrap();
        let run = store.run(S).unwrap();
        let mut file = OpenOptions::new()
            .append(true)
            .open(store.journal_path(S, run))
            .unwrap();
        for line in lines {
            writeln!(file, "{line}").unwrap();
        }
        store.follow(S).unwrap();
        store.flush(S).unwrap();
        store
    }
}

impl Drop for World {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn answer(tokens: u64) -> Value {
    json!({"type": "assistant", "message": {"id": "m", "content": [],
        "usage": {"input_tokens": 1000, "cache_read_input_tokens": tokens - 1000}}})
}

fn ends(reply: &str) -> Value {
    json!({"type": "result", "subtype": "success", "result": reply})
}

/// What claude is given in a run.
fn given(
    store: &Store,
    run: i64,
) -> Vec<String> {
    let input = fs::read_to_string(store.input_path(S, run)).unwrap();
    let content = |line: &str| {
        let line: Value = serde_json::from_str(line).unwrap();
        line["message"]["content"].as_str().unwrap().to_owned()
    };
    input.lines().map(content).collect()
}

#[test]
fn a_full_context_is_told_once_until_the_next_compaction() {
    let w = World::new("full");
    let store = w.print(&[answer(299_999)]);
    assert_eq!(given(&store, 1).len(), 0);
    let mut inside = answer(350_000);
    inside["parent_tool_use_id"] = json!("t1");
    let store = w.print(&[inside]);
    assert_eq!(given(&store, 1).len(), 0, "a subagent's context is its own");

    let store = w.print(&[answer(310_000), answer(320_000)]);
    let said = given(&store, 1);
    assert_eq!(said.len(), 1);
    assert!(said[0].starts_with("<message from=\"neomoon\">\nYour context holds 310k tokens."));
    let store = w.print(&[answer(330_000)]);
    assert_eq!(given(&store, 1).len(), 1);

    let done = json!({"type": "system", "subtype": "compact_boundary",
        "compact_metadata": {"trigger": "auto"}});
    let store = w.print(&[done, answer(300_000)]);
    assert_eq!(given(&store, 1).len(), 2);
}

#[test]
fn a_session_that_asks_is_compacted_and_goes_on() {
    let w = World::new("asks");
    let ask = "Done.\n<!-- compact: step 2 -->";
    let store = w.print(&[ends(ask), ends(ask)]);
    let said = given(&store, 1);
    // a command, so in no envelope
    assert_eq!(said, ["/compact step 2"]);

    let done = json!({"type": "system", "subtype": "compact_boundary",
        "compact_metadata": {"trigger": "manual"}});
    let store = w.print(&[done]);
    let said = given(&store, 1);
    assert_eq!(said.len(), 2);
    assert!(said[1].starts_with("<message from=\"neomoon\">\nYour context was compacted"));

    // claude names only the second one
    let go_on = store.messages(S).unwrap()[1].uuid.clone();
    let heard = json!({"type": "user", "isReplay": true, "uuid": go_on});
    let mut store = w.print(&[heard, ends("ok")]);
    store.new_run(S).unwrap();
    assert_eq!(given(&store, 2).len(), 0, "nothing is said again");
}

#[test]
fn a_cancelled_compaction_says_nothing_and_can_be_asked_for_again() {
    let w = World::new("cancelled");
    let begins = json!({"type": "system", "subtype": "status", "status": "compacting"});
    let ask = ends("<!-- compact: all -->");
    w.print(&[ask.clone()]);
    let store = w.print(&[begins.clone(), ends("")]);
    assert_eq!(given(&store, 1), ["/compact all"]);

    w.print(&[ask]);
    let mut store = w.print(&[begins, ends("")]);
    assert_eq!(given(&store, 1), ["/compact all", "/compact all"]);
    store.new_run(S).unwrap();
    assert_eq!(given(&store, 2).len(), 0, "the next run is not compacted");
}

#[test]
fn one_that_ended_before_it_was_compacted_is_compacted_in_the_next_run() {
    let w = World::new("ended");
    let mut store = w.print(&[ends("<!-- compact: all -->")]);
    store.new_run(S).unwrap();
    assert_eq!(given(&store, 2), ["/compact all"]);
}

#[test]
fn others_cannot_give_a_command() {
    let w = World::new("others");
    let mut store = w.print(&[]);
    store.say(S, "user", "/compact all").unwrap();
    assert!(given(&store, 1)[0].starts_with("<message from=\"user\">"));
}
