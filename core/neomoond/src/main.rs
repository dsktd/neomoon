use std::process::ExitCode;

use clap::Parser;
use clap::Subcommand;

#[derive(Parser)]
#[command(
    name = "neomoond",
    about = "Neomoon's daemon: the bus, and later the rest of the role side"
)]
struct Cli {
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// The bus door (what neom-msg runs)
    #[command(name = "msg")]
    Msg {
        #[command(subcommand)]
        cmd: neomoond::msg::Cmd,
    },

    /// The repair lease (what bin/neom-lease runs)
    #[command(name = "lease")]
    Lease {
        #[command(subcommand)]
        cmd: neomoond::lease::Cmd,
    },

    /// Work an update would kill, one line each; exit 1 when there is any (what claude-busy does)
    #[command(name = "busy")]
    Busy {
        /// `turns`: a session in the middle of a turn counts too
        #[arg(value_parser = ["turns"])]
        what: Option<String>,
    },

    /// The PermissionRequest hook: hook input on stdin, decision on stdout (what permission-hook.sh does).
    /// APPROVE_DIR, APPROVE_TIMEOUT, NEOMOON_IS_ROLE and NEOMOON_HEADLESS are read from the environment
    #[command(name = "approve")]
    Approve,

    /// One call into the Emacs API registry over the bus (exit 75: not serving)
    #[command(name = "rpc")]
    Rpc {
        #[command(subcommand)]
        cmd: neomoond::rpc::Cmd,
    },

    /// The Neomoon event log
    #[command(name = "events")]
    Events {
        #[command(subcommand)]
        cmd: neomoond::events::Cmd,
    },

    /// Where the user is: desk, mobile or away
    #[command(name = "presence")]
    Presence {
        #[command(subcommand)]
        cmd: neomoond::presence::Cmd,
    },

    /// The scheduler
    #[command(name = "sched")]
    Sched {
        #[command(subcommand)]
        cmd: neomoond::sched::Cmd,
    },

    /// A role's session: how its claude runs, starts, compacts, rotates and recycles
    #[command(name = "session")]
    Session {
        #[command(subcommand)]
        cmd: neomoond::session::Cmd,
    },

    /// The JSON Schema of a document
    #[command(name = "schema")]
    Schema { name: neomoond::session::SchemaName },

    /// The Stage's scene store
    #[command(name = "stage")]
    Stage {
        #[command(subcommand)]
        cmd: neomoond::stage::Cmd,
    },

    /// The durable list of running work
    #[command(name = "task")]
    Task {
        #[command(subcommand)]
        cmd: neomoond::task::Cmd,
    },

    /// askd, the host verifier of allows
    #[command(name = "ask")]
    Ask {
        #[command(subcommand)]
        cmd: neomoond::askd::Cmd,
    },
}

fn main() -> ExitCode {
    use neomoond::{askd, session, stage, task};
    match Cli::parse().command {
        Command::Msg { cmd } => neomoond::msg::run(cmd),
        Command::Lease { cmd } => neomoond::lease::run(cmd),
        Command::Busy { what } => neomoond::busy::run(what.is_some()),
        Command::Approve => neomoond::approve::run(),
        Command::Rpc { cmd } => neomoond::rpc::run(cmd),
        Command::Events { cmd } => neomoond::events::run(cmd),
        Command::Presence { cmd } => neomoond::presence::run(cmd),
        Command::Sched { cmd } => neomoond::sched::run(cmd),
        Command::Session { cmd } => neomoond::session::run(cmd),
        Command::Schema { name } => session::run(session::Cmd::Schema { name }),
        Command::Stage { cmd } => stage::run(cmd),
        Command::Task { cmd } => task::run(cmd),
        Command::Ask { cmd } => askd::run(cmd),
    }
}

#[cfg(test)]
mod test {
    #[test]
    fn the_command_tree_is_sound() {
        <super::Cli as clap::CommandFactory>::command().debug_assert();
    }

    /// The claude arguments of `relay` and `broker` reach their parsers as they were given.
    #[test]
    fn session_arguments_pass_through() {
        use clap::Parser;
        let words = ["claude", "--resume", "-p", "--", "x", "--y"];
        for verb in ["relay", "broker"] {
            let argv = ["neomoond", "session", verb].into_iter().chain(words);
            let super::Command::Session { cmd } = super::Cli::try_parse_from(argv).unwrap().command else {
                panic!("not a session");
            };
            let (neomoond::session::Cmd::Relay { args } | neomoond::session::Cmd::Broker { args }) = cmd else {
                panic!("not {verb}");
            };
            assert_eq!(args, words);
        }
    }
}
