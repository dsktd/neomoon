//! Start and stop claude for a session. At most one run of a session is alive: a plain run holds
//! the flock of `alive.lock` for as long as it lasts, a unit is asked for by name. A session started
//! as a unit is wanted from then on, until it is stopped: `serve` starts it again when it ends.

use std::collections::BTreeMap;
use std::env;
use std::fs;
use std::fs::File;
use std::fs::OpenOptions;
use std::io;
use std::io::Read;
use std::io::Seek;
use std::io::Write;
use std::os::unix::fs::FileTypeExt;
use std::os::unix::fs::PermissionsExt;
use std::os::unix::process::CommandExt;
use std::path::Path;
use std::path::PathBuf;
use std::process::Command;
use std::process::Stdio;
use std::time::Duration;
use std::time::Instant;

use anyhow::Context;
use anyhow::Result;
use anyhow::bail;
use anyhow::ensure;

use crate::Grant;
use crate::Store;
use crate::bus;
use crate::check_name;
use crate::sandbox::CAGE_NAME;
use crate::sandbox::DRI;
use crate::sandbox::EMPTY_NAME;
use crate::sandbox::Mode;
use crate::sandbox::PROMPT_NAME;
use crate::sandbox::Spec;
use crate::say::PROMPT;
use crate::sys;

/// How long to wait for another program that starts or stops the session just now.
const PATIENCE: Duration = Duration::from_secs(10);

#[derive(PartialEq)]
pub(crate) enum Unit {
    Alive,
    Ending,
    Gone,
}

pub(crate) fn unit_state(unit: &str) -> Result<Unit> {
    let out = Command::new("systemctl")
        .args(["--user", "show", "-p", "LoadState,ActiveState", unit])
        .output()
        .context("systemctl")?;
    ensure!(
        out.status.success(),
        "systemctl: {}",
        String::from_utf8_lossy(&out.stderr).trim()
    );
    let said = String::from_utf8_lossy(&out.stdout);
    let value = |key: &str| {
        said.lines()
            .find_map(|line| line.strip_prefix(key))
            .unwrap_or_default()
    };
    Ok(match (value("ActiveState="), value("LoadState=")) {
        ("inactive", "not-found") => Unit::Gone,
        // one that has ended stays loaded for a moment, and until then its name is taken
        ("inactive" | "failed" | "deactivating" | "maintenance", _) => Unit::Ending,
        _ => Unit::Alive,
    })
}

/// Whether systemd still has something of this unit.
fn unit_alive(unit: &str) -> Result<bool> {
    Ok(unit_state(unit)? != Unit::Gone)
}

/// Stop the unit, if it is there, and wait until systemd has let go of its name: then none is alive.
fn end_unit(unit: &str) -> Result<bool> {
    if unit_alive(unit)? {
        let stopped = Command::new("systemctl")
            .args(["--user", "stop", unit])
            .status()?;
        let until = Instant::now() + PATIENCE;
        // asked first: the stop of one that was let go of just before it fails
        while unit_alive(unit)? {
            ensure!(stopped.success(), "systemctl stop {unit} failed");
            ensure!(
                Instant::now() < until,
                "{unit} has ended and is still loaded"
            );
            std::thread::sleep(Duration::from_millis(20));
        }
    }
    Ok(false)
}

/// The session's lock file and, when nobody holds it, the lock. Only a plain run holds it for long:
/// any other holder is waited for, for as long as `patience`.
fn alive_lock(
    path: &Path,
    patience: Duration,
) -> Result<(File, bool, String)> {
    let mut file = OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .open(path)?;
    let until = Instant::now() + patience;
    loop {
        let free = sys::try_lock(&file)?;
        let mut said = String::new();
        file.rewind()?;
        file.read_to_string(&mut said)?;
        if free || said.starts_with("plain ") || Instant::now() >= until {
            return Ok((file, free, said));
        }
        std::thread::sleep(Duration::from_millis(20));
    }
}

/// The host's configuration, under the home of who runs this. home-manager makes it.
const HOST_CONFIG: &str = ".config/claude/config.json";

/// The text of the host's configuration, which says what may be opened to the LAN. Only Nix's store will do: no sandbox
/// writes there, while a file elsewhere, or a link to one, may lie in a folder that some role was given.
pub fn host_config(file: &Path) -> Result<String> {
    let name = file.display();
    let real = fs::canonicalize(file)
        .with_context(|| format!("lan_ports: {name}, which names the ports that may be opened"))?;
    ensure!(
        real.starts_with("/nix/store"),
        "lan_ports: {name} is {}, not in /nix/store: only a configuration made by Nix may open a port",
        real.display()
    );
    Ok(fs::read_to_string(real)?)
}

