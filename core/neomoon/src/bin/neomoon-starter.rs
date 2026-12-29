//! `neomoon-starter`: keeps the newest good generation running. It changes rarely, so of the
//! library it uses only the socket, a few system calls, and `say` to tell of a failure.
//!
//! One generation that fails proves nothing: the host may be at fault. It is a suspect, and the
//! newest other one is started. When that one answers well, the suspects are marked bad. When
//! there is none left, nobody is: all are tried again, after a growing delay. A session that no
//! generation can follow is then tolerated, so that one keeps serving the others.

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
/// The first delay before a start is tried again; it doubles each time, up to `LONGEST`.
const DELAY_MS: u64 = 1_000;
const LONGEST: Duration = Duration::from_secs(60);
/// One that is well after so many first delays (`LONGEST`) has held: the delay and what was
/// told start over.
const HELD: u64 = 60;
/// So many bad answers in a row are a failure.
const ANSWERS: u32 = 3;
/// So many failures of a proved one within `WINDOW` make it a suspect.
const FAILURES: usize = 3;
const WINDOW: Duration = Duration::from_secs(600);
/// Before the first good answer: the time to the next question.
const AGAIN: Duration = Duration::from_millis(200);
/// In the generations directory: who is bad, with reason and time, and who proved good.
const VERDICTS: &str = "verdicts.json";

#[derive(Parser)]
struct Cli {
    generations: PathBuf,
    state: PathBuf,
    /// The session that is told of failures.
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
}

fn ms(n: u64) -> Duration {
    Duration::from_millis(n)
}

/// What a generation said to the health question, or why it said nothing.
struct Answer {
    /// Something came back.
    answered: bool,
    /// Everything but the sessions is well.
    core: bool,
    /// The sessions it cannot follow.
    sessions: BTreeSet<String>,
    reason: String,
}

impl Answer {
    fn none(reason: impl ToString) -> Answer {
        Answer {
            answered: false,
            core: false,
            sessions: BTreeSet::new(),
            reason: reason.to_string(),
        }
    }

    fn parse(line: &[u8]) -> Answer {
        let reply: Value = serde_json::from_slice(line).unwrap_or_default();
        let failed: Vec<(&String, &Value)> = reply["checks"]
            .as_object()
            .into_iter()
            .flatten()
            .filter(|(_, check)| check["ok"] != true)
            .collect();
        let sessions: BTreeSet<String> = reply["checks"]["sessions"]["failed"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|id| id.as_str().map(str::to_owned))
            .collect();
        let core = reply["ok"] == true
            || !sessions.is_empty() && failed.iter().all(|(name, _)| *name == "sessions");
        let why: Vec<String> = failed
            .iter()
            .map(|(name, check)| format!("{name}: {}", check["reason"]))
            .collect();
        Answer {
            answered: true,
            core,
            sessions,
            reason: format!("unhealthy {}", why.join(", ")),
        }
    }
}

/// A question on the way.
struct Ask {
    stream: UnixStream,
    got: Vec<u8>,
    until: Instant,
}

impl Ask {
    fn new(
        socket: &Path,
        until: Instant,
    ) -> io::Result<Ask> {
        let mut stream = UnixStream::connect(socket)?;
        stream.write_all(b"{\"ask\":\"health\"}\n")?;
        stream.set_nonblocking(true)?;
        Ok(Ask {
            stream,
            got: Vec::new(),
            until,
        })
    }

    /// The answer, once it is there or its time is over.
    fn hear(&mut self) -> Option<Answer> {
        let mut buffer = [0u8; 1024];
        loop {
            match self.stream.read(&mut buffer) {
                Ok(0) => return Some(Answer::none("closed without an answer")),
                Ok(n) => self.got.extend_from_slice(&buffer[..n]),
                Err(e) if e.kind() == io::ErrorKind::WouldBlock => break,
                Err(e) => return Some(Answer::none(e)),
            }
            if self.got.ends_with(b"\n") {
                return Some(Answer::parse(&self.got));
            }
        }
        (Instant::now() >= self.until).then(|| Answer::none("no answer in time"))
    }
}

