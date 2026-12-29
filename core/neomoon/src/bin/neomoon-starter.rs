//! `neomoon-starter`: keeps the newest good generation running. It changes rarely, so of the
//! library it uses only the socket, a few system calls, and `say` to tell of a failure.

use std::collections::BTreeMap;
use std::collections::BTreeSet;
use std::fs;
use std::fs::File;
use std::fs::OpenOptions;
use std::io;
use std::io::Read;
use std::io::Write;
use std::os::fd::AsRawFd;
use std::os::fd::FromRawFd;
use std::os::unix::net::UnixListener;
use std::os::unix::net::UnixStream;
use std::os::unix::process::CommandExt;
use std::path::Path;
use std::path::PathBuf;
use std::process::Child;
use std::process::Command;
use std::process::Stdio;
use std::time::Duration;
use std::time::Instant;
use std::time::SystemTime;
use std::time::UNIX_EPOCH;

use anyhow::Context;
use anyhow::Result;
use clap::Parser;
use neomoon::Store;
use neomoon::Watch;
use neomoon::sys;
use serde_json::Map;
use serde_json::Value;
use serde_json::json;

/// The first good answer must come within this time, and each later one.
const HEALTH_MS: u64 = 20_000;
/// The time between two questions.
const EVERY_MS: u64 = 10_000;
/// How long after a start it is asked. One that was good all that time has proved good.
const WATCHED_MS: u64 = 600_000;
/// `check` of a new generation must end within this time.
const CHECK_MS: u64 = 60_000;
/// From SIGTERM to SIGKILL.
const KILL_MS: u64 = 10_000;
/// The first delay before a proved one is started again; it doubles each time.
const DELAY_MS: u64 = 1_000;
/// So many failures of a proved one within `WINDOW_MS` mark it bad.
const FAILURES: usize = 3;
const WINDOW_MS: u64 = 600_000;
/// Before the first good answer: the time to the next question.
const AGAIN: Duration = Duration::from_millis(200);

#[derive(Parser)]
struct Cli {
    generations: PathBuf,
    state: PathBuf,
    /// The session that is told when a generation is marked bad.
    #[arg(long)]
    tell: Option<String>,
    #[arg(long, hide = true, default_value_t = HEALTH_MS)]
    health_ms: u64,
    #[arg(long, hide = true, default_value_t = EVERY_MS)]
    every_ms: u64,
    #[arg(long, hide = true, default_value_t = WATCHED_MS)]
    watched_ms: u64,
    #[arg(long, hide = true, default_value_t = CHECK_MS)]
    check_ms: u64,
    #[arg(long, hide = true, default_value_t = KILL_MS)]
    kill_ms: u64,
    #[arg(long, hide = true, default_value_t = DELAY_MS)]
    delay_ms: u64,
    #[arg(long, hide = true, default_value_t = WINDOW_MS)]
    window_ms: u64,
}

fn ms(n: u64) -> Duration {
    Duration::from_millis(n)
}

/// A question on the way.
struct Ask {
    stream: UnixStream,
    got: Vec<u8>,
    until: Instant,
}

struct Running {
    n: u64,
    child: Child,
    since: Instant,
    /// It has answered well once.
    good: bool,
    /// The time of watching is over: no more questions.
    done: bool,
    ask: Option<Ask>,
    next: Instant,
}

/// `check` of a generation that is to replace the running one.
struct Check {
    n: u64,
    path: PathBuf,
    child: Child,
    until: Instant,
}

struct Starter {
    cli: Cli,
    socket: PathBuf,
    bad: Map<String, Value>,
    proved: BTreeSet<u64>,
    /// When each proved one failed.
    failures: BTreeMap<u64, Vec<Instant>>,
    run: Option<Running>,
    check: Option<Check>,
    /// Not to be started before that time.
    wait: Option<(u64, Instant)>,
    /// It was said that there is nothing to run.
    told_empty: bool,
}

/// The socket at descriptor 3, where the child gets it, so that nothing else opened here is there.
fn at_fd3(listener: UnixListener) -> Result<UnixListener> {
    if listener.as_raw_fd() == 3 {
        return Ok(listener);
    }
    // SAFETY: no pointers; nothing of this program is at 3 yet
    if unsafe { libc::dup3(listener.as_raw_fd(), 3, libc::O_CLOEXEC) } < 0 {
        return Err(io::Error::last_os_error().into());
    }
    // SAFETY: a new descriptor that nothing else owns
    Ok(unsafe { UnixListener::from_raw_fd(3) })
}