/// Refuse to start what must not be: made by an older version, or with a port on the LAN that the host does not name. A
/// run that is alive is not asked again.
fn may_start(spec: &Spec) -> Result<()> {
    spec.startable()?;
    if spec.on_lan() {
        let home = env::var_os("HOME").context("HOME is not set")?;
        spec.lan_named(&host_config(&Path::new(&home).join(HOST_CONFIG))?)?;
    }
    Ok(())
}

/// Refuse a device that this host does not have as it is named: a folder, or a character device.
pub fn host_device(
    path: &Path,
    folder: bool,
) -> Result<()> {
    let name = path.display();
    let real = fs::canonicalize(path)
        .with_context(|| format!("devices: this host does not have {name}"))?;
    ensure!(real == path, "devices: {name} goes through a link");
    let kind = fs::metadata(path)?.file_type();
    if folder {
        ensure!(kind.is_dir(), "devices: {name} is no folder");
    } else {
        ensure!(
            kind.is_char_device(),
            "devices: {name} is no character device"
        );
    }
    Ok(())
}

impl Store {
    /// Run the command that makes the unit of the session's newest run.
    fn make_unit(
        &self,
        session: &str,
        args: &[String],
    ) -> Result<()> {
        let status = Command::new(&args[0])
            .args(&args[1..])
            .stdin(Stdio::null())
            .status()
            .with_context(|| args[0].clone());
        if !status.as_ref().is_ok_and(|s| s.success()) {
            // claude never ran, so nothing speaks against the conversation it was to go on with
            self.db.execute(
                "UPDATE runs SET claude = resume WHERE session = ?1 AND claude IS NULL
                 AND n = (SELECT max(n) FROM runs WHERE session = ?1)",
                [session],
            )?;
        }
        ensure!(status?.success(), "systemd-run failed");
        Ok(())
    }

    /// The session is not wanted any more; whether it was.
    fn unwant(
        &self,
        session: &str,
    ) -> Result<bool> {
        let gone = self
            .db
            .execute("DELETE FROM wanted WHERE session = ?1", [session])?;
        Ok(gone > 0)
    }

    /// The state directory without symlinks, as the sandbox is given it.
    pub(crate) fn real_dir(&self) -> Result<PathBuf> {
        Ok(fs::canonicalize(&self.dir)?)
    }

    /// The name of the session's unit; two state directories do not share it.
    pub fn unit_name(
        &self,
        session: &str,
    ) -> Result<String> {
        let dir = self.real_dir()?;
        // FNV-1a
        let hash = dir
            .as_os_str()
            .as_encoded_bytes()
            .iter()
            .chain(session.as_bytes())
            .fold(0xcbf2_9ce4_8422_2325_u64, |h, &b| {
                (h ^ u64::from(b)).wrapping_mul(0x0100_0000_01b3)
            });
        // `@` would make it an instance of a template
        let name = session.replace(['@', ':'], "_");
        Ok(format!("neomoon-{name}-{hash:016x}.service"))
    }

    /// Make the next run, unless one is alive. The returned file holds the lock.
    pub fn claim(
        &mut self,
        session: &str,
        role: &str,
        mode: Mode,
        unit_alive: impl Fn(&str) -> Result<bool>,
    ) -> Result<(i64, File)> {
        self.add_session(session, role)?;
        let unit = self.unit_name(session)?;
        let (lock, free, said) =
            alive_lock(&self.session_dir(session).join("alive.lock"), PATIENCE)?;
        ensure!(free, "{session} has a run that is alive");
        ensure!(said != "unit" || !unit_alive(&unit)?, "{unit} is alive");
        self.next_run(session, mode, lock)
    }

    /// Make the next run under the session's lock, which says what kind it is.
    fn next_run(
        &mut self,
        session: &str,
        mode: Mode,
        mut lock: File,
    ) -> Result<(i64, File)> {
        lock.set_len(0)?;
        lock.rewind()?;
        match mode {
            Mode::Unit => write!(lock, "unit")?,
            Mode::Plain => write!(lock, "plain {}", std::process::id())?,
        }
        Ok((self.new_run(session)?, lock))
    }

