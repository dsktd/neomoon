//! What a start removes from the memory. A file of its own, as cage.rs is.

use std::fs;
use std::os::unix::fs::symlink;
use std::process::Command;

use neomoon::Mode;
use neomoon::Spec;
use serde_json::json;

/// The lines that run before claude, without those for its input.
#[test]
fn a_start_removes_only_the_links_that_may_lead_to_claudes_own_files() {
    let dir = std::env::temp_dir().join(format!("neomoon-memory-{}", std::process::id()));
    let _ = fs::remove_dir_all(&dir);
    let memory = dir.join("state/projects/p/memory");
    fs::create_dir_all(&memory).unwrap();
    let dir = dir.canonicalize().unwrap();
    let files = [
        dir.join("state/.credentials.json"),
        dir.join("note.md"),
        memory.join("real.md"),
    ];
    for file in &files {
        fs::write(file, "made up").unwrap();
    }
    for (name, to) in [
        ("MEMORY.md", "../../../.credentials.json"),
        ("folder", "../../.."),
        ("through", "folder/.credentials.json"),
        // no such thread yet: it leads there once claude has it
        ("later", "/proc/self/task/1/cwd/.credentials.json"),
        ("beside", "real.md"),
        ("outside", "../../../../note.md"),
        ("gone", "/nowhere/at/all.md"),
    ] {
        symlink(to, memory.join(name)).unwrap();
    }
    let spec = json!({
        "role": "test", "model": "haiku", "home": "/w/home", "claude": "/opt/claude", "filter": "/w/filter",
        "limits": {"memory": "4G", "tasks": 512, "cpus": "0-1"},
        "tools": {"bwrap": "/b/bwrap", "pasta": "/bin/pasta", "sh": "/bin/sh", "cat": "/bin/cat"},
    });
    let spec = Spec::parse(&spec.to_string()).unwrap();
    let args = spec.args(Mode::Plain, "u", "/s/1.input", "/s/1.journal", None);
    let feed = args.iter().find(|a| a.contains("mkfifo")).unwrap();
    let lines: Vec<&str> = feed
        .lines()
        .filter(|line| line.starts_with("s=") || line.starts_with("for l "))
        .collect();
    let done = Command::new("sh")
        .args(["-c", &lines.join("\n")])
        .env("CLAUDE_CONFIG_DIR", dir.join("state"))
        .env("HOME", &dir)
        .status()
        .unwrap();
    assert!(done.success());

    let mut left: Vec<String> = fs::read_dir(&memory)
        .unwrap()
        .map(|entry| entry.unwrap().file_name().into_string().unwrap())
        .collect();
    left.sort();
    assert_eq!(left, ["beside", "folder", "gone", "outside", "real.md"]);
    assert!(files.iter().all(|file| file.exists()));
    fs::remove_dir_all(&dir).unwrap();
}
