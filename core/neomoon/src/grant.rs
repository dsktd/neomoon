//! What the user gave a role with `neom mount add`, beside the folders of its spec. The grants are in the store, in the
//! state directory: no sandbox starts with a mount that overlaps that (`Spec::check`), so only the host writes them. A
//! start lays them over the spec; one that cannot be laid is left out, and the role starts all the same.

use std::collections::BTreeMap;
use std::collections::BTreeSet;
use std::env;
use std::fs;
use std::fs::File;
use std::io;
use std::os::unix::fs::MetadataExt;
use std::path::Path;
use std::path::PathBuf;

use anyhow::Context;
use anyhow::Result;
use anyhow::ensure;
use serde_json::Value;
use serde_json::json;

use crate::Spec;
use crate::Store;
use crate::immediate;
use crate::now;
use crate::say::NEOMOON;
use crate::start::Unit;
use crate::start::unit_state;
use crate::sys;

/// What no grant is, holds or lies in: the host's own folders, and under the home what is Neomoon's, the roles' and the
/// user's keys.
const HOST: [&str; 5] = ["/nix", "/proc", "/sys", "/dev", "/run"];
const KEPT: [&str; 13] = [
    ".config/neomoon",
    ".config/claude",
    ".claude",
    ".claude.json",
    ".ssh",
    ".gnupg",
    ".local/state/neomoon-v2",
    ".local/state/neomoon",
    ".local/state/neomoon-term",
    ".local/share/claude",
    ".local/share/claude-secrets",
    "claude/.services",
    "claude/.build/wow-addons/config",
];
/// How much of a folder is looked through for repositories.
const ENTRIES: usize = 200_000;

#[derive(Debug, Clone, PartialEq)]
pub struct Grant {
    pub path: String,
    pub rw: bool,
    /// Seconds since 1970; without it it holds until it is taken back.
    pub until: Option<i64>,
}

impl Grant {
    fn is_over(&self) -> Result<bool> {
        let now = now()?;
        Ok(self.until.is_some_and(|until| until <= now))
    }

    /// The mounts it needs, each path with whether it is writable: itself and, in a writable one, what keeps git's
    /// settings there as they are.
    fn mounts(
        &self,
        home: &Path,
    ) -> Result<BTreeMap<PathBuf, bool>> {
        let (name, path) = (&self.path, Path::new(&self.path));
        ensure!(path.is_absolute(), "{name} is no absolute path");
        ensure!(
            !name.contains(char::is_control),
            "{name:?} has a control character in its name"
        );
        let real = fs::canonicalize(path).with_context(|| format!("{name} is not there"))?;
        // to the letter, as the start compares it: no slash at the end either
        ensure!(real.as_os_str() == path.as_os_str(), "{name} goes through a link");
        let homes = [home.to_owned(), fs::canonicalize(home)?];
        ensure!(
            !homes.iter().any(|home| home.starts_with(path)),
            "{name} is or holds the home folder: name a folder in it"
        );
        let kept = homes.iter().flat_map(|h| KEPT.map(|kept| h.join(kept)));
        for kept in kept.chain(HOST.map(PathBuf::from)) {
            // it may be a link into a folder of another name
            let real = fs::canonicalize(&kept).unwrap_or_else(|_| kept.clone());
            for place in [&kept, &real] {
                ensure!(
                    !path.starts_with(place) && !place.starts_with(path),
                    "{name} is, holds or is in {}, which no role is given",
                    kept.display()
                );
            }
        }
        let kind = fs::symlink_metadata(path)?;
        ensure!(
            kind.is_dir() || kind.is_file(),
            "{name} is neither a folder nor a file"
        );
        let mut mounts = BTreeMap::from([(path.to_owned(), self.rw)]);
        if self.rw {
            ensure!(
                kind.is_dir(),
                "{name} is a file, which programs replace instead of writing into it, and a mount of one file refuses that: \
                 give its folder, {}, or the file read-only",
                path.parent().unwrap_or(path).display()
            );
            ensure!(
                !path.ancestors().skip(1).any(is_git),
                "{name} is in the git data of a repository: give the repository's folder"
            );
            guard_git(path, &mut mounts)?;
        }
        Ok(mounts)
    }

    /// For the role.
    fn said(&self) -> Result<String> {
        let mode = if self.rw { "read-write" } else { "read-only" };
        let until = match self.until {
            None => "until the user takes it back".to_owned(),
            Some(until) => format!("until {}", sys::local_time(until)?),
        };
        Ok(format!("The user gave you {}, {mode}, {until}.", self.path))
    }
}

/// Whether it is a folder of git's data. One named `.git` is, whatever is in it.
fn is_git(folder: &Path) -> bool {
    folder.file_name().is_some_and(|name| name == ".git")
        || (folder.join("HEAD").is_file()
            && folder.join("objects").is_dir()
            && folder.join("refs").is_dir())
}