/// Start in a group of its own, which dies with this program. With `socket` it keeps descriptor 3.
fn spawn(
    command: &mut Command,
    socket: bool,
) -> io::Result<Child> {
    command.process_group(0).stdin(Stdio::null());
    // SAFETY: only async-signal-safe calls, on values of the closure's own
    unsafe {
        command.pre_exec(move || {
            // the signals blocked here would stay blocked in the child
            let mut set: libc::sigset_t = std::mem::zeroed();
            libc::sigemptyset(&mut set);
            if libc::sigprocmask(libc::SIG_SETMASK, &set, std::ptr::null_mut()) != 0
                || libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGTERM as libc::c_ulong) != 0
                || socket && libc::fcntl(3, libc::F_SETFD, 0) != 0
            {
                return Err(io::Error::last_os_error());
            }
            Ok(())
        })
    };
    command.spawn()
}

/// End a child and all of its group: SIGTERM, then SIGKILL after `limit`.
fn end(
    child: &mut Child,
    limit: Duration,
) {
    let group = -(child.id() as libc::pid_t);
    let until = Instant::now() + limit;
    if matches!(child.try_wait(), Ok(None)) {
        // SAFETY: no pointers
        unsafe { libc::kill(group, libc::SIGTERM) };
        while matches!(child.try_wait(), Ok(None)) && Instant::now() < until {
            std::thread::sleep(ms(10));
        }
    }
    // SAFETY: no pointers
    unsafe { libc::kill(group, libc::SIGKILL) };
    let _ = child.wait();
}

fn ask(socket: &Path) -> io::Result<UnixStream> {
    let mut stream = UnixStream::connect(socket)?;
    stream.write_all(b"{\"ask\":\"health\"}\n")?;
    stream.set_nonblocking(true)?;
    Ok(stream)
}

/// What the answer says, once it is there.
fn answer(ask: &mut Ask) -> Option<Result<(), String>> {
    let mut buffer = [0u8; 1024];
    loop {
        match ask.stream.read(&mut buffer) {
            Ok(0) => return Some(Err("closed without an answer".into())),
            Ok(n) => ask.got.extend_from_slice(&buffer[..n]),
            Err(e) if e.kind() == io::ErrorKind::WouldBlock => return None,
            Err(e) => return Some(Err(e.to_string())),
        }
        if ask.got.ends_with(b"\n") {
            let reply: Value = serde_json::from_slice(&ask.got).unwrap_or_default();
            if reply["ok"] == true {
                return Some(Ok(()));
            }
            let failed: Vec<String> = reply["checks"]
                .as_object()
                .into_iter()
                .flatten()
                .filter(|(_, check)| check["ok"] != true)
                .map(|(name, check)| format!("{name}: {}", check["reason"]))
                .collect();
            return Some(Err(format!("unhealthy {}", failed.join(", "))));
        }
    }
}

impl Starter {
    /// The highest number that is not bad.
    fn newest(&self) -> Option<(u64, PathBuf)> {
        fs::read_dir(&self.cli.generations)
            .ok()?
            .flatten()
            .filter_map(|entry| {
                let name = entry.file_name().into_string().ok()?;
                let digits = name.bytes().all(|b| b.is_ascii_digit());
                let n: u64 = name.parse().ok().filter(|_| digits)?;
                Some((n, entry.path()))
            })
            .filter(|(n, path)| !self.bad.contains_key(&n.to_string()) && path.is_dir())
            .max()
    }

    fn tell(
        &self,
        text: &str,
    ) {
        eprintln!("{text}");
        let said = self
            .cli
            .tell
            .as_ref()
            .context("no session to tell")
            .and_then(|session| Store::open(&self.cli.state)?.say(session, "starter", text));
        let Err(e) = said else {
            return;
        };
        eprintln!("not told: {e:#}");
        let written = OpenOptions::new()
            .append(true)
            .create(true)
            .open(self.cli.state.join("starter-failure"))
            .and_then(|mut file| writeln!(file, "{text}"));
        if let Err(e) = written {
            eprintln!("starter-failure: {e}");
        }
    }

    fn write_bad(&self) -> io::Result<()> {
        let new = self.cli.generations.join("bad.json.new");
        let mut file = File::create(&new)?;
        writeln!(file, "{}", Value::Object(self.bad.clone()))?;
        file.sync_all()?;
        fs::rename(&new, self.cli.generations.join("bad.json"))?;
        File::open(&self.cli.generations)?.sync_all()
    }