    /// The sessions that shall run, each with its spec's file.
    pub fn wanted(&self) -> Result<BTreeMap<String, PathBuf>> {
        let mut query = self.db.prepare("SELECT session, spec FROM wanted")?;
        let rows = query.query_map([], |r| {
            Ok((r.get(0)?, PathBuf::from(r.get::<_, String>(1)?)))
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Start a wanted session that has no run. False when another program has it in hand just now,
    /// or it is not wanted any more.
    pub(crate) fn start_wanted(
        &mut self,
        session: &str,
        spec_file: &Path,
    ) -> Result<bool> {
        let mut spec = self.load_spec(spec_file)?;
        may_start(&spec)?;
        let grants = self.with_grants(&mut spec, spec_file);
        let path = self.session_dir(session).join("alive.lock");
        let (lock, free, said) = alive_lock(&path, Duration::ZERO)?;
        if free && said.starts_with("plain ") {
            // over; `stop` must not take this program for that run
            lock.set_len(0)?;
        }
        // Asked again under the lock: `stop` takes the wish back before it waits for the lock.
        if !free || !self.wanted()?.contains_key(session) || unit_alive(&self.unit_name(session)?)?
        {
            return Ok(false);
        }
        let (run, _lock) = self.next_run(session, Mode::Unit, lock)?;
        self.make_unit(session, &self.command(&spec, session, Mode::Unit)?)?;
        self.started(session)?;
        self.has(session, &grants);
        eprintln!("{session}: started run {run}");
        Ok(true)
    }

    /// Read a spec and check it against this state directory and the host's files.
    pub fn load_spec(
        &self,
        file: &Path,
    ) -> Result<Spec> {
        let file = fs::canonicalize(file).with_context(|| format!("{}", file.display()))?;
        let mut spec = Spec::parse(&fs::read_to_string(&file)?)?;
        // one that a link has replaced is left out too: it would be followed
        spec.leave_out(|path| fs::canonicalize(path).is_ok_and(|real| real == Path::new(path)));
        spec.check(&self.real_dir()?, &file)?;
        // claude may have put a link where a later run's folder is, a container one where a prompt's text is
        for source in spec.sources().chain(spec.prompt.iter().map(String::as_str)) {
            let real = fs::canonicalize(source).with_context(|| source.to_owned())?;
            ensure!(real == Path::new(source), "{source} goes through a link");
        }
        for device in &spec.devices {
            host_device(Path::new(device), device == DRI)?;
        }
        Ok(spec)
    }

    /// The command of the role's one sign-in. Writes the empty file that it needs in the state directory, which the
    /// sandbox cannot write.
    pub fn login_command(
        &self,
        spec: &Spec,
        mode: Mode,
    ) -> Result<Vec<String>> {
        let empty = self.real_dir()?.join(EMPTY_NAME);
        fs::write(&empty, "")?;
        let empty = empty
            .to_str()
            .with_context(|| format!("not a plain path: {}", empty.display()))?;
        spec.login_args(mode, empty)
    }

    /// The whole command of the session's newest run. Writes the files beside its journal that it needs.
    pub fn command(
        &self,
        spec: &Spec,
        session: &str,
        mode: Mode,
    ) -> Result<Vec<String>> {
        let run = self.run(session)?;
        let dir = self.real_dir()?.join("sessions").join(session);
        let path = |name: String| {
            let path = dir.join(name);
            path.to_str()
                .map(str::to_owned)
                // it is quoted in a property of the unit
                .filter(|path| !path.contains(['"', '\\', '$', '%', '\n']))
                .with_context(|| format!("not a plain path: {}", path.display()))
        };
        if !spec.is_program() {
            let mut prompt = PROMPT.to_owned();
            for file in &spec.prompt {
                prompt += "\n\n";
                prompt += &fs::read_to_string(file).with_context(|| file.clone())?;
            }
            fs::write(dir.join(PROMPT_NAME), prompt)?;
            fs::write(dir.join(EMPTY_NAME), "")?;
            fs::write(dir.join(CAGE_NAME), spec.cage())?;
            fs::set_permissions(dir.join(CAGE_NAME), fs::Permissions::from_mode(0o755))?;
        }
        Ok(spec.args(
            mode,
            &self.unit_name(session)?,
            &path(format!("{run}.input"))?,
            &path(format!("{run}.journal"))?,
            self.resume_id(session)?.as_deref(),
        ))
    }

    /// `gave`, for a run that was started: what is wrong with it does not end that.
    fn has(
        &mut self,
        session: &str,
        grants: &[Grant],
    ) {
        if let Err(e) = self.gave(session, grants) {
            eprintln!("{session}: not told what it was given: {e:#}");
        }
    }

    /// Whether it is wanted as a program, to which nothing is said.
    pub(crate) fn is_program(
        &self,
        session: &str,
    ) -> Result<bool> {
        let spec = self.wanted()?.remove(session);
        // a spec that cannot be read is told of by the keeper
        Ok(spec.is_some_and(|file| self.load_spec(&file).is_ok_and(|s| s.is_program())))
    }

    /// Start claude, or the program, on a new run. A unit is left running and is wanted from now on; a plain run is
    /// waited for. With `new`, that spec is put in `spec_file`'s place if it is accepted, and a unit that is alive is
    /// ended for it, under the lock and still wanted.
    pub fn start(
        &mut self,
        session: &str,
        spec_file: &Path,
        new: Option<&Path>,
        mode: Mode,
    ) -> Result<()> {
        let mut spec = self.load_spec(new.unwrap_or(spec_file))?;
        may_start(&spec)?;
        let grants = self.with_grants(&mut spec, new.unwrap_or(spec_file));
        let alive = match new {
            Some(new) => {
                fs::rename(new, spec_file)?;
                end_unit
            }
            None => unit_alive,
        };
        let (run, lock) = self.claim(session, &spec.role, mode, alive)?;
        let unit = self.unit_name(session)?;
        let args = self.command(&spec, session, mode)?;
        if mode == Mode::Unit {
            // a link stays one: a switch of the host's configuration may point it elsewhere
            let file = std::path::absolute(spec_file)?;
            let file = file.to_str().context("the spec's path is not UTF-8")?;
            let was_wanted = self.wanted()?.contains_key(session);
            // before the unit, whose end wakes `serve` to look for the wish
            self.db.execute(
                "INSERT OR REPLACE INTO wanted (session, spec) VALUES (?1, ?2)",
                (session, file),
            )?;
            if let Err(e) = self.make_unit(session, &args) {
                if !was_wanted {
                    self.unwant(session)?;
                }
                return Err(e);
            }
            self.started(session)?;
            self.has(session, &grants);
            println!("run {run} in {unit}; its errors: journalctl --user -u {unit}");
            return Ok(());
        }
        let mut command = Command::new(&args[0]);
        command.args(&args[1..]).stdin(Stdio::null());
        // The sandbox gets no file of the caller's to open again: stderr goes through a pipe.
        command.stdout(Stdio::null()).stderr(Stdio::piped());
        // SAFETY: prctl is async-signal-safe
        unsafe {
            command.pre_exec(|| {
                // the sandbox dies with its parent, so with this program
                if libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGKILL as libc::c_ulong) != 0 {
                    return Err(io::Error::last_os_error());
                }
                Ok(())
            })
        };
        println!("run {run}, alive until this command ends");
        let mut child = command.spawn()?;
        self.started(session)?;
        self.has(session, &grants);
        if let Some(mut errors) = child.stderr.take() {
            io::copy(&mut errors, &mut io::stderr())?;
        }
        child.wait()?;
        drop(lock);
        Ok(())
    }

    /// End the session's run; it is not wanted any more.
    pub fn stop(
        &mut self,
        session: &str,
    ) -> Result<()> {
        check_name(session)?;
        self.run(session)?;
        // `serve` no longer looks at it: a turn that this cuts would stay busy
        let spec = self
            .wanted()?
            .get(session)
            .and_then(|file| self.load_spec(file).ok());
        if let Some(file) = spec.and_then(|spec| spec.bus?.busy) {
            bus::tell_busy(Path::new(&file), false)?;
        }
        // Before the lock, as `serve` asks under it whether the session is wanted; and under it, as a
        // `start` that held it has made the wish.
        let mut was_wanted = self.unwant(session)?;
        let (_lock, free, said) =
            alive_lock(&self.session_dir(session).join("alive.lock"), PATIENCE)?;
        was_wanted |= self.unwant(session)?;
        if let Some(pid) = said.strip_prefix("plain ").filter(|_| !free) {
            let pid: libc::pid_t = pid.parse()?;
            ensure!(pid > 1, "not a process: {pid}");
            // SAFETY: no pointers
            if unsafe { libc::kill(pid, libc::SIGTERM) } != 0 {
                return Err(io::Error::last_os_error().into());
            }
            return Ok(());
        }
        ensure!(
            free,
            "another program is starting or stopping {session}: try again"
        );
        let unit = self.unit_name(session)?;
        if said != "unit" || !unit_alive(&unit)? {
            self.run_over(session)?;
            if was_wanted {
                return Ok(());
            }
            bail!("{session} has no run that is alive");
        }
        end_unit(&unit)?;
        self.run_over(session)
    }
}