/// Add what keeps the settings and hooks of each repository in the writable `top` as they are, as the user's own git on
/// the host obeys them: they are read-only, and each folder above them is a mount too, which cannot be moved away. What
/// cannot be looked through whole is refused.
fn guard_git(
    top: &Path,
    mounts: &mut BTreeMap<PathBuf, bool>,
) -> Result<()> {
    let mut guard = |path: PathBuf| -> Result<()> {
        ensure!(
            fs::canonicalize(&path)? == path,
            "{} goes through a link, so it cannot be kept from being written: read-only is possible",
            path.display()
        );
        for folder in path.ancestors().skip(1).take_while(|f| *f != top) {
            mounts.entry(folder.to_owned()).or_insert(true);
        }
        mounts.insert(path, false);
        Ok(())
    };
    // SAFETY: no pointers
    let uid = unsafe { libc::geteuid() };
    let mut left = ENTRIES;
    let mut folders = vec![top.to_owned()];
    while let Some(folder) = folders.pop() {
        let git = is_git(&folder);
        if git {
            // made where they are missing, or the role could
            let (hooks, config) = (folder.join("hooks"), folder.join("config"));
            for made in [fs::create_dir(&hooks), File::create_new(&config).map(drop)] {
                made.or_else(|e| match e.kind() {
                    io::ErrorKind::AlreadyExists => Ok(()),
                    _ => Err(e),
                })?;
            }
            guard(hooks)?;
            guard(config)?;
            let own = folder.join("config.worktree");
            if fs::symlink_metadata(&own).is_ok() {
                guard(own)?;
            }
        }
        for entry in fs::read_dir(&folder).with_context(|| folder.display().to_string())? {
            left = left.checked_sub(1).with_context(|| {
                format!(
                    "{} is too large to look through for repositories: name the folder in it that is needed",
                    top.display()
                )
            })?;
            let entry = entry?;
            let (kind, name) = (entry.file_type()?, entry.file_name());
            if kind.is_dir() {
                // another user's is none that the role could write, nor one that git goes by
                if !(git && name == "objects") && entry.metadata()?.uid() == uid {
                    folders.push(entry.path());
                }
            } else if name == ".git" {
                // it names the folder with the settings
                guard(entry.path())?;
            }
        }
    }
    Ok(())
}

/// The home of who runs this.
fn home() -> Result<PathBuf> {
    Ok(env::var_os("HOME").context("HOME is not set")?.into())
}