    fn mark_bad(
        &mut self,
        n: u64,
        reason: &str,
    ) {
        let time = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0, |t| t.as_secs());
        self.bad
            .insert(n.to_string(), json!({"reason": reason, "time": time}));
        if let Err(e) = self.write_bad() {
            eprintln!("bad.json: {e}");
        }
        let left = self
            .run
            .as_ref()
            .map(|run| run.n)
            .or_else(|| self.newest().map(|(m, _)| m));
        self.told_empty = left.is_none();
        let left = match left {
            Some(m) => format!("Generation {m} is the one to run."),
            None => "No generation is left: nothing runs until a new number arrives.".into(),
        };
        self.tell(&format!(
            "Neomoon generation {n} is marked bad: {reason}. {left}"
        ));
    }

    fn start(
        &mut self,
        n: u64,
        path: &Path,
    ) {
        self.wait = None;
        // LISTEN_PID is the child's own, which a shell knows and `exec` keeps
        let mut command = Command::new("/bin/sh");
        command
            .args(["-c", r#"export LISTEN_PID=$$; exec "$0" "$@""#])
            .arg(path.join("bin/neomoon"))
            .arg("serve")
            .arg(&self.cli.state)
            .env("LISTEN_FDS", "1")
            .env("NEOMOON_GENERATION", n.to_string());
        match spawn(&mut command, true) {
            Ok(child) => {
                eprintln!("generation {n} started");
                self.told_empty = false;
                self.run = Some(Running {
                    n,
                    child,
                    since: Instant::now(),
                    good: false,
                    done: false,
                    ask: None,
                    next: Instant::now(),
                });
            }
            Err(e) => self.mark_bad(n, &format!("cannot start: {e}")),
        }
    }

    fn begin_check(
        &mut self,
        n: u64,
        path: PathBuf,
    ) {
        let mut command = Command::new(path.join("bin/neomoon"));
        command
            .arg("check")
            .arg(&self.cli.state)
            .env_remove("LISTEN_FDS")
            .env_remove("LISTEN_PID")
            .stdout(Stdio::null());
        let child = File::create(self.cli.state.join("check.err")).and_then(|errors| {
            command.stderr(errors);
            spawn(&mut command, false)
        });
        match child {
            Ok(child) => {
                self.check = Some(Check {
                    n,
                    path,
                    child,
                    until: Instant::now() + ms(self.cli.check_ms),
                })
            }
            Err(e) => self.mark_bad(n, &format!("check cannot start: {e}")),
        }
    }

    /// What the check says, once it has ended or its time is over.
    fn checked(&mut self) {
        let Some(check) = &mut self.check else {
            return;
        };
        let result = match check.child.try_wait() {
            Ok(Some(status)) if status.success() => Ok(()),
            Ok(Some(status)) => {
                let said = fs::read(self.cli.state.join("check.err")).unwrap_or_default();
                let said = String::from_utf8_lossy(&said[..said.len().min(2000)]);
                Err(format!("check failed ({status}): {}", said.trim()))
            }
            Ok(None) if Instant::now() < check.until => return,
            Ok(None) => Err("check did not end in time".into()),
            Err(e) => Err(format!("check: {e}")),
        };
        let Some(mut check) = self.check.take() else {
            return;
        };
        end(&mut check.child, Duration::ZERO);
        match result {
            Ok(()) => {
                if let Some(mut old) = self.run.take() {
                    end(&mut old.child, ms(self.cli.kill_ms));
                }
                self.start(check.n, &check.path);
            }
            Err(reason) => self.mark_bad(check.n, &reason),
        }
    }

    /// The running one ended or did not answer well.
    fn fail(
        &mut self,
        reason: &str,
    ) {
        let Some(mut run) = self.run.take() else {
            return;
        };
        end(&mut run.child, ms(self.cli.kill_ms));
        eprintln!("generation {}: {reason}", run.n);
        if !self.proved.contains(&run.n) {
            return self.mark_bad(run.n, reason);
        }
        let window = ms(self.cli.window_ms);
        let failures = self.failures.entry(run.n).or_default();
        failures.retain(|at| at.elapsed() < window);
        failures.push(Instant::now());
        let count = failures.len();
        if count >= FAILURES {
            return self.mark_bad(run.n, &format!("failed {count} times, the last: {reason}"));
        }
        let delay = ms(self.cli.delay_ms) * (1 << (count - 1));
        self.wait = Some((run.n, Instant::now() + delay));
    }

    /// Notice the end of the running one, and ask it while it is watched.
    fn judge(&mut self) {
        let health = ms(self.cli.health_ms);
        let every = ms(self.cli.every_ms);
        let watched = ms(self.cli.watched_ms);
        let Some(run) = &mut self.run else {
            return;
        };
        match run.child.try_wait() {
            Ok(None) => {}
            Ok(Some(status)) => return self.fail(&format!("ended: {status}")),
            Err(e) => return self.fail(&e.to_string()),
        }
        let mut verdict = None;
        if let Some(ask) = &mut run.ask {
            verdict = answer(ask)
                .or_else(|| (Instant::now() >= ask.until).then(|| Err("no answer in time".into())));
            if verdict.is_some() {
                run.ask = None;
            }
        }
        if !run.done && run.ask.is_none() && verdict.is_none() && Instant::now() >= run.next {
            if run.good && run.since.elapsed() >= watched {
                run.done = true;
                self.proved.insert(run.n);
                return;
            }
            let until = if run.good {
                Instant::now() + health
            } else {
                run.since + health
            };
            match ask(&self.socket) {
                Ok(stream) => {
                    run.ask = Some(Ask {
                        stream,
                        got: Vec::new(),
                        until,
                    })
                }
                Err(e) => verdict = Some(Err(e.to_string())),
            }
        }
        match verdict {
            Some(Ok(())) => {
                run.good = true;
                run.next = (Instant::now() + every).min(run.since + watched);
            }
            // not good yet, and there is time to ask again
            Some(Err(_)) if !run.good && Instant::now() + AGAIN < run.since + health => {
                run.next = Instant::now() + AGAIN;
            }
            Some(Err(reason)) => self.fail(&reason),
            None => {}
        }
    }

    /// Start what there is to start.
    fn act(&mut self) {
        let newest = self.newest();
        match (&self.run, newest) {
            _ if self.check.is_some() => {}
            (None, Some((n, path))) => {
                if self
                    .wait
                    .is_none_or(|(m, at)| m != n || Instant::now() >= at)
                {
                    self.start(n, &path);
                }
            }
            (None, None) => {
                self.wait = None;
                if !self.told_empty {
                    self.told_empty = true;
                    self.tell("Neomoon has no generation to run.");
                }
            }
            (Some(run), Some((n, path))) if n > run.n => self.begin_check(n, path),
            _ => {}
        }
    }

    /// The next time something is due; nothing at rest.
    fn due(&self) -> Option<Instant> {
        let run = match &self.run {
            Some(run) if !run.done => Some(run.ask.as_ref().map_or(run.next, |ask| ask.until)),
            None if self.check.is_none() => self.wait.map(|(_, at)| at),
            // at rest, or waiting for the check
            _ => None,
        };
        [run, self.check.as_ref().map(|check| check.until)]
            .into_iter()
            .flatten()
            .min()
    }

    fn keep_running(&mut self) -> Result<()> {
        let signals = sys::signals(&[libc::SIGTERM, libc::SIGINT, libc::SIGCHLD])?;
        let mut watch = Watch::new(&self.cli.generations)?;
        loop {
            self.checked();
            self.judge();
            self.act();
            let mut fds = vec![signals.as_raw_fd(), watch.as_raw_fd()];
            if let Some(ask) = self.run.as_ref().and_then(|run| run.ask.as_ref()) {
                fds.push(ask.stream.as_raw_fd());
            }
            let time = self
                .due()
                .map(|at| at.saturating_duration_since(Instant::now()));
            let ready = sys::poll(&fds, time)?;
            if ready[1] {
                watch.wait()?;
            }
            if ready[0] && sys::taken(&signals).iter().any(|&s| s != libc::SIGCHLD) {
                return Ok(());
            }
        }
    }
}

fn main() -> Result<()> {
    let cli = Cli::parse();
    fs::create_dir_all(&cli.state)?;
    // held for as long as this program lasts: calls wait in it while no generation accepts
    let listener = at_fd3(sys::listener(&cli.state)?)?;
    let socket = listener
        .local_addr()?
        .as_pathname()
        .context("the socket has no path")?
        .to_owned();
    let bad = match fs::read(cli.generations.join("bad.json")) {
        Ok(bytes) => serde_json::from_slice(&bytes).unwrap_or_else(|e| {
            eprintln!("bad.json: {e}");
            Map::new()
        }),
        Err(_) => Map::new(),
    };
    let mut starter = Starter {
        cli,
        socket,
        bad,
        proved: BTreeSet::new(),
        failures: BTreeMap::new(),
        run: None,
        check: None,
        wait: None,
        told_empty: false,
    };
    let result = starter.keep_running();
    if let Some(mut check) = starter.check.take() {
        end(&mut check.child, Duration::ZERO);
    }
    if let Some(mut run) = starter.run.take() {
        end(&mut run.child, ms(starter.cli.kill_ms));
    }
    result
}
