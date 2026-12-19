//! Pairing over iroh (docs/iroh-tunnel.md, "Pairing"). A node that is not allowed yet may open
//! one connection on PAIR_ALPN and send one line, a pairing code the desktop made
//! (neomoon-devices-pair writes it to the gateway's pair/ directory). The code is claimed the
//! way the gateway claims it: renamed first, so it is used at most once and a wrong secret uses
//! it up too. A good code adds `<node id> <device> [flags]` to `allowed`, the node id being the
//! one the handshake proved, never one the client names. Nothing of the gateway is reachable on
//! this ALPN.

use std::{
    fs,
    io::Write,
    os::unix::fs::OpenOptionsExt,
    path::Path,
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use anyhow::{Context, Result, anyhow, ensure};
use iroh::{EndpointId, endpoint::Connection};
use sha2::{Digest, Sha256};
use tokio::time::{sleep, timeout};

use crate::{device_name, parse_line};

pub const PAIR_ALPN: &[u8] = b"neomoon-pair/1";
const UNKNOWN: &str = "unknown, used or expired pairing code";
/// The flags of a pairing as `allowed` words, in the gateway's order.
const PAIR_FLAGS: [&str; 3] = ["readonly", "secrets", "alarms"];

/// A pairing's id: what the desktop names its file by.
fn pair_id(s: &str) -> bool {
    (16..=32).contains(&s.len())
        && s.bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit())
}

/// Equal in time that does not depend on where A and B differ.
pub fn same(a: &[u8], b: &[u8]) -> bool {
    a.len() == b.len() && a.iter().zip(b).fold(0, |acc, (x, y)| acc | (x ^ y)) == 0
}

/// Claim the pairing of CODE (`<id>.<secret>`) in DIR at NOW (Unix seconds) and return the
/// device it is for as the words of an `allowed` line: the name, then its flags.
pub fn redeem(dir: &Path, code: &str, now: u64) -> Result<String> {
    let (id, secret) = code.trim().split_once('.').context(UNKNOWN)?;
    ensure!(pair_id(id) && !secret.is_empty(), UNKNOWN);
    let _ = fs::remove_file(dir.join(format!("{id}.line"))); // the page goes with the first try
    let claimed = dir.join(format!("{id}.json.used"));
    fs::rename(dir.join(format!("{id}.json")), &claimed).context(UNKNOWN)?;
    let text = fs::read_to_string(&claimed);
    let _ = fs::remove_file(&claimed);
    let pairing: serde_json::Value =
        serde_json::from_str(&text.context(UNKNOWN)?).context(UNKNOWN)?;
    let hash: String = Sha256::digest(secret.as_bytes())
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect();
    let want = pairing["sha256"].as_str().unwrap_or("");
    ensure!(
        pairing["expires"].as_u64().is_some_and(|e| now < e)
            && same(hash.as_bytes(), want.as_bytes()),
        UNKNOWN
    );
    let name = match pairing["name"].as_str().unwrap_or("") {
        "phone" => "neomoon-phone", // a pairing made for phone is for neomoon-phone, as the gateway has it
        name => name,
    };
    ensure!(
        device_name(name) && name != "host" && name != "neomoon-desktop",
        UNKNOWN
    );
    let mut words = vec![name];
    words.extend(
        PAIR_FLAGS
            .iter()
            .filter(|f| pairing[**f].as_bool() == Some(true)),
    );
    Ok(words.join(" "))
}

/// Make `<ID> <DEVICE>` the line of ID in the allowlist FILE, in one step and owner only. A line
/// of the same node or of the same device name goes: a device paired again has its new key, and
/// its old one is refused from then on. Comments and lines that do not parse stay.
pub fn allow(file: &Path, id: &EndpointId, device: &str) -> Result<()> {
    let name = device.split_whitespace().next();
    let text = fs::read_to_string(file).unwrap_or_default();
    let mut out: String = text
        .lines()
        .filter(|line| match parse_line(line) {
            Ok(Some((other, dev))) => other != *id && dev.split(' ').next() != name,
            _ => true,
        })
        .map(|line| format!("{line}\n"))
        .collect();
    out.push_str(&format!("{id} {device}\n"));
    let tmp = file.with_extension("new");
    let _ = fs::remove_file(&tmp);
    fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&tmp)
        .and_then(|mut f| f.write_all(out.as_bytes()))
        .and_then(|()| fs::rename(&tmp, file))
        .with_context(|| format!("writing {}", file.display()))
}

