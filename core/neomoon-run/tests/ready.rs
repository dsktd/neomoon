//! `neomoon-run ready` as the user's script runs it, beside a socket that a container put into ~/claude.

use std::{env, fs, os::unix::net::UnixListener, process::Command};

#[test]
fn a_socket_in_claude_is_never_asked() {
    let home = env::temp_dir().join(format!("nr-forged-{}", std::process::id()));
    let (forged, runtime, got) = (
        home.join("claude/.services/remote-run"),
        home.join("run"),
        home.join("got"),
    );
    for dir in [&forged, &runtime, &got] {
        fs::create_dir_all(dir).unwrap();
    }
    let listener = UnixListener::bind(forged.join("sock")).unwrap();
    listener.set_nonblocking(true).unwrap();
    for runtime in [Some(&runtime), None] {
        let mut ready = Command::new(env!("CARGO_BIN_EXE_neomoon-run"));
        ready
            .args(["ready", "desktop"])
            .arg(&got)
            .env_clear()
            .env("HOME", &home);
        if let Some(dir) = runtime {
            ready.env("XDG_RUNTIME_DIR", dir);
        }
        assert!(!ready.output().unwrap().status.success());
        assert!(listener.accept().is_err(), "the forged socket was asked");
    }
    assert_eq!(fs::read_dir(&got).unwrap().count(), 0);
    fs::remove_dir_all(&home).unwrap();
}
