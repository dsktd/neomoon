//! The ready mark (docs/host-packages.md, "The ready mark"): what a host says it runs and has built for
//! another one, with the commits for it. The user's own script writes it there, as three files in
//! ~/.local/state/neomoon/ready/, and here they are only read and sent. No git runs, and no container sees
//! the files. What the mark means is between the scripts of the two hosts; of it only `files` is read here.
//!
//!   {"ready": true}               between hosts, for one with `packages`; answered by `{"ok": MARK}` and
//!                                 then the bytes of FILES, each as long as MARK says, or `{"refused": WHY}`
//!   {"ready": true, "host": H}    the same on a socket of its own, $XDG_RUNTIME_DIR/neomoon-run/sock. What
//!                                 comes is installed, and a container could put its own socket in the place of
//!                                 the one in ~/claude. This one is in no container
//!
//!   neomoon-run ready HOST DIR    asks there and writes the files into DIR, the mark last

use std::{
    env,
    ffi::OsString,
    fs,
    os::unix::fs::DirBuilderExt,
    path::{Path, PathBuf},
    sync::Arc,
    time::Duration,
};

use anyhow::{Context, Result, ensure};
use iroh::Endpoint;
use serde_json::{Value, json};
use tokio::{
    io::{AsyncReadExt, AsyncWrite, AsyncWriteExt, join},
    net::{UnixListener, UnixStream},
    time::{sleep, timeout},
};

use super::{CONNECT, FETCH, Unit, fetch, line, listen, refused, say};

const MARK: &str = "mark.json";
const FILES: [&str; 2] = ["dotfiles.bundle", "neomoon.bundle"];

/// How many bytes MARK says that the file NAME has.
fn size(mark: &Value, name: &str) -> Result<u64> {
    mark["files"][name]["size"]
        .as_u64()
        .with_context(|| format!("the ready mark there names no {name}"))
}

/// The mark in DIR and its files, when all of it is there.
fn read(dir: &Path) -> Result<(Value, Vec<Vec<u8>>)> {
    let text = fs::read(dir.join(MARK))
        .ok()
        .context("there is no ready mark there")?;
    let mark: Value = serde_json::from_slice(&text)
        .ok()
        .context("the ready mark there is not whole")?;
    let files = FILES.iter().map(|name| {
        let bytes = fs::read(dir.join(name)).unwrap_or_default();
        ensure!(
            bytes.len() as u64 == size(&mark, name)?,
            "the {name} there is not the one of the ready mark"
        );
        Ok(bytes)
    });
    let files = files.collect::<Result<_>>()?;
    Ok((mark, files))
}

/// Send the mark in DIR to W, or why there is none, and say how it went.
pub async fn send(dir: &Path, w: &mut (impl AsyncWrite + Unpin)) -> Result<String> {
    match read(dir) {
        Ok((mark, files)) => {
            say(w, json!({"ok": mark})).await?;
            for bytes in &files {
                w.write_all(bytes).await?;
            }
            Ok("sent".into())
        }
        Err(e) => {
            say(w, refused(&format!("{e:#}"))).await?;
            Ok(format!("refused: {e:#}"))
        }
    }
}

/// Where the unit is asked for another host's mark. RUNTIME is $XDG_RUNTIME_DIR: without it there is no
/// other place to look.
pub fn socket(runtime: Option<OsString>) -> Result<PathBuf> {
    let runtime = runtime
        .filter(|dir| !dir.is_empty())
        .context("no XDG_RUNTIME_DIR")?;
    Ok(PathBuf::from(runtime).join("neomoon-run/sock"))
}

/// Answer on that socket. The unit goes on without it.
pub async fn serve(endpoint: Endpoint, unit: Arc<Unit>) {
    let bound = socket(env::var_os("XDG_RUNTIME_DIR")).and_then(|socket| {
        let dir = socket.parent().context("no directory")?;
        fs::DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(dir)?;
        listen(dir)
    });
    let listener: UnixListener = match bound {
        Ok((_, listener)) => listener,
        Err(e) => return eprintln!("neomoon-run: no ready mark can be asked for: {e:#}"),
    };
    loop {
        let Ok((stream, _)) = listener.accept().await else {
            sleep(Duration::from_secs(1)).await;
            continue;
        };
        let (endpoint, unit) = (endpoint.clone(), unit.clone());
        tokio::spawn(async move {
            if let Err(e) = ask(stream, &endpoint, &unit).await {
                eprintln!("neomoon-run: ready: {e:#}");
            }
        });
    }
}

/// One request on that socket.
async fn ask(stream: UnixStream, endpoint: &Endpoint, unit: &Unit) -> Result<()> {
    let (r, w) = stream.into_split();
    let (request, r) = timeout(CONNECT, line(r)).await??;
    let mut w = join(r, w);
    let name = request["host"].as_str().unwrap_or("");
    let why = match unit.hosts.get(name) {
        _ if request["ready"] != json!(true) => "this socket is for the ready mark only".into(),
        None => format!("no host {name:?} in this one's config"),
        Some(host) if host.packages.is_none() => {
            format!("{name}: this host does not share its packages with it")
        }
        Some(host) => match fetch(endpoint, host.id, json!({"ready": true}), &mut w, FETCH).await {
            Ok(()) => return Ok(()),
            Err(e) => format!("{name}: {e:#}"),
        },
    };
    say(&mut w, refused(&why)).await
}

