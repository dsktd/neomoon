//! The allowlist's lines and what a stream of an allowed node may reach, pure: no file, no
//! network (dev/spec/Forward/ is the model, tests/contract/forward-traces.json its vectors).
//!
//! A line is `<node id> <device> [flags] [+service ...]`: the device's rights, then the services
//! it may reach besides the gateway (tracker 642) and those that every allowed node may. A line with
//! a word this binary does not know is ignored, so an older binary refuses a node whose line names a
//! service (it reads `+graphs` as an unknown flag): a rollback fails closed.

use std::{fs, io::Write, os::unix::fs::OpenOptionsExt, path::Path, str::FromStr};

use anyhow::{Context, Result, bail, ensure};
use iroh::EndpointId;

pub const FLAGS: [&str; 4] = ["readonly", "secrets", "approve", "alarms"];
/// The target of the gateway, which every allowed node may reach.
pub const GATEWAY: &str = "gateway";

/// What a line of `allowed` grants its node.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    /// `<device> <flags>`, the flags joined by commas or `-`: what the gateway's tunnel hello names.
    pub device: String,
    /// The services the node may reach besides the gateway, as the line lists them.
    pub services: Vec<String>,
}

/// Where a stream goes.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Target {
    Gateway,
    /// The service's own socket in the proxy's `fwd/` directory, by its name alone.
    Service(String),
    /// The same in `fwd/all/`, whose services are for every allowed node.
    Every(String),
    Refuse,
}

/// The gateway's device name: `[a-z0-9][a-z0-9-]{0,31}`.
pub fn device_name(s: &str) -> bool {
    name(s, b"-")
}

/// A service's name: `[a-z0-9][a-z0-9_-]{0,31}`, not `gateway`.
pub fn service_name(s: &str) -> bool {
    name(s, b"_-") && s != GATEWAY
}

fn name(s: &str, more: &[u8]) -> bool {
    let ok = |b: &u8| b.is_ascii_lowercase() || b.is_ascii_digit();
    (1..=32).contains(&s.len())
        && s.bytes().next().is_some_and(|b| ok(&b))
        && s.bytes().all(|b| ok(&b) || more.contains(&b))
}

impl Entry {
    /// The device's name, the first word of `device`.
    pub fn name(&self) -> &str {
        self.device.split(' ').next().unwrap_or(&self.device)
    }

    /// Where a stream that asks for NAME goes. ALL is asked of a good service name only: whether
    /// that one is for every allowed node. It comes before the line, which may still list it.
    pub fn target(&self, name: &str, all: impl FnOnce(&str) -> bool) -> Target {
        if name == GATEWAY {
            Target::Gateway
        } else if !service_name(name) {
            Target::Refuse
        } else if all(name) {
            Target::Every(name.to_owned())
        } else if self.services.iter().any(|s| s == name) {
            Target::Service(name.to_owned())
        } else {
            Target::Refuse
        }
    }
}

/// One line of the allowlist, None for a blank or comment line.
pub fn parse_line(line: &str) -> Result<Option<(EndpointId, Entry)>> {
    let line = line.split('#').next().unwrap_or("");
    let mut words = line.split_whitespace();
    let Some(id) = words.next() else {
        return Ok(None);
    };
    let id = EndpointId::from_str(id).ok().context("bad node id")?;
    let name = words.next().context("no device name")?;
    ensure!(device_name(name), "bad device name {name:?}");
    let (mut flags, mut services) = (vec![], vec![]);
    for word in words {
        match word.strip_prefix('+') {
            Some(s) if service_name(s) => services.push(s.to_owned()),
            Some(_) => bail!("bad service {word:?}"),
            None if FLAGS.contains(&word) => flags.push(word),
            None => bail!("unknown flag {word:?}"),
        }
    }
    let flags = if flags.is_empty() {
        "-".to_owned()
    } else {
        flags.join(",")
    };
    let device = format!("{name} {flags}");
    Ok(Some((id, Entry { device, services })))
}

/// The entry of NODE in the allowlist TEXT: its first line that parses. BAD is told each line
/// that does not parse (its number from 1, and why).
pub fn lookup(
    text: &str,
    node: &EndpointId,
    mut bad: impl FnMut(usize, anyhow::Error),
) -> Option<Entry> {
    for (n, line) in text.lines().enumerate() {
        match parse_line(line) {
            Ok(Some((id, entry))) if id == *node => return Some(entry),
            Ok(_) => {}
            Err(e) => bad(n + 1, e),
        }
    }
    None
}

