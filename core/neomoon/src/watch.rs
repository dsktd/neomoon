//! Wait for a directory's files to change, by inotify.

use std::ffi::CString;
use std::fs::File;
use std::io;
use std::io::Read;
use std::os::fd::AsRawFd;
use std::os::fd::FromRawFd;
use std::os::fd::RawFd;
use std::os::unix::ffi::OsStrExt;
use std::path::Path;

use anyhow::Result;

pub struct Watch(File);

/// Readable when a `wait` would not block.
impl AsRawFd for Watch {
    fn as_raw_fd(&self) -> RawFd {
        self.0.as_raw_fd()
    }
}

impl Watch {
    /// What changes from here on is kept until the next `wait`, so watch first and read then.
    pub fn new(dir: &Path) -> Result<Watch> {
        // SAFETY: no pointers
        let fd = unsafe { libc::inotify_init1(libc::IN_CLOEXEC) };
        if fd < 0 {
            return Err(io::Error::last_os_error().into());
        }
        // SAFETY: a new descriptor that nothing else owns
        let watch = Watch(unsafe { File::from_raw_fd(fd) });
        watch.add(dir)?;
        Ok(watch)
    }

    /// Watch one more directory; one that is watched already stays so.
    pub fn add(
        &self,
        dir: &Path,
    ) -> Result<()> {
        let path = CString::new(dir.as_os_str().as_bytes())?;
        let mask = libc::IN_MODIFY | libc::IN_CREATE | libc::IN_MOVED_TO | libc::IN_DELETE;
        // SAFETY: `path` is a C string that lives over the call
        if unsafe { libc::inotify_add_watch(self.0.as_raw_fd(), path.as_ptr(), mask) } < 0 {
            return Err(io::Error::last_os_error().into());
        }
        Ok(())
    }

    /// Block until something changed. The events only wake; what changed is read from the files.
    pub fn wait(&mut self) -> Result<()> {
        let mut events = [0u8; 4096];
        loop {
            match self.0.read(&mut events) {
                Ok(_) => return Ok(()),
                Err(e) if e.kind() == io::ErrorKind::Interrupted => {}
                Err(e) => return Err(e.into()),
            }
        }
    }
}
