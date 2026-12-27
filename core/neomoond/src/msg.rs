//! `neomoond msg send <to> <alarm> <msg> | tail <to> [n]`: the bus door that replaces the shell
//! homun-msg, byte for byte: the same line, stderr and exit codes. Lengths count bytes, as the
//! shell does in the containers' C locale.

use std::ffi::OsString;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::process::CommandExt;
use std::path::PathBuf;
use std::process::ExitCode;

use crate::env;
use crate::envelope::Legacy;
use crate::journal::Journal;

fn usage() -> ExitCode {
    eprintln!("usage: homun-msg send <to> <alarm> <msg> | tail <to>");
    ExitCode::from(2)
}

fn name_ok(name: &str) -> bool {
    !name.is_empty()
        && name
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_' || b == b'-')
}

/// The message as `tr -c '[:print:]' ' ' | cut -c1-500` left it: printable ASCII, 500 bytes.
fn clamp(msg: &[u8]) -> String {
    msg.iter()
        .take(500)
        .map(|b| {
            if (0x20..0x7f).contains(b) {
                *b as char
            } else {
                ' '
            }
        })
        .collect()
}

/// What to do on the bus.
#[derive(clap::Subcommand)]
pub enum Cmd {
    /// Append one message to <to>'s inbox
    Send {
        to: String,
        alarm: String,
        #[arg(allow_hyphen_values = true)]
        msg: OsString,
    },
    /// Print the last [n] (20) lines of <to>'s inbox
    Tail {
        to: String,
        #[arg(allow_hyphen_values = true)]
        n: Option<OsString>,
    },
}

/// Who gets what is sent to `to`: on a host without the manager's session (`speaker`: NEOMOON_SPEAKER, which the
/// launcher sets in every container there) the role in its place gets the manager's messages. None
/// when that role is the sender: its report to the manager has no reader.
fn reader(
    to: String,
    speaker: Option<String>,
    from: &str,
) -> Option<String> {
    match speaker {
        Some(speaker) if to == "manager" => (speaker != from).then_some(speaker),
        _ => Some(to),
    }
}

pub fn run(cmd: Cmd) -> ExitCode {
    let from = env("NEOMOON_ROLE")
        .or(env("CLAUDE_ROLE"))
        .unwrap_or("host".into());
    let to = match &cmd {
        Cmd::Tail { to, .. } => to.clone(),
        Cmd::Send { to, .. } => match reader(to.clone(), env("NEOMOON_SPEAKER"), &from) {
            Some(to) => to,
            None => return ExitCode::SUCCESS,
        },
    };
    if !name_ok(&to) {
        return usage();
    }
    let bus = env("NEOMOON_BUS").map(PathBuf::from).unwrap_or_else(|| {
        PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join("claude/.services/bus")
    });
    let dir = bus.join(&to);
    let (alarm, msg) = match cmd {
        Cmd::Tail { n, .. } => {
            let err = std::process::Command::new("tail")
                .arg("-n")
                .arg(n.filter(|n| !n.is_empty()).unwrap_or("20".into()))
                .arg(dir.join("inbox.jsonl"))
                .exec();
            eprintln!("homun-msg: {err}");
            return ExitCode::from(127);
        }
        Cmd::Send { alarm, msg, .. } => (alarm, msg),
    };
    if alarm.is_empty() || alarm.len() > 64 {
        return usage();
    }
    if std::fs::create_dir_all(&dir).is_err() {
        eprintln!("homun-msg: cannot create {}", dir.display());
        return ExitCode::SUCCESS;
    }
    let id = std::fs::read_to_string("/proc/sys/kernel/random/uuid")
        .map(|id| id.trim().to_string())
        .unwrap_or_else(|_| format!("{}", chrono::Utc::now().timestamp_nanos_opt().unwrap_or(0)));
    let line = Legacy {
        id,
        ts: Some(chrono::Utc::now().timestamp().to_string()),
        from: Some(from),
        to: Some(to.clone()),
        alarm,
        msg: clamp(msg.as_bytes()),
        via: env("NEOMOON_VIA").filter(|via| name_ok(via)),
    }
    .line();
    if line.len() >= 4000 {
        eprintln!("homun-msg: message over 4 KiB, dropped");
        return ExitCode::SUCCESS;
    }
    if Journal::inbox(dir).append(&line).is_err() {
        eprintln!("homun-msg: could not deliver to {to}");
    }

    ExitCode::SUCCESS
}

#[cfg(test)]
mod test {
    use super::*;

    #[test]
    fn test_reader_without_a_manager() {
        let mechanic = || Some("mechanic".to_string());
        assert_eq!(reader("manager".into(), None, "host").unwrap(), "manager");
        assert_eq!(reader("manager".into(), mechanic(), "services").unwrap(), "mechanic");
        assert_eq!(reader("user".into(), mechanic(), "services").unwrap(), "user");
        assert_eq!(reader("manager".into(), mechanic(), "mechanic"), None);
    }

    #[test]
    fn test_clamp() {
        assert!(clamp(b"a\tb\n\x7f\xc3\xa9") == "a b    ");
        assert!(clamp(&[b'y'; 900]).len() == 500);
    }
}
