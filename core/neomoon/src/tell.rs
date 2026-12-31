//! What Neomoon itself has to report: to the session that is told, and a failure to a file and the desktop too.

use std::fs::OpenOptions;
use std::io::Write;
use std::path::Path;
use std::process::Command;
use std::process::Stdio;

use anyhow::Context;

use crate::Store;

/// Say `text` to `session` of the state directory `dir`, or not at all: for what is no failure.
pub fn mention(
    dir: &Path,
    session: Option<&str>,
    sender: &str,
    text: &str,
) -> anyhow::Result<()> {
    eprintln!("{text}");
    let session = session.context("no session to tell")?;
    Store::open(dir)?.say(session, sender, text)?;
    Ok(())
}

/// As `mention`, for a failure: also kept in `starter-failure` there and shown as a desktop notification, as the
/// session may be what the failure stopped. Never waits for the desktop.
pub fn tell(
    dir: &Path,
    session: Option<&str>,
    sender: &str,
    text: &str,
) {
    if let Err(e) = mention(dir, session, sender, text) {
        eprintln!("not told: {e:#}");
    }
    let written = OpenOptions::new()
        .append(true)
        .create(true)
        .open(dir.join("starter-failure"))
        .and_then(|mut file| writeln!(file, "{text}"));
    if let Err(e) = written {
        eprintln!("starter-failure: {e}");
    }
    notify(text);
}

fn notify(text: &str) {
    // busctl, as it is where systemd is; `--` as the last argument begins with a dash
    let child = Command::new("busctl")
        .args(["--user", "--timeout=5", "--", "call"])
        .args([
            "org.freedesktop.Notifications",
            "/org/freedesktop/Notifications",
            "org.freedesktop.Notifications",
            "Notify",
            "susssasa{sv}i",
        ])
        // program, replaces, icon, summary, body, no actions, no hints, the server's expiry
        .args(["Neomoon", "0", "", "Neomoon", text, "0", "0", "-1"])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .spawn();
    match child {
        // waited for beside the caller, so that no zombie is left
        Ok(mut child) => {
            std::thread::spawn(move || child.wait());
        }
        Err(e) => eprintln!("busctl: {e}"),
    }
}