impl Store {
    fn grant_rows(
        &self,
        query: &str,
        of: &str,
    ) -> Result<Vec<Grant>> {
        let mut query = self.db.prepare(query)?;
        let rows = query.query_map([of], |r| {
            Ok(Grant {
                path: r.get(0)?,
                rw: r.get(1)?,
                until: r.get(2)?,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// A folder before what lies in it.
    pub fn grants(
        &self,
        role: &str,
    ) -> Result<Vec<Grant>> {
        self.grant_rows(
            "SELECT path, rw, until FROM grants WHERE role = ?1 ORDER BY path",
            role,
        )
    }

    /// What the session's newest run was started with.
    fn given(
        &self,
        session: &str,
    ) -> Result<Vec<Grant>> {
        self.grant_rows(
            "SELECT path, rw, until FROM given WHERE session = ?1 ORDER BY path",
            session,
        )
    }

    /// Lay a grant over the role's spec, or leave that as it is and say why not.
    fn lay(
        &self,
        spec: &mut Spec,
        spec_file: &Path,
        home: &Path,
        grant: &Grant,
    ) -> Result<()> {
        ensure!(!grant.is_over()?, "its time is over");
        let mounts = grant.mounts(home)?;
        spec.give(
            Path::new(&grant.path),
            &mounts,
            |to| Path::new(to).exists(),
            |spec| spec.check(&self.real_dir()?, spec_file),
        )
    }

    /// Give the role of this spec a folder or file. The next start has it.
    pub fn grant(
        &self,
        home: &Path,
        spec_file: &Path,
        grant: &Grant,
    ) -> Result<()> {
        let mut spec = self.load_spec(spec_file)?;
        ensure!(
            !spec.is_program(),
            "{} is a service: only a role is given a folder",
            spec.role
        );
        self.lay(&mut spec, spec_file, home, grant)?;
        self.db.execute(
            "INSERT OR REPLACE INTO grants (role, path, rw, until) VALUES (?1, ?2, ?3, ?4)",
            (&spec.role, &grant.path, grant.rw, grant.until),
        )?;
        Ok(())
    }

    /// Take a grant back. A run that has it keeps it until it ends.
    pub fn ungrant(
        &self,
        role: &str,
        path: &str,
    ) -> Result<()> {
        let gone = self.db.execute(
            "DELETE FROM grants WHERE role = ?1 AND path = ?2",
            (role, path),
        )?;
        ensure!(gone > 0, "{role} was not given {path}");
        Ok(())
    }

    /// Lay the role's grants over its spec for a start, and give those that it will have.
    pub fn lay_grants(
        &self,
        spec: &mut Spec,
        spec_file: &Path,
        home: &Path,
    ) -> Result<Vec<Grant>> {
        let mut laid = Vec::new();
        if spec.is_program() {
            return Ok(laid);
        }
        for grant in self.grants(&spec.role)? {
            if grant.is_over()? {
                self.ungrant(&spec.role, &grant.path)?;
                eprintln!("{}: the time of {} is over", spec.role, grant.path);
                continue;
            }
            match self.lay(spec, spec_file, home, &grant) {
                Ok(()) => laid.push(grant),
                Err(e) => eprintln!("{}: starts without {}: {e:#}", spec.role, grant.path),
            }
        }
        Ok(laid)
    }

    /// `lay_grants` of who runs this. Nothing that is wrong with them keeps the role from starting.
    pub(crate) fn with_grants(
        &self,
        spec: &mut Spec,
        spec_file: &Path,
    ) -> Vec<Grant> {
        home()
            .and_then(|home| self.lay_grants(spec, spec_file, &home))
            .unwrap_or_else(|e| {
                eprintln!("{}: starts without what it was given: {e:#}", spec.role);
                Vec::new()
            })
    }

    /// Remember what the run that was just started has, and tell the session what is new to it.
    pub fn gave(
        &mut self,
        session: &str,
        grants: &[Grant],
    ) -> Result<()> {
        let before = self.given(session)?;
        let tx = immediate(&self.db)?;
        tx.execute("DELETE FROM given WHERE session = ?1", [session])?;
        for grant in grants {
            tx.execute(
                "INSERT INTO given (session, path, rw, until) VALUES (?1, ?2, ?3, ?4)",
                (session, &grant.path, grant.rw, grant.until),
            )?;
        }
        tx.commit()?;
        let new: Vec<String> = grants
            .iter()
            .filter(|grant| !holds(&before, grant))
            .map(Grant::said)
            .collect::<Result<_>>()?;
        if !new.is_empty() {
            self.say(session, NEOMOON, &new.join("\n"))?;
        }
        Ok(())
    }

    /// Each grant, and each that a run has and that was taken back: {role, path, rw, until, has, due, why}. `has` is
    /// whether the run that is alive has it, `due` whether a start would change that, `why` what keeps it from being laid.
    pub fn show_grants(
        &self,
        home: &Path,
        alive: impl Fn(&str) -> Result<bool>,
    ) -> Result<Vec<Value>> {
        let mut query = self
            .db
            .prepare("SELECT role FROM grants UNION SELECT session FROM given")?;
        let roles: BTreeSet<String> = query
            .query_map([], |r| r.get(0))?
            .collect::<rusqlite::Result<_>>()?;
        let wanted = self.wanted()?;
        let mut rows = Vec::new();
        for role in roles {
            let alive = alive(&role)?;
            let had = if alive {
                self.given(&role)?
            } else {
                Vec::new()
            };
            let grants = self.grants(&role)?;
            let mut row = |grant: &Grant, has: bool, due: bool, why: Option<String>| {
                rows.push(
                    json!({"role": role, "path": grant.path, "rw": grant.rw, "until": grant.until,
                    "has": has, "due": due, "why": why}),
                );
            };
            for grant in &grants {
                let has = holds(&had, grant);
                // one that it has is not looked through again
                let why = match wanted.get(&role) {
                    _ if grant.is_over()? => Some("its time is over".to_owned()),
                    Some(file) if !has => self
                        .load_spec(file)
                        .and_then(|mut spec| self.lay(&mut spec, file, home, grant))
                        .err()
                        .map(|e| format!("{e:#}")),
                    _ => None,
                };
                let due = alive && has != why.is_none();
                row(grant, has, due, why);
            }
            for grant in had.iter().filter(|grant| !holds(&grants, grant)) {
                row(grant, true, true, Some("taken back".to_owned()));
            }
        }
        Ok(rows)
    }

    /// `show_grants` of who runs this.
    pub fn grants_now(&self) -> Result<Vec<Value>> {
        self.show_grants(&home()?, |role| {
            Ok(unit_state(&self.unit_name(role)?)? == Unit::Alive)
        })
    }

    /// `grant` of who runs this.
    pub fn grant_now(
        &self,
        spec_file: &Path,
        grant: &Grant,
    ) -> Result<()> {
        self.grant(&home()?, spec_file, grant)
    }
}

/// Whether the same folder is among them in the same mode. Its time may differ: that needs no new mount.
fn holds(
    grants: &[Grant],
    grant: &Grant,
) -> bool {
    grants
        .iter()
        .any(|g| g.path == grant.path && g.rw == grant.rw)
}
