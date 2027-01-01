//! `neomoon`: say, follow, status, start and stop on a state directory, to try the library by
//! hand; `serve` and `check`, which the starter runs.

use std::os::unix::process::CommandExt;
use std::path::PathBuf;
use std::process::Command as Process;

use anyhow::Result;
use clap::Parser;
use clap::Subcommand;
use neomoon::Grant;
use neomoon::Mode;
use neomoon::Store;
use neomoon::Watch;

#[derive(Parser)]
struct Cli {
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// Store a message and append it to the session's input file; the session is made if new.
    Say {
        dir: PathBuf,
        session: String,
        text: String,
        /// The sender named in the envelope.
        #[arg(long, default_value = "user")]
        from: String,
        /// The role of a new session.
        #[arg(long, default_value = "test")]
        role: String,
    },
    /// Read the session's journal as it grows.
    Follow { dir: PathBuf, session: String },
    /// Sessions and their messages.
    Status { dir: PathBuf },
    /// Follow every session, keep the wanted ones running and answer on the socket, until SIGTERM.
    Serve { dir: PathBuf },
    /// Whether this version can do its work on this state directory.
    Check { dir: PathBuf },
    /// The next run goes on with this claude conversation; the session is made if new.
    Adopt {
        dir: PathBuf,
        session: String,
        id: String,
        /// The role of a new session.
        #[arg(long, default_value = "test")]
        role: String,
    },
    /// Start claude in a sandbox on a new run of the session. From then on it is wanted: `serve`
    /// starts it again when it ends, until `stop`.
    Start {
        dir: PathBuf,
        session: String,
        /// The role's spec, a JSON file.
        spec: PathBuf,
        /// A spec that takes the place of `spec` once it is accepted, and of a unit that is alive. A refused one
        /// changes nothing.
        #[arg(long)]
        new: Option<PathBuf>,
        /// No systemd and no pasta, for a container: stays until claude ends.
        #[arg(long)]
        plain: bool,
    },
    /// End the session's run, for good.
    Stop { dir: PathBuf, session: String },
    /// The places of agents in Pueue.
    #[command(subcommand)]
    Place(Place),
    /// What the user gives a role beside its spec (`neom mount`).
    #[command(subcommand)]
    Grant(GrantVerb),
    /// Sign the role in, once: `claude auth login` in its sandbox, kept in the spec's `home`.
    Login {
        dir: PathBuf,
        spec: PathBuf,
        #[arg(long)]
        plain: bool,
    },
}

#[derive(Subcommand)]
enum GrantVerb {
    /// Give the role of this spec a folder or file, from its next start on.
    Add {
        dir: PathBuf,
        spec: PathBuf,
        path: String,
        #[arg(long)]
        rw: bool,
        /// Seconds since 1970.
        #[arg(long)]
        until: Option<i64>,
    },
    /// Take it back.
    Del {
        dir: PathBuf,
        role: String,
        path: String,
    },
    /// All of them, as JSON.
    Show { dir: PathBuf },
}

#[derive(Subcommand)]
enum Place {
    /// What Pueue runs for an agent at work: waits until it is over, and starts and stops nothing.
    Run { dir: PathBuf, key: i64 },
}

fn mode(plain: bool) -> Mode {
    if plain { Mode::Plain } else { Mode::Unit }
}

fn main() -> Result<()> {
    match Cli::parse().command {
        Command::Say {
            dir,
            session,
            text,
            from,
            role,
        } => {
            let mut store = Store::open(&dir)?;
            store.add_session(&session, &role)?;
            let uuid = store.say(&session, &from, &text)?;
            println!(
                "{uuid} {}",
                store.input_path(&session, store.run(&session)?).display()
            );
        }
        Command::Follow { dir, session } => follow(Store::open(&dir)?, &session)?,
        Command::Adopt {
            dir,
            session,
            id,
            role,
        } => Store::open(&dir)?.adopt(&session, &role, &id)?,
        Command::Start {
            dir,
            session,
            spec,
            new,
            plain,
        } => Store::open(&dir)?.start(&session, &spec, new.as_deref(), mode(plain))?,
        Command::Stop { dir, session } => Store::open(&dir)?.stop(&session)?,
        Command::Place(Place::Run { dir, key }) => Store::open(&dir)?.place(key)?,
        Command::Grant(GrantVerb::Add {
            dir,
            spec,
            path,
            rw,
            until,
        }) => Store::open(&dir)?.grant_now(&spec, &Grant { path, rw, until })?,
        Command::Grant(GrantVerb::Del { dir, role, path }) => {
            Store::open(&dir)?.ungrant(&role, &path)?;
        }
        Command::Grant(GrantVerb::Show { dir }) => {
            println!(
                "{}",
                serde_json::to_string(&Store::open(&dir)?.grants_now()?)?
            );
        }
        Command::Login { dir, spec, plain } => {
            let store = Store::open(&dir)?;
            let args = store.login_command(&store.load_spec(&spec)?, mode(plain))?;
            return Err(Process::new(&args[0]).args(&args[1..]).exec().into());
        }
        Command::Serve { dir } => neomoon::serve(&dir)?,
        Command::Check { dir } => {
            let mut ok = true;
            for (name, result) in neomoon::checks(&dir) {
                if let Err(e) = result {
                    eprintln!("{name}: {e:#}");
                    ok = false;
                }
            }
            if !ok {
                std::process::exit(1);
            }
        }
        Command::Status { dir } => {
            let store = Store::open(&dir)?;
            for s in store.sessions()? {
                println!(
                    "{} role={} state={} run={} read={}",
                    s.id, s.role, s.state, s.run, s.journal_read
                );
                for m in store.messages(&s.id)? {
                    println!(
                        "  {} {} run={} from={} {:?}",
                        m.uuid, m.state, m.run, m.sender, m.text
                    );
                }
            }
        }
    }
    Ok(())
}

fn follow(
    mut store: Store,
    session: &str,
) -> Result<()> {
    store.run(session)?;
    let mut watch = Watch::new(&store.session_dir(session))?;
    loop {
        // finishes what a killed `say` left
        if let Err(e) = store.flush(session) {
            eprintln!("{e:#}");
        }
        let followed = store.follow(session)?;
        if followed.lines > 0 {
            println!(
                "{} lines, confirmed {:?}",
                followed.lines, followed.confirmed
            );
        }
        watch.wait()?;
    }
}
