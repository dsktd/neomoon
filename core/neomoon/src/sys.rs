//! The few system calls that `serve` and the starter share: the listening socket, signals as a
//! descriptor, and waiting on several descriptors.

use std::env;
use std::fs;
use std::fs::File;
use std::fs::TryLockError;
use std::io;
use std::io::Read;
use std::os::fd::AsRawFd;
use std::os::fd::FromRawFd;
use std::os::fd::RawFd;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::net::UnixListener;
use std::os::unix::net::UnixStream;
use std::path::Path;
use std::time::Duration;

use anyhow::Result;
use anyhow::ensure;

/// The socket's name in the state directory.
pub const SOCKET: &str = "neomoon.sock";

/// The socket that was passed as descriptor 3 (the systemd protocol), else one bound here.
pub fn listener(dir: &Path) -> Result<UnixListener> {
    let ours = env::var("LISTEN_PID").is_ok_and(|pid| pid == std::process::id().to_string());
    let passed = env::var("LISTEN_FDS").is_ok_and(|n| n.parse::<u32>().is_ok_and(|n| n > 0));
    if ours && passed {
        // SAFETY: no pointers
        if unsafe { libc::fcntl(3, libc::F_SETFD, libc::FD_CLOEXEC) } != 0 {
            return Err(io::Error::last_os_error().into());
        }
        // SAFETY: the caller of this program passed it to be owned here, once
        return Ok(unsafe { UnixListener::from_raw_fd(3) });
    }
    fs::create_dir_all(dir)?;
    let path = dir.join(SOCKET);
    ensure!(
        UnixStream::connect(&path).is_err(),
        "{} is served already",
        path.display()
    );
    let _ = fs::remove_file(&path);
    Ok(UnixListener::bind(&path)?)
}

/// Connect without ever waiting, and give a non-blocking stream: `UnixStream::connect` waits
/// while the listener's queue is full.
pub fn connect(path: &Path) -> io::Result<UnixStream> {
    let kind = libc::SOCK_STREAM | libc::SOCK_CLOEXEC | libc::SOCK_NONBLOCK;
    // SAFETY: no pointers
    let fd = unsafe { libc::socket(libc::AF_UNIX, kind, 0) };
    if fd < 0 {
        return Err(io::Error::last_os_error());
    }
    // SAFETY: a new descriptor that nothing else owns
    let stream = unsafe { UnixStream::from_raw_fd(fd) };
    // SAFETY: all zero is an address without a name
    let mut address: libc::sockaddr_un = unsafe { std::mem::zeroed() };
    address.sun_family = libc::AF_UNIX as libc::sa_family_t;
    let name = path.as_os_str().as_bytes();
    // a zero must stay behind it
    if name.len() >= address.sun_path.len() {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    for (to, &from) in address.sun_path.iter_mut().zip(name) {
        *to = from as libc::c_char;
    }
    let size = size_of::<libc::sockaddr_un>() as libc::socklen_t;
    // SAFETY: the pointer and length are those of `address`
    if unsafe { libc::connect(fd, (&raw const address).cast(), size) } != 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(stream)
}

/// Take the flock of a file if nobody else holds it. Held until the file is closed.
pub fn try_lock(file: &File) -> io::Result<bool> {
    match file.try_lock() {
        Ok(()) => Ok(true),
        Err(TryLockError::WouldBlock) => Ok(false),
        Err(TryLockError::Error(e)) => Err(e),
    }
}

/// Have the disk hold room for `more` bytes behind the file's end; its length stays. So a write of
/// them does not stop half way on a full disk.
pub fn reserve(
    file: &File,
    more: usize,
) -> io::Result<()> {
    let len = file.metadata()?.len() as libc::off_t;
    let mode = libc::FALLOC_FL_KEEP_SIZE;
    // SAFETY: no pointers
    if unsafe { libc::fallocate(file.as_raw_fd(), mode, len, more as libc::off_t) } == 0 {
        return Ok(());
    }
    let error = io::Error::last_os_error();
    // a file system that cannot is written to without
    if error.raw_os_error() == Some(libc::EOPNOTSUPP) {
        return Ok(());
    }
    Err(error)
}

/// A time as the user's clock shows it, to the minute.
pub fn local_time(seconds: i64) -> io::Result<String> {
    let mut text = [0u8; 32];
    // SAFETY: the pointers live over the calls, and the length is that of `text`
    let len = unsafe {
        let mut time: libc::tm = std::mem::zeroed();
        if libc::localtime_r(&seconds, &mut time).is_null() {
            return Err(io::Error::last_os_error());
        }
        let format = c"%Y-%m-%d %H:%M".as_ptr();
        libc::strftime(text.as_mut_ptr().cast(), text.len(), format, &time)
    };
    Ok(String::from_utf8_lossy(&text[..len]).into_owned())
}

/// Block these signals and give a descriptor to read them from.
pub fn signals(list: &[i32]) -> Result<File> {
    // SAFETY: the set is made empty before it is used; the pointers live over the calls
    let fd = unsafe {
        let mut set: libc::sigset_t = std::mem::zeroed();
        libc::sigemptyset(&mut set);
        for &signal in list {
            libc::sigaddset(&mut set, signal);
        }
        if libc::sigprocmask(libc::SIG_BLOCK, &set, std::ptr::null_mut()) != 0 {
            return Err(io::Error::last_os_error().into());
        }
        libc::signalfd(-1, &set, libc::SFD_CLOEXEC | libc::SFD_NONBLOCK)
    };
    if fd < 0 {
        return Err(io::Error::last_os_error().into());
    }
    // SAFETY: a new descriptor that nothing else owns
    Ok(unsafe { File::from_raw_fd(fd) })
}

/// The numbers of the signals that have arrived.
pub fn taken(mut signals: &File) -> Vec<i32> {
    let mut list = Vec::new();
    // one signalfd_siginfo, whose first field is the number
    let mut info = [0u8; 128];
    while signals.read(&mut info).is_ok_and(|n| n == info.len()) {
        list.push(i32::from_ne_bytes([info[0], info[1], info[2], info[3]]));
    }
    list
}

/// Wait until one of them can be read or the time is over; says which can.
pub fn poll(
    fds: &[RawFd],
    time: Option<Duration>,
) -> Result<Vec<bool>> {
    let mut polled: Vec<libc::pollfd> = fds
        .iter()
        .map(|&fd| libc::pollfd {
            fd,
            events: libc::POLLIN,
            revents: 0,
        })
        .collect();
    // rounded up, so that the time is over when this returns
    let ms = time.map_or(-1, |t| {
        t.as_micros().div_ceil(1000).min(i32::MAX as u128) as i32
    });
    // SAFETY: the pointer and length are those of `polled`
    if unsafe { libc::poll(polled.as_mut_ptr(), polled.len() as libc::nfds_t, ms) } < 0 {
        let error = io::Error::last_os_error();
        ensure!(error.kind() == io::ErrorKind::Interrupted, error);
    }
    Ok(polled.iter().map(|p| p.revents != 0).collect())
}
