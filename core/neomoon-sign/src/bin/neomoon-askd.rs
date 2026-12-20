//! `neomoon-askd [<socket>]`: askd, the verifier of permission asks, under a name of its own for
//! the host's user unit `neomoon-ask`. It is the session daemon's `ask serve` (the same code,
//! `neomoon_core::askd`), shipped with the signer because both are the host half of an allow and
//! neither is in the image.

use std::process::ExitCode;

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.len() > 1 || args.first().is_some_and(|a| a.starts_with('-')) {
        eprintln!("usage: neomoon-askd [<socket>]");
        return ExitCode::from(2);
    }
    let socket = args.into_iter().next().map(Into::into);
    neomoon_core::askd::run(neomoon_core::askd::Cmd::Serve { socket })
}