/// Answer the one pairing stream of CONN: redeem its code in PAIRS, add the node to ALLOWED.
pub async fn serve(conn: Connection, pairs: &Path, allowed: &Path) -> Result<()> {
    let id = conn.remote_id();
    let (mut send, mut recv) = conn.accept_bi().await?;
    let code = timeout(Duration::from_secs(10), recv.read_to_end(128))
        .await
        .map_err(|_| anyhow!("no code within 10 s"))??;
    let now = SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs();
    let answer = match redeem(pairs, &String::from_utf8_lossy(&code), now) {
        Ok(device) => match allow(allowed, &id, &device) {
            Ok(()) => {
                eprintln!("neomoon-iroh: paired {id} as {device}");
                format!("ok {device}\n")
            }
            Err(e) => {
                eprintln!("neomoon-iroh: pairing {id}: {e:#}");
                "no the host could not write its allowlist\n".to_owned()
            }
        },
        Err(e) => {
            eprintln!("neomoon-iroh: pairing from {id} refused: {e:#}");
            sleep(Duration::from_secs(1)).await; // a guess costs a second, on top of the code being used up
            format!("no {e}\n")
        }
    };
    send.write_all(answer.as_bytes()).await?;
    send.finish()?;
    let _ = timeout(Duration::from_secs(5), conn.closed()).await;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use iroh::SecretKey;

    fn pairing(dir: &Path, id: &str, secret: &str, name: &str, expires: u64, readonly: bool) {
        let hash: String = Sha256::digest(secret.as_bytes())
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect();
        let json = format!(
            r#"{{"name":"{name}","sha256":"{hash}","created":1,"expires":{expires},"secrets":false,"readonly":{readonly},"alarms":true}}"#
        );
        fs::write(dir.join(format!("{id}.json")), json).unwrap();
        fs::write(dir.join(format!("{id}.line")), "line").unwrap();
    }

    fn tmp(name: &str) -> std::path::PathBuf {
        let dir =
            std::env::temp_dir().join(format!("neomoon-iroh-test-{name}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn a_code_pairs_once() {
        let dir = tmp("once");
        pairing(&dir, "0123456789abcdef", "s3cret", "phone", 100, true);
        assert_eq!(
            redeem(&dir, "0123456789abcdef.s3cret\n", 50).unwrap(),
            "neomoon-phone readonly alarms"
        );
        assert!(redeem(&dir, "0123456789abcdef.s3cret", 50).is_err(), "used");
        assert!(!dir.join("0123456789abcdef.line").exists());
        assert_eq!(fs::read_dir(&dir).unwrap().count(), 0);
    }

    #[test]
    fn a_wrong_secret_uses_the_code_up() {
        let dir = tmp("wrong");
        pairing(&dir, "0123456789abcdef", "s3cret", "tab", 100, false);
        assert!(redeem(&dir, "0123456789abcdef.guess", 50).is_err());
        assert!(redeem(&dir, "0123456789abcdef.s3cret", 50).is_err());
    }

    #[test]
    fn an_expired_or_bad_pairing_is_refused() {
        let dir = tmp("expired");
        pairing(&dir, "0123456789abcdef", "s3cret", "tab", 100, false);
        assert!(redeem(&dir, "0123456789abcdef.s3cret", 100).is_err());
        pairing(
            &dir,
            "0123456789abcdee",
            "s3cret",
            "neomoon-desktop",
            100,
            false,
        );
        assert!(redeem(&dir, "0123456789abcdee.s3cret", 50).is_err());
        for code in [
            "",
            "nodot",
            "../../etc.x",
            "0123456789ABCDEF.s",
            "0123456789abcdef.",
        ] {
            assert!(redeem(&dir, code, 50).is_err(), "{code}");
        }
    }

    #[test]
    fn allow_replaces_the_node_and_the_device() {
        let dir = tmp("allow");
        let file = dir.join("allowed");
        let (a, b) = (
            SecretKey::generate().public(),
            SecretKey::generate().public(),
        );
        fs::write(
            &file,
            format!("# head\n{a} tab\n{b} neomoon-phone readonly\nnot a line\n"),
        )
        .unwrap();
        let c = SecretKey::generate().public();
        allow(&file, &c, "neomoon-phone alarms").unwrap();
        assert_eq!(
            fs::read_to_string(&file).unwrap(),
            format!("# head\n{a} tab\nnot a line\n{c} neomoon-phone alarms\n")
        );
        allow(&file, &a, "laptop").unwrap();
        assert_eq!(
            fs::read_to_string(&file).unwrap(),
            format!("# head\nnot a line\n{c} neomoon-phone alarms\n{a} laptop\n")
        );
        use std::os::unix::fs::PermissionsExt;
        assert_eq!(
            fs::metadata(&file).unwrap().permissions().mode() & 0o777,
            0o600
        );
    }
}