struct Running {
    n: u64,
    child: Child,
    since: Instant,
    /// It has answered well once.
    good: bool,
    /// The time of watching is over: no more questions of its own.
    done: bool,
    /// Bad answers in a row.
    strikes: u32,
    /// What it said last while not good yet: the last question may have too little time.
    said: Option<String>,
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
    run: Option<Running>,
    check: Option<Check>,
    /// Failed and not yet compared, with why.
    suspects: BTreeMap<u64, String>,
    /// The suspect whose check failed, while the running one is asked.
    accused: Option<u64>,
    /// Sessions that one of the suspects could not follow.
    failing: BTreeSet<String>,
    /// Sessions that none of them could: not held against anyone.
    tolerated: BTreeSet<String>,
    /// When each proved one failed.
    failures: BTreeMap<u64, Vec<Instant>>,
    /// Not to be started or checked before that time.
    wait: Option<(u64, Instant)>,
    /// How often all failed since the last good answer.
    tries: u32,
    /// The fault of the host was told.
    told: bool,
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

impl Starter {
    fn new(
        cli: Cli,
        socket: PathBuf,
    ) -> Starter {
        let verdicts: Value = fs::read(cli.generations.join(VERDICTS))
            .ok()
            .and_then(|bytes| serde_json::from_slice(&bytes).ok())
            .unwrap_or_default();
        Starter {
            cli,
            socket,
            bad: verdicts["bad"].as_object().cloned().unwrap_or_default(),
            proved: verdicts["good"]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(Value::as_u64)
                .collect(),
            run: None,
            check: None,
            suspects: BTreeMap::new(),
            accused: None,
            failing: BTreeSet::new(),
            tolerated: BTreeSet::new(),
            failures: BTreeMap::new(),
            wait: None,
            tries: 0,
            told: false,
        }
    }

    /// Replace the verdicts file, whole.
    fn write_verdicts(&self) {
        let write = || -> io::Result<()> {
            let new = self.cli.generations.join("verdicts.json.new");
            let mut file = File::create(&new)?;
            writeln!(file, "{}", json!({"bad": self.bad, "good": self.proved}))?;
            file.sync_all()?;
            fs::rename(&new, self.cli.generations.join(VERDICTS))?;
            File::open(&self.cli.generations)?.sync_all()
        };
        if let Err(e) = write() {
            eprintln!("{VERDICTS}: {e}");
        }
    }

    /// The highest number that is neither bad nor suspected.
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
            .filter(|(n, path)| {
                !self.bad.contains_key(&n.to_string())
                    && !self.suspects.contains_key(n)
                    && path.is_dir()
            })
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

    /// The running one is well: a fault that comes after this is a new one, and the suspects
    /// are bad.
    fn accept(&mut self) {
        self.failing.clear();
        self.accused = None;
        let Some(run) = &self.run else {
            return;
        };
        let good = run.n;
        // one that answers once and then dies would else be told of at every start
        if run.since.elapsed() >= ms(self.cli.delay_ms.saturating_mul(HELD)) {
            self.tries = 0;
            self.told = false;
        }
        if self.suspects.is_empty() {
            return;
        }
        let time = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0, |t| t.as_secs());
        for (n, reason) in std::mem::take(&mut self.suspects) {
            self.bad
                .insert(n.to_string(), json!({"reason": reason, "time": time}));
            self.tell(&format!(
                "Neomoon generation {n} is marked bad: {reason}. Generation {good} runs."
            ));
        }
        self.write_verdicts();
    }

    /// Nothing to compare with: tell it once, and try `n` again later.
    fn host_fault(
        &mut self,
        n: u64,
        what: &str,
    ) {
        if !self.told {
            self.told = true;
            self.tell(&format!(
                "Neomoon: {what}. This looks like a fault of the host: nobody is marked bad, and \
                 it is tried again until one answers well."
            ));
        }
        let delay = ms(self.cli.delay_ms).saturating_mul(1 << self.tries.min(16));
        self.tries += 1;
        self.wait = Some((n, Instant::now() + delay.min(LONGEST)));
    }

    /// Every generation is bad or suspected.
    fn none_left(&mut self) {
        let why: Vec<String> = std::mem::take(&mut self.suspects)
            .iter()
            .map(|(n, reason)| format!("{n}: {reason}"))
            .collect();
        self.tolerated = std::mem::take(&mut self.failing);
        match self.newest() {
            Some((n, _)) => {
                self.host_fault(n, &format!("no generation works ({})", why.join("; ")))
            }
            None if !self.told => {
                self.told = true;
                self.tell("Neomoon has no generation to run.");
            }
            None => {}
        }
    }