/// Write TEXT as the allowlist FILE in one step, owner only.
pub fn write(file: &Path, text: &str) -> Result<()> {
    let tmp = file.with_extension("new");
    let _ = fs::remove_file(&tmp);
    fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&tmp)
        .and_then(|mut f| f.write_all(text.as_bytes()))
        .and_then(|()| fs::rename(&tmp, file))
        .with_context(|| format!("writing {}", file.display()))
}

/// The services each device's lines of TEXT list, by device name, in file order.
pub fn forwards(text: &str) -> Vec<(String, Vec<String>)> {
    let mut all: Vec<(String, Vec<String>)> = vec![];
    for (_, e) in text.lines().filter_map(|l| parse_line(l).ok().flatten()) {
        match all.iter_mut().find(|(d, _)| d == e.name()) {
            Some((_, s)) => s.extend(e.services),
            None => all.push((e.name().to_owned(), e.services)),
        }
    }
    all
}

/// TEXT with SERVICE added to (ADD) or taken from the lines of the device DEVICE, comments and
/// every other line as they were. None when the lines already say that.
pub fn set_forward(text: &str, device: &str, service: &str, add: bool) -> Result<Option<String>> {
    ensure!(service_name(service), "bad service name {service:?}");
    let word = format!("+{service}");
    let (mut found, mut changed) = (false, false);
    let mut out = String::new();
    for line in text.lines() {
        let (code, comment) = line
            .split_once('#')
            .map_or((line, None), |(c, k)| (c, Some(k)));
        let mine = matches!(parse_line(line), Ok(Some((_, e))) if e.name() == device);
        if !mine {
            out.push_str(line);
        } else {
            found = true;
            let mut words: Vec<&str> = code.split_whitespace().collect();
            let had = words.contains(&word.as_str());
            if add && !had {
                words.push(&word);
            } else if !add {
                words.retain(|w| *w != word);
            }
            changed |= had != add;
            out.push_str(&words.join(" "));
            if let Some(k) = comment {
                out.push_str(&format!(" #{k}"));
            }
        }
        out.push('\n');
    }
    ensure!(found, "no device {device:?} in the allowlist");
    Ok(changed.then_some(out))
}

#[cfg(test)]
mod tests {
    use super::*;
    use iroh::SecretKey;

    /// Where a stream of NODE that asks for NAME goes, by the allowlist TEXT, when ALL are for
    /// every node.
    fn target(text: &str, all: &[&str], node: &EndpointId, name: &str) -> Target {
        lookup(text, node, |_, _| {})
            .map_or(Target::Refuse, |e| e.target(name, |s| all.contains(&s)))
    }

    fn node(i: u8) -> EndpointId {
        SecretKey::from_bytes(&[i + 1; 32]).public()
    }

    #[test]
    fn a_line_names_its_flags_and_services() {
        let a = node(0);
        let (id, e) = parse_line(&format!("{a} laptop readonly +graphs alarms +design # x"))
            .unwrap()
            .unwrap();
        assert_eq!(id, a);
        assert_eq!(e.device, "laptop readonly,alarms");
        assert_eq!(e.services, ["graphs", "design"]);
        assert_eq!(e.name(), "laptop");
        let (_, old) = parse_line(&format!("{a} neomoon-phone")).unwrap().unwrap();
        assert_eq!(
            (old.device.as_str(), old.services.len()),
            ("neomoon-phone -", 0)
        );
        assert!(parse_line("  # only a comment").unwrap().is_none());
        for bad in [
            "+Graphs",
            "+gateway",
            "+",
            "+a/b",
            "+-x",
            "+../x",
            "graphs",
            "+abcdefghijklmnopqrstuvwxyz0123456",
        ] {
            assert!(parse_line(&format!("{a} laptop {bad}")).is_err(), "{bad}");
        }
        assert!(
            parse_line(&format!("{a} +graphs")).is_err(),
            "a service is no device name"
        );
    }

