//! What claude says of the plan's limits reaches the file that usage-db reads, once.

use std::fs;
use std::fs::OpenOptions;
use std::io::Write;
use std::os::unix::fs::symlink;
use std::path::Path;

use neomoon::Store;
use serde_json::Value;
use serde_json::json;

const S: &str = "s1";
const ID: &str = "984b2450-659e-4dea-b885-e9222d3e6f8d";

fn event(windows: Value) -> String {
    json!({"type": "rate_limit_event", "session_id": ID,
        "rate_limit_info": {"status": "allowed", "unifiedWindows": windows}})
    .to_string()
        + "\n"
}

fn print(
    store: &Store,
    text: &str,
) {
    let mut file = OpenOptions::new()
        .append(true)
        .open(store.journal_path(S, 1))
        .unwrap();
    file.write_all(text.as_bytes()).unwrap();
}

fn samples(home: &Path) -> Vec<Value> {
    let text = fs::read_to_string(home.join(".claude/usage.jsonl")).unwrap_or_default();
    let lines = text
        .lines()
        .map(|l| serde_json::from_str::<Value>(l).unwrap());
    lines
        .map(|mut line| {
            assert!(line.as_object_mut().unwrap().remove("ts").unwrap().is_u64());
            line
        })
        .collect()
}

#[test]
fn a_limit_is_written_once_as_percent_and_through_no_link() {
    let root = std::env::temp_dir().join(format!("neomoon-usage-{}", std::process::id()));
    let _ = fs::remove_dir_all(&root);
    let (home, away) = (root.join("home"), root.join("away"));
    fs::create_dir_all(&home).unwrap();
    fs::create_dir_all(&away).unwrap();
    let mut store = Store::open(&root.join("state")).unwrap();
    store.add_session(S, "test").unwrap();

    print(
        &store,
        &event(json!({"seven_day": {"utilization": 0.07, "resetsAt": 1799236800}})),
    );
    // a window without a number says nothing, and an event without any is no sample
    print(&store, &event(json!({"five_hour": {"resetsAt": 1}})));
    store.follow(S).unwrap();
    store.write_usage(S, &home).unwrap();
    let week = json!({"session_id": ID, "seven_day_used": 7.0, "seven_day_resets_at": 1799236800});
    assert_eq!(samples(&home), std::slice::from_ref(&week));

    // another program, or this one started again
    let mut store = Store::open(&root.join("state")).unwrap();
    store.follow(S).unwrap();
    store.write_usage(S, &home).unwrap();
    assert_eq!(samples(&home), [week]);

    // what a run left unread is taken when the next one begins
    print(&store, &event(json!({"five_hour": {"utilization": 0.83}})));
    store.new_run(S).unwrap();
    store.write_usage(S, &home).unwrap();
    assert_eq!(
        samples(&home)[1],
        json!({"session_id": ID, "five_hour_used": 83.0})
    );

    // the role can put links in its home
    let limit = event(json!({"seven_day": {"utilization": 0.5}}));
    fs::remove_dir_all(home.join(".claude")).unwrap();
    symlink(&away, home.join(".claude")).unwrap();
    let mut file = OpenOptions::new()
        .append(true)
        .open(store.journal_path(S, 2))
        .unwrap();
    file.write_all(limit.as_bytes()).unwrap();
    store.follow(S).unwrap();
    assert!(store.write_usage(S, &home).is_err());
    assert!(!away.join("usage.jsonl").exists());

    fs::remove_file(home.join(".claude")).unwrap();
    fs::create_dir(home.join(".claude")).unwrap();
    symlink(away.join("file"), home.join(".claude/usage.jsonl")).unwrap();
    file.write_all(limit.as_bytes()).unwrap();
    store.follow(S).unwrap();
    assert!(store.write_usage(S, &home).is_err());
    assert!(!away.join("file").exists());
    let _ = fs::remove_dir_all(&root);
}
