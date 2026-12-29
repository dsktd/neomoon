//! Start and stop claude for a session. At most one run of a session is alive: a plain run holds
//! the flock of `alive.lock` for as long as it lasts, a unit is asked for by name.

use std::fs;
use std::fs::File;
use std::fs::OpenOptions;
use std::io;
use std::io::Read;
use std::io::Seek;
use std::io::Write;
use std::os::fd::AsRawFd;
use std::os::unix::process::CommandExt;
use std::path::Path;
use std::path::PathBuf;
use std::process::Command;
use std::process::Stdio;

use anyhow::Context;
use anyhow::Result;
use anyhow::bail;
use anyhow::ensure;

use crate::Store;
use crate::check_name;
use crate::sandbox::Mode;
use crate::sandbox::Spec;

/// Whether systemd still has something of this unit.
fn unit_alive(unit: &str) -> Result<bool> {
    let out = Command::new("systemctl")
        .args(["--user", "show", "-p", "ActiveState", "--value", unit])
        .output()
        .context("systemctl")?;
    ensure!(
        out.status.success(),
        "systemctl: {}",
        String::from_utf8_lossy(&out.stderr).trim()
    );
    let state = String::from_utf8_lossy(&out.stdout);
    Ok(!["inactive", "failed"].contains(&state.trim()))
}

/// The session's lock file and, when nobody holds it, the lock.
fn alive_lock(path: &Path) -> Result<(File, bool, String)> {
    let mut file = OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .open(path)?;
    // SAFETY: the descriptor is open for as long as `file` lives
    let free = unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } == 0;
    if !free {
        let error = io::Error::last_os_error();
        ensure!(error.kind() == io::ErrorKind::WouldBlock, error);
    }
    let mut said = String::new();
    file.read_to_string(&mut said)?;
    Ok((file, free, said))
}

impl Store {
    /// The state directory without symlinks, as the sandbox is given it.
    fn real_dir(&self) -> Result<PathBuf> {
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
        let (mut lock, free, said) = alive_lock(&self.session_dir(session).join("alive.lock"))?;
        ensure!(free, "{session} has a run that is alive");
        ensure!(said != "unit" || !unit_alive(&unit)?, "{unit} is alive");
        lock.set_len(0)?;
        lock.rewind()?;
        match mode {
            Mode::Unit => write!(lock, "unit")?,
            Mode::Plain => write!(lock, "plain {}", std::process::id())?,
        }
        Ok((self.new_run(session)?, lock))
    }

    /// Read a spec and check it against this state directory and the host's files.
    pub fn load_spec(
        &self,
        file: &Path,
    ) -> Result<Spec> {
        let file = fs::canonicalize(file).with_context(|| format!("{}", file.display()))?;
        let spec = Spec::parse(&fs::read_to_string(&file)?)?;
        spec.check(&self.real_dir()?, &file)?;
        // claude may have put a link where a later run's folder is
        for source in spec.sources() {
            let real = fs::canonicalize(source).with_context(|| source.to_owned())?;
            ensure!(real == Path::new(source), "{source} goes through a link");
        }
        Ok(spec)
    }

    /// The whole command of the session's newest run.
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
                .with_context(|| format!("not UTF-8: {}", path.display()))
        };
        Ok(spec.args(
            mode,
            &self.unit_name(session)?,
            &path(format!("{run}.input"))?,
            &path(format!("{run}.journal"))?,
            self.resume_id(session)?.as_deref(),
        ))
    }

    /// Start claude on a new run. A unit is left running; a plain run is waited for.
    pub fn start(
        &mut self,
        session: &str,
        spec_file: &Path,
        mode: Mode,
    ) -> Result<()> {
        let spec = self.load_spec(spec_file)?;
        let (run, lock) = self.claim(session, &spec.role, mode, unit_alive)?;
        let unit = self.unit_name(session)?;
        let args = self.command(&spec, session, mode)?;
        let mut command = Command::new(&args[0]);
        command.args(&args[1..]).stdin(Stdio::null());
        if mode == Mode::Unit {
            ensure!(command.status()?.success(), "systemd-run failed");
            println!("run {run} in {unit}; its errors: journalctl --user -u {unit}");
            return Ok(());
        }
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
        if let Some(mut errors) = child.stderr.take() {
            io::copy(&mut errors, &mut io::stderr())?;
        }
        child.wait()?;
        drop(lock);
        Ok(())
    }

    /// End the session's run.
    pub fn stop(
        &self,
        session: &str,
    ) -> Result<()> {
        check_name(session)?;
        self.run(session)?;
        let (_lock, free, said) = alive_lock(&self.session_dir(session).join("alive.lock"))?;
        if let Some(pid) = said.strip_prefix("plain ").filter(|_| !free) {
            let pid: libc::pid_t = pid.parse()?;
            ensure!(pid > 1, "not a process: {pid}");
            // SAFETY: no pointers
            if unsafe { libc::kill(pid, libc::SIGTERM) } != 0 {
                return Err(io::Error::last_os_error().into());
            }
            return Ok(());
        }
        let unit = self.unit_name(session)?;
        if said != "unit" || !unit_alive(&unit)? {
            bail!("{session} has no run that is alive");
        }
        let status = Command::new("systemctl")
            .args(["--user", "stop", &unit])
            .status()?;
        ensure!(status.success(), "systemctl stop {unit} failed");
        Ok(())
    }
}