/// Ask for the mark of HOST through SOCKET and write its files into DIR.
pub async fn take(socket: &Path, host: &str, dir: &Path) -> Result<()> {
    let mut unit = UnixStream::connect(socket)
        .await
        .context("the unit neomoon-run does not run here, or is older than this")?;
    say(&mut unit, json!({"ready": true, "host": host})).await?;
    unit.shutdown().await?;
    let (said, mut rest) = line(unit)
        .await
        .with_context(|| format!("{host} gave no answer: its Neomoon may be older than this"))?;
    let mark = &said["ok"];
    ensure!(
        mark.is_object(),
        "{}",
        said["refused"].as_str().unwrap_or("that is no answer")
    );
    for name in FILES {
        let (size, mut bytes) = (size(mark, name)?, vec![]);
        (&mut rest).take(size).read_to_end(&mut bytes).await?;
        ensure!(
            bytes.len() as u64 == size,
            "the connection ended before all of {name} was here"
        );
        fs::write(dir.join(name), bytes)?;
    }
    Ok(fs::write(dir.join(MARK), mark.to_string())?)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tests::{asked, endpoint, one};

    /// A directory of the test NAME with a whole mark in it.
    fn marked(name: &str) -> PathBuf {
        let dir = env::temp_dir().join(format!("nr-ready-{}-{name}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join("dotfiles.bundle"), b"one\n\xff").unwrap();
        fs::write(dir.join("neomoon.bundle"), b"two").unwrap();
        let mark = json!({"time": "now", "files": {"dotfiles.bundle": {"size": 5}, "neomoon.bundle": {"size": 3}}});
        fs::write(dir.join(MARK), mark.to_string()).unwrap();
        dir
    }

    /// Ask, through both ends, a host that has the mark of FROM and shares its packages if SHARES; the files go
    /// into FROM/got.
    async fn taken(from: &Path, shares: bool) -> Result<()> {
        let (client, server) = (endpoint().await, endpoint().await);
        let mut hosts = one(client.id(), true);
        hosts.get_mut("laptop").unwrap().packages = shares.then_some(1);
        let mut unit = Arc::into_inner(Unit::new(hosts)).unwrap();
        unit.ready = from.to_owned();
        let addr = server.addr();
        tokio::spawn(async move {
            let conn = server.accept().await.unwrap().await.unwrap();
            let _ = crate::serve(conn, Arc::new(unit)).await;
        });
        let listener = UnixListener::bind(from.join("sock")).unwrap();
        tokio::spawn(async move {
            let (stream, _) = listener.accept().await.unwrap();
            let (r, w) = stream.into_split();
            let (request, r) = line(r).await.unwrap();
            assert_eq!(request, json!({"ready": true, "host": "desktop"}));
            fetch(
                &client,
                addr,
                json!({"ready": true}),
                &mut join(r, w),
                FETCH,
            )
            .await
            .unwrap();
        });
        fs::create_dir(from.join("got")).unwrap();
        timeout(
            Duration::from_secs(10),
            take(&from.join("sock"), "desktop", &from.join("got")),
        )
        .await?
    }

    #[tokio::test]
    async fn a_whole_mark_arrives_as_it_is() {
        let dir = marked("whole");
        taken(&dir, true).await.unwrap();
        for name in FILES {
            assert_eq!(
                fs::read(dir.join("got").join(name)).unwrap(),
                fs::read(dir.join(name)).unwrap()
            );
        }
        let mark = |dir: &Path| {
            serde_json::from_slice::<Value>(&fs::read(dir.join(MARK)).unwrap()).unwrap()
        };
        assert_eq!(mark(&dir.join("got")), mark(&dir));
        fs::remove_dir_all(&dir).unwrap();
    }

    #[tokio::test]
    async fn a_mark_that_is_missing_half_written_or_not_shared_is_refused_and_leaves_nothing() {
        type Spoil = fn(&Path);
        let cases: [(&str, bool, Spoil, &str); 5] = [
            ("shut", false, |_| {}, "does not share its packages"),
            (
                "none",
                true,
                |dir| fs::remove_file(dir.join(MARK)).unwrap(),
                "no ready mark",
            ),
            (
                "half",
                true,
                |dir| fs::write(dir.join(MARK), "{\"files\": {").unwrap(),
                "not whole",
            ),
            (
                "gone",
                true,
                |dir| fs::remove_file(dir.join("neomoon.bundle")).unwrap(),
                "not the one",
            ),
            (
                "newer",
                true,
                |dir| {
                    fs::write(dir.join("dotfiles.bundle"), "other")
                        .and_then(|()| fs::write(dir.join("neomoon.bundle"), "longer"))
                        .unwrap()
                },
                "not the one",
            ),
        ];
        for (name, shares, spoil, why) in cases {
            let dir = marked(name);
            spoil(&dir);
            let said = format!("{:#}", taken(&dir, shares).await.unwrap_err());
            assert!(said.contains(why), "{name}: {said}");
            assert_eq!(fs::read_dir(dir.join("got")).unwrap().count(), 0, "{name}");
            fs::remove_dir_all(&dir).unwrap();
        }
    }

    #[tokio::test]
    async fn a_mark_is_asked_for_only_on_its_own_socket_and_of_a_host_with_packages() {
        let id = iroh::SecretKey::generate().public();
        let unit = Unit::new(one(id, true));
        let request = json!({"ready": true, "host": "laptop"});
        assert!(
            asked(&unit, request.clone(), false).await["refused"].is_string(),
            "the containers' socket"
        );
        for (request, why) in [
            (request, "does not share its packages"),
            (json!({"ready": true, "host": "x"}), "no host"),
            (
                json!({"host": "laptop", "argv": ["uptime"]}),
                "ready mark only",
            ),
        ] {
            let (ours, mut own) = UnixStream::pair().unwrap();
            say(&mut own, request).await.unwrap();
            ask(ours, &endpoint().await, &unit).await.unwrap();
            let said = line(own).await.unwrap().0;
            assert!(said["refused"].as_str().unwrap().contains(why), "{said}");
        }
    }
}