    fn start(
        &mut self,
        n: u64,
        path: &Path,
    ) {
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
                self.run = Some(Running {
                    n,
                    child,
                    since: Instant::now(),
                    good: false,
                    done: false,
                    strikes: 0,
                    said: None,
                    ask: None,
                    next: Instant::now(),
                });
            }
            Err(e) => {
                self.suspects.insert(n, format!("cannot start: {e}"));
                // no child and no event will wake for the next one
                self.wait = Some((n, Instant::now()));
            }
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
            Err(e) => self.accuse(n, format!("check cannot start: {e}")),
        }
    }

    /// A failed check: the running one is asked now, to compare.
    fn accuse(
        &mut self,
        n: u64,
        reason: String,
    ) {
        self.suspects.insert(n, reason);
        if let Some(run) = &mut self.run {
            self.accused = Some(n);
            // an answer on the way may have been made before the fault
            run.ask = None;
            run.next = Instant::now();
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
            Err(reason) => self.accuse(check.n, reason),
        }
    }

    /// The running one ended or did not answer well.
    fn fail(
        &mut self,
        mut reason: String,
    ) {
        let Some(mut run) = self.run.take() else {
            return;
        };
        end(&mut run.child, ms(self.cli.kill_ms));
        self.accused = None;
        eprintln!("generation {}: {reason}", run.n);
        if self.proved.contains(&run.n) {
            let failures = self.failures.entry(run.n).or_default();
            failures.retain(|at| at.elapsed() < WINDOW);
            failures.push(Instant::now());
            let count = failures.len();
            if count < FAILURES {
                let delay = ms(self.cli.delay_ms) * (1 << (count - 1));
                self.wait = Some((run.n, Instant::now() + delay));
                return;
            }
            reason = format!("failed {count} times, the last: {reason}");
        }
        self.suspects.insert(run.n, reason);
    }

    /// Take in what the running one answered.
    fn heard(
        &mut self,
        answer: Answer,
    ) {
        let health = ms(self.cli.health_ms);
        let now = Instant::now();
        let next = now + ms(self.cli.every_ms);
        let Some(run) = &mut self.run else {
            return;
        };
        if answer.core && answer.sessions.is_subset(&self.tolerated) {
            let watched = run.since + ms(self.cli.watched_ms);
            run.good = true;
            run.strikes = 0;
            run.next = if watched > now {
                next.min(watched)
            } else {
                next
            };
            if answer.sessions.is_empty() {
                self.tolerated.clear();
            }
            return self.accept();
        }
        self.failing.extend(answer.sessions);
        if !run.good {
            if answer.answered {
                run.said = Some(answer.reason.clone());
            }
            // there may be time to ask again
            if now + AGAIN < run.since + health {
                run.next = now + AGAIN;
                return;
            }
            let reason = run.said.take().unwrap_or(answer.reason);
            return self.fail(reason);
        }
        run.next = next;
        if !run.done {
            run.strikes += 1;
            if run.strikes >= ANSWERS {
                return self.fail(answer.reason);
            }
        }
        if let Some(n) = self.accused.take() {
            self.suspects.remove(&n);
            let what = format!(
                "generation {n} failed its check, and the running one is not well either ({})",
                answer.reason
            );
            self.host_fault(n, &what);
        }
    }

    /// Notice the end of the running one, and ask it while it is watched.
    fn judge(&mut self) {
        let watched = ms(self.cli.watched_ms);
        let health = ms(self.cli.health_ms);
        let Some(run) = &mut self.run else {
            return;
        };
        match run.child.try_wait() {
            Ok(None) => {}
            Ok(Some(status)) => return self.fail(format!("ended: {status}")),
            Err(e) => return self.fail(e.to_string()),
        }
        if let Some(ask) = &mut run.ask {
            if let Some(answer) = ask.hear() {
                run.ask = None;
                self.heard(answer);
            }
            return;
        }
        if !run.done && run.good && run.strikes == 0 && run.since.elapsed() >= watched {
            run.done = true;
            self.proved.insert(run.n);
            return self.write_verdicts();
        }
        if run.done && self.accused.is_none() || Instant::now() < run.next {
            return;
        }
        let until = if run.good {
            Instant::now() + health
        } else {
            run.since + health
        };
        match Ask::new(&self.socket, until) {
            Ok(ask) => run.ask = Some(ask),
            Err(e) => self.heard(Answer::none(e)),
        }
    }

    /// Start or check what there is to start or check.
    fn act(&mut self) {
        if self.wait.is_some_and(|(_, at)| Instant::now() >= at) {
            self.wait = None;
        }
        if self.check.is_some() {
            return;
        }
        let waits = |n| self.wait.is_some_and(|(m, _)| m == n);
        match (&self.run, self.newest()) {
            (Some(run), Some((n, path))) => {
                if n > run.n && self.accused.is_none() && !waits(n) {
                    self.begin_check(n, path);
                }
            }
            (None, Some((n, path))) => {
                if !waits(n) {
                    self.start(n, &path);
                }
            }
            (None, None) => self.none_left(),
            (Some(_), None) => {}
        }
    }

    /// The next time something is due; nothing at rest.
    fn due(&self) -> Option<Instant> {
        let run = self.run.as_ref().and_then(|run| match &run.ask {
            Some(ask) => Some(ask.until),
            None => (!run.done || self.accused.is_some()).then_some(run.next),
        });
        let check = self.check.as_ref().map(|check| check.until);
        let wait = self.wait.map(|(_, at)| at);
        [run, check, wait].into_iter().flatten().min()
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
    let mut starter = Starter::new(cli, socket);
    let result = starter.keep_running();
    if let Some(mut check) = starter.check.take() {
        end(&mut check.child, Duration::ZERO);
    }
    if let Some(mut run) = starter.run.take() {
        end(&mut run.child, ms(starter.cli.kill_ms));
    }
    result
}
