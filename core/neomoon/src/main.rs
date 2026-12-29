//! `neomoon`: say, follow and status on a state directory, to try the library by hand.

use std::path::PathBuf;

use anyhow::Result;
use clap::Parser;
use clap::Subcommand;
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
