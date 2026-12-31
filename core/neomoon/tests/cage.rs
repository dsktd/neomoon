//! What the cage of claude's tools shows. A file of its own: a process that a test starts holds the locks of the tests
//! beside it for a moment.

use std::fs;

use neomoon::Mode;
use neomoon::Spec;
use neomoon::Store;
use serde_json::json;

/// Run with a bwrap that only says its arguments.
#[test]
fn the_cage_shows_the_folders_of_claudes_state_and_no_file() {
    let dir = std::env::temp_dir().join(format!("neomoon-cage-{}", std::process::id()));
    let _ = fs::remove_dir_all(&dir);
    let mut store = Store::open(&dir).unwrap();
    store.add_session("s1", "test").unwrap();
    let bwrap = dir.join("bwrap");
    fs::write(&bwrap, "#!/bin/sh\nprintf '%s\\n' \"$@\"\n").unwrap();
    fs::set_permissions(&bwrap, std::os::unix::fs::PermissionsExt::from_mode(0o755)).unwrap();
    let spec = json!({
        "role": "test", "model": "haiku", "home": "/w/home", "claude": "/opt/claude", "filter": "/w/filter",
        "limits": {"memory": "4G", "tasks": 512, "cpus": "0-1"},
        "tools": {"bwrap": bwrap, "pasta": "/bin/pasta", "sh": "/bin/sh", "cat": "/bin/cat"},
    });
    let spec = Spec::parse(&spec.to_string()).unwrap();
    store.command(&spec, "s1", Mode::Plain).unwrap();

    let state = dir.join("a state");
    let memory = state.join("projects/p/memory");
    fs::create_dir_all(&memory).unwrap();
    fs::create_dir(state.join("shell-snapshots")).unwrap();
    // a link that a tool left there before there was a cage
    std::os::unix::fs::symlink(".", state.join("link")).unwrap();
    for file in [".credentials.json", ".credentials.json.new", "new"] {
        fs::write(state.join(file), "made up").unwrap();
    }
    let said = std::process::Command::new("sh")
        .arg(dir.join("sessions/s1/cage"))
        .arg("the command")
        .env("CLAUDE_CONFIG_DIR", &state)
        .output()
        .unwrap();
    let said = String::from_utf8(said.stdout).unwrap();
    let args: Vec<String> = said.lines().map(str::to_owned).collect();

    let state = state.to_str().unwrap();
    let at = |run: &[&str]| {
        let found = args.windows(run.len()).position(|w| w == run);
        found.unwrap_or_else(|| panic!("{run:?}: {said}"))
    };
    let shown = |name: &str| {
        let folder = format!("{state}/{name}");
        at(&["--ro-bind-try", &folder, &folder])
    };
    // each mount covers the one before it
    assert!(at(&["--dev-bind", "/", "/"]) < at(&["--tmpfs", state]));
    assert!(at(&["--tmpfs", state]) < shown("shell-snapshots"));
    assert!(shown("projects") < at(&["--remount-ro", state]));
    // a link that a tool put into the memory would show claude its sign-in
    assert!(!args.iter().any(|a| a == "--bind"), "{said}");
    at(&["--tmpfs", "/tmp/cc-socks"]);
    assert!(said.ends_with("-c\nthe command\n"), "{said}");
    for hidden in ["credentials", "/new", "/link"] {
        assert!(!said.contains(hidden), "{hidden}: {said}");
    }
    fs::remove_dir_all(&dir).unwrap();
}
