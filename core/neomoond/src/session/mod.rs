//! `neomoond session`: how a role's claude runs, started, compacted, rotated and recycled, for both
//! kinds of session. It replaces four scripts of `container/`, one verb each, with the same files,
//! markers and environment, so a role switches between them by `session.impl` alone:
//!
//! - `broker <dir> [claude args]`: a headless `claude -p` on stream-json (container/session-broker)
//! - `relay <cmd> [args]`: an interactive claude on a pty that types `/compact` when the user's
//!   Emacs asks (container/compact-relay)
//! - `rotate plan|start ...`: a fresh session seeded from an outgrown transcript
//!   (container/session-rotate)
//! - `recycle <role> [idle [min]]`: end an idle side role's claude so it starts fresh
//!   (container/role-recycle)

pub mod broker;
pub mod caps;
pub mod docs;
pub mod effort;
pub mod past;
pub mod recycle;
pub mod relay;
pub mod rotate;
pub mod safe;
pub mod shim;
pub mod state;
pub mod text;
pub mod trouble;

use std::fs;
use std::io::Read;
use std::process::ExitCode;

/// Start, compact, rotate and recycle a role's session.
#[derive(clap::Subcommand)]
pub enum Cmd {
    /// A headless claude -p on stream-json, restarted on exit: broker <dir> [claude args...]
    Broker {
        #[arg(trailing_var_arg = true, allow_hyphen_values = true)]
        args: Vec<String>,
    },
    /// An interactive claude on a pty, /compact typed for Emacs: relay <cmd> [args...]
    Relay {
        #[arg(trailing_var_arg = true, allow_hyphen_values = true)]
        args: Vec<String>,
    },
    /// Rotate a role onto a fresh session when its transcript outgrew: `plan [<session>]
    /// [transcript <file>] [threshold <mb>] [turns <n>] [show]` is the dry run, `start <session>`
    /// seeds and pins a new one
    Rotate {
        #[arg(trailing_var_arg = true, allow_hyphen_values = true)]
        args: Vec<String>,
    },
    /// End an idle side role's claude so its next start is fresh: recycle <role> [idle [min]]
    Recycle {
        #[arg(trailing_var_arg = true, allow_hyphen_values = true)]
        args: Vec<String>,
    },
    /// Serve the tasks and inbox documents on <dir>/<name>.sock (shim form, read only)
    Docs {
        #[arg(trailing_var_arg = true, allow_hyphen_values = true)]
        args: Vec<String>,
    },
    /// Serve a role's shim.sock read only by following its journal (no broker needed):
    /// follow <role> [<stream dir>]
    Follow {
        #[arg(trailing_var_arg = true, allow_hyphen_values = true)]
        args: Vec<String>,
    },
    /// Print a broker's shim socket as JSON lines: tap <role|socket> [verify [<s>]]
    Tap {
        #[arg(trailing_var_arg = true, allow_hyphen_values = true)]
        args: Vec<String>,
    },
    /// Send one input op and print its ack: op <role|socket> say <text>|interrupt|background|
    /// stop <agent>|rewind <block>|approve <id>|deny <id> [<msg>]
    Op {
        #[arg(trailing_var_arg = true, allow_hyphen_values = true)]
        args: Vec<String>,
    },
    /// The JSON Schema of a document
    Schema { name: SchemaName },
}

#[derive(Clone, clap::ValueEnum)]
pub enum SchemaName {
    Session,
}

pub fn run(cmd: Cmd) -> ExitCode {
    match cmd {
        Cmd::Broker { args } => broker::main(&args),
        Cmd::Relay { args } => relay::main(&args),
        Cmd::Rotate { args } => rotate::main(&args),
        Cmd::Recycle { args } => recycle::main(&args),
        Cmd::Docs { args } => docs::main(&args),
        Cmd::Follow { args } => shim::follow(&args),
        Cmd::Tap { args } => shim::tap(&args),
        Cmd::Op { args } => shim::op(&args),
        Cmd::Schema { name: SchemaName::Session } => {
            println!("{}", serde_json::to_string_pretty(&state::schema()).unwrap_or_default());
            ExitCode::SUCCESS
        }
    }
}

/// Replace `path` atomically without following a symlink.
pub use safe::write_atomic;
pub use safe::write_atomic_mode;

/// A random (version 4) UUID, as Python's uuid4 prints it.
pub fn uuid4() -> String {
    let mut b = [0u8; 16];
    if fs::File::open("/dev/urandom")
        .and_then(|mut f| f.read_exact(&mut b))
        .is_err()
    {
        let t = crate::clock::since_epoch().as_nanos()
            ^ u128::from(std::process::id()) << 64;
        b = t.to_le_bytes();
    }
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    let h: String = b.iter().map(|x| format!("{x:02x}")).collect();
    format!(
        "{}-{}-{}-{}-{}",
        &h[..8],
        &h[8..12],
        &h[12..16],
        &h[16..20],
        &h[20..]
    )
}

pub use crate::clock::secs_f64 as now;

pub fn home() -> std::path::PathBuf {
    std::env::var_os("HOME").unwrap_or_default().into()
}

/// The first `n` characters of `s`.
pub fn cut(
    s: &str,
    n: usize,
) -> &str {
    s.char_indices().nth(n).map_or(s, |(i, _)| &s[..i])
}
