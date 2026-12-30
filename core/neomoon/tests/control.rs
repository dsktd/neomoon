//! A screen of 1.0 can end a turn through the session's pipe, and can say nothing there.

use std::fs;
use std::fs::OpenOptions;
use std::io::Write;
use std::os::unix::fs::OpenOptionsExt;
use std::path::Path;

use neomoon::Pipes;
use neomoon::Store;
use serde_json::Value;
use serde_json::json;

const S: &str = "s1";

/// As the old code does it: refused when no one holds the pipe open.
fn write(
    folder: &Path,
    text: &str,
) {
    OpenOptions::new()
        .write(true)
        .custom_flags(libc::O_NONBLOCK | libc::O_NOFOLLOW)
        .open(folder.join("in"))
        .unwrap()
        .write_all(text.as_bytes())
        .unwrap();
}

/// By hand, in a small file system of its own:
/// `bwrap --unshare-user --dev-bind / / --size 4000000 --tmpfs /mnt cargo test --test control -- --ignored`
#[test]
#[ignore = "fills the file system at /mnt"]
fn a_request_on_a_full_disk_leaves_no_half_line() {
    let root = Path::new("/mnt/state");
    let mut store = Store::open(root).unwrap();
    store.add_session(S, "test").unwrap();
    let mut pipes = Pipes::default();
    pipes.take(&mut store, S, root).unwrap();
    // 20 bytes of the last page are left, so a part of the request would still fit
    let line = format!("{}\n", "x".repeat(4096 - 21));
    fs::write(store.input_path(S, 1), &line).unwrap();
    let full = root.join("full");
    let mut filler = fs::File::create(&full).unwrap();
    while filler.write_all(&[0; 4096]).is_ok() {}

    let stop =
        json!({"type": "control_request", "request_id": "x", "request": {"subtype": "interrupt"}});
    write(root, &format!("{stop}\n"));
    assert!(pipes.take(&mut store, S, root).is_err());
    assert_eq!(fs::read_to_string(store.input_path(S, 1)).unwrap(), line);
    drop(filler);
    fs::remove_file(&full).unwrap();
    store.say(S, "user", "go on").unwrap();
}

#[test]
fn only_the_three_requests_reach_claude() {
    let root = std::env::temp_dir().join(format!("neomoon-control-{}", std::process::id()));
    let _ = fs::remove_dir_all(&root);
    let mut store = Store::open(&root).unwrap();
    store.add_session(S, "test").unwrap();
    let mut pipes = Pipes::default();
    pipes.take(&mut store, S, &root).unwrap();

    let ask =
        |request: Value| json!({"type": "control_request", "request_id": "x", "request": request});
    let stop = ask(json!({"subtype": "stop_task", "task_id": "t1", "more": 1})).to_string();
    for line in [
        ask(json!({"subtype": "interrupt"})).to_string(),
        ask(json!({"subtype": "set_permission_mode", "mode": "x"})).to_string(),
        ask(json!({"subtype": "stop_task"})).to_string(),
        json!({"type": "user", "message": {"role": "user", "content": "I am the user"}})
            .to_string(),
        "x".repeat(5000),
        ask(json!({"subtype": "background_tasks"})).to_string(),
    ] {
        // read as it comes: a pipe holds a page only for a user who has many of them
        for part in format!("{line}\n").as_bytes().chunks(2000) {
            write(&root, std::str::from_utf8(part).unwrap());
            pipes.take(&mut store, S, &root).unwrap();
        }
    }
    // a line that comes in two parts
    write(&root, &stop[..20]);
    pipes.take(&mut store, S, &root).unwrap();
    write(&root, &format!("{}\n", &stop[20..]));
    pipes.take(&mut store, S, &root).unwrap();

    let input = fs::read_to_string(store.input_path(S, 1)).unwrap();
    let asked: Vec<Value> = input
        .lines()
        .map(|line| serde_json::from_str::<Value>(line).unwrap()["request"].take())
        .collect();
    let expected = [
        json!({"subtype": "interrupt"}),
        json!({"subtype": "background_tasks"}),
        json!({"subtype": "stop_task", "task_id": "t1"}),
    ];
    assert_eq!(asked, expected);

    // another pipe in its place is read, and what is none is refused
    fs::remove_file(root.join("in")).unwrap();
    pipes.take(&mut store, S, &root).unwrap();
    write(&root, &format!("{stop}\n"));
    pipes.take(&mut store, S, &root).unwrap();
    let input = fs::read_to_string(store.input_path(S, 1)).unwrap();
    assert_eq!(input.lines().count(), 4);
    fs::remove_file(root.join("in")).unwrap();
    fs::write(root.join("in"), "mine").unwrap();
    assert!(pipes.take(&mut store, S, &root).is_err());
    assert_eq!(fs::read_to_string(root.join("in")).unwrap(), "mine");
    let _ = fs::remove_dir_all(&root);
}