    #[test]
    fn forwards_are_added_and_taken_off_one_device() {
        let (a, b) = (node(0), node(1));
        let text = format!("# keep\n{a} laptop readonly # mine\nbad line\n{b} tab +graphs\n");
        let added = set_forward(&text, "laptop", "design", true)
            .unwrap()
            .unwrap();
        assert_eq!(
            added,
            format!("# keep\n{a} laptop readonly +design # mine\nbad line\n{b} tab +graphs\n")
        );
        assert_eq!(set_forward(&added, "laptop", "design", true).unwrap(), None);
        assert_eq!(
            set_forward(&added, "laptop", "graphs", false).unwrap(),
            None
        );
        assert_eq!(
            set_forward(&added, "laptop", "design", false)
                .unwrap()
                .unwrap(),
            text
        );
        assert!(set_forward(&text, "phone", "x", true).is_err());
        assert!(set_forward(&text, "laptop", "Bad", true).is_err());
        assert!(set_forward(&text, "laptop", "gateway", true).is_err());
        assert_eq!(
            forwards(&added),
            [
                ("laptop".into(), vec!["design".to_owned()]),
                ("tab".into(), vec!["graphs".to_owned()])
            ]
        );
    }

    #[test]
    fn a_node_reaches_the_gateway_and_its_listed_services_only() {
        let (a, b) = (node(0), node(1));
        let text = format!("{a} laptop +graphs\n{b} tab\n{a} laptop +design\n");
        assert_eq!(target(&text, &[], &a, "gateway"), Target::Gateway);
        assert_eq!(
            target(&text, &[], &a, "graphs"),
            Target::Service("graphs".into())
        );
        assert_eq!(
            target(&text, &[], &a, "design"),
            Target::Refuse,
            "the first line counts"
        );
        assert_eq!(target(&text, &[], &b, "graphs"), Target::Refuse);
        assert_eq!(target(&text, &[], &b, "gateway"), Target::Gateway);
        assert_eq!(target(&text, &[], &node(2), "gateway"), Target::Refuse);
        for bad in ["", "Graphs", "../graphs", "graphs.sock", "graphs/x"] {
            assert_eq!(target(&text, &[], &a, bad), Target::Refuse, "{bad:?}");
        }
    }

    /// The vectors of the Lean model (dev/spec/Forward/Vectors.lean), through parse_line and target.
    /// NEOMOON_FORWARD_TRACES names the file (dev/neom-spec sets it, and then it must be there);
    /// without it the repository's copy is read when there is one (not in a Nix build's source).
    #[test]
    fn traces_of_the_lean_model_replay() {
        let path = match std::env::var_os("NEOMOON_FORWARD_TRACES") {
            Some(p) => std::path::PathBuf::from(p),
            None => {
                let p = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                    .join("../../../tests/contract/forward-traces.json");
                if !p.exists() {
                    eprintln!("no {}: traces not replayed", p.display());
                    return;
                }
                p
            }
        };
        let json: serde_json::Value =
            serde_json::from_slice(&std::fs::read(&path).expect("the traces")).unwrap();
        let traces = json["traces"].as_array().unwrap();
        assert!(!traces.is_empty());
        for t in traces {
            let name = t["name"].as_str().unwrap();
            let id = |v: &serde_json::Value| node(v.as_u64().unwrap() as u8);
            let mut text = String::new();
            for l in t["lines"].as_array().unwrap() {
                let words: Vec<&str> = l["words"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .map(|w| w.as_str().unwrap())
                    .collect();
                let line = format!("{} {}", id(&l["node"]), words.join(" "));
                let got = parse_line(&line).ok().flatten().map(|(n, e)| {
                    assert_eq!(n, id(&l["node"]), "{name}: {line}");
                    serde_json::json!({"device": e.device, "services": e.services})
                });
                assert_eq!(got.unwrap_or_default(), l["parsed"], "{name}: {line}");
                text.push_str(&line);
                text.push('\n');
            }
            let all: Vec<&str> = t["all"]
                .as_array()
                .unwrap()
                .iter()
                .map(|s| s.as_str().unwrap())
                .collect();
            for q in t["asks"].as_array().unwrap() {
                let want = q["target"].as_str().unwrap();
                let got = match target(&text, &all, &id(&q["node"]), q["name"].as_str().unwrap()) {
                    Target::Gateway => "gateway".to_owned(),
                    Target::Service(s) => format!("service {s}"),
                    Target::Every(s) => format!("every {s}"),
                    Target::Refuse => "refuse".to_owned(),
                };
                assert_eq!(got, want, "{name}: {q}");
            }
        }
    }
}
