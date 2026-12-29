//! What the screens of 1.0 ask of a running turn: to end it, to move its commands to the background,
//! to stop one of its agents. They write that into the pipe `in` beside the stream. It goes with `bus`.
//!
//! Every container of 1.0 can write there, so only these three are taken, built anew from the fields
//! they need: no one's words come in this way.

use std::collections::BTreeMap;
use std::ffi::CString;
use std::fs;
use std::fs::File;
use std::fs::OpenOptions;
use std::io;
use std::io::Read;
use std::os::fd::AsRawFd;
use std::os::fd::RawFd;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::FileTypeExt;
use std::os::unix::fs::MetadataExt;
use std::os::unix::fs::OpenOptionsExt;
use std::path::Path;

use anyhow::Context;
use anyhow::Result;
use anyhow::ensure;
use serde_json::Value;
use serde_json::json;

use crate::Store;

/// Bytes of one request, and of what is read of a pipe at once.
const LINE: usize = 4096;
const MOST: usize = 64 * 1024;

/// The pipes of the sessions, held open: who writes to one without a reader is told that claude
/// does not run.
#[derive(Default)]
pub struct Pipes(BTreeMap<String, Pipe>);

struct Pipe {
    file: File,
    /// The start of a line whose end has not come.
    rest: Vec<u8>,
}

/// Open the pipe, made if there is nothing. Opened for both ways, it never ends.
fn open(path: &Path) -> Result<File> {
    let name = CString::new(path.as_os_str().as_bytes())?;
    // SAFETY: `name` is a C string that lives over the call
    if unsafe { libc::mkfifo(name.as_ptr(), 0o600) } != 0 {
        let error = io::Error::last_os_error();
        ensure!(error.kind() == io::ErrorKind::AlreadyExists, error);
    }
    let file = OpenOptions::new()
        .read(true)
        .write(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(path)?;
    ensure!(file.metadata()?.file_type().is_fifo(), "not a pipe");
    Ok(file)
}

impl Pipe {
    /// Whether it is still the one that others find at `path`.
    fn is_at(
        &self,
        path: &Path,
    ) -> bool {
        let place = |m: fs::Metadata| (m.dev(), m.ino());
        let held = self.file.metadata().map(place).ok();
        held.is_some() && held == fs::symlink_metadata(path).map(place).ok()
    }

    /// The whole lines that came.
    fn lines(&mut self) -> Result<Vec<Vec<u8>>> {
        let mut bytes = vec![0; MOST];
        let n = match self.file.read(&mut bytes) {
            Ok(n) => n,
            Err(e) if e.kind() == io::ErrorKind::WouldBlock => 0,
            Err(e) => return Err(e.into()),
        };
        self.rest.extend_from_slice(&bytes[..n]);
        let mut lines: Vec<Vec<u8>> = self
            .rest
            .split(|&b| b == b'\n')
            .map(<[u8]>::to_vec)
            .collect();
        self.rest = lines.pop().unwrap_or_default();
        if self.rest.len() > LINE {
            self.rest.clear();
        }
        Ok(lines)
    }
}

/// The request in a line, if it is one of the three.
fn request(line: &[u8]) -> Option<Value> {
    if line.len() > LINE {
        return None;
    }
    let line: Value = serde_json::from_slice(line).ok()?;
    if line["type"] != "control_request" {
        return None;
    }
    let asked = &line["request"];
    match asked["subtype"].as_str()? {
        kind @ ("interrupt" | "background_tasks") => Some(json!({"subtype": kind})),
        kind @ "stop_task" => Some(json!({"subtype": kind, "task_id": asked["task_id"].as_str()?})),
        _ => None,
    }
}

impl Pipes {
    /// Pass on to the session's claude what was asked in the pipe of `folder`.
    pub fn take(
        &mut self,
        store: &mut Store,
        session: &str,
        folder: &Path,
    ) -> Result<()> {
        let path = folder.join("in");
        // one that cannot be read must not be waited for
        let held = self.0.remove(session).filter(|pipe| pipe.is_at(&path));
        let mut pipe = match held {
            Some(pipe) => pipe,
            None => Pipe {
                file: open(&path).with_context(|| path.display().to_string())?,
                rest: Vec::new(),
            },
        };
        let lines = pipe.lines()?;
        self.0.insert(session.to_owned(), pipe);
        for request in lines.iter().filter_map(|line| request(line)) {
            store.control(session, &request)?;
        }
        Ok(())
    }

    /// Close those of other sessions.
    pub(crate) fn keep(
        &mut self,
        is: impl Fn(&str) -> bool,
    ) {
        self.0.retain(|session, _| is(session));
    }

    /// Readable when something was asked.
    pub(crate) fn fds(&self) -> impl Iterator<Item = RawFd> {
        self.0.values().map(|pipe| pipe.file.as_raw_fd())
    }
}
