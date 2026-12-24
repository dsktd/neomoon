//! The host's addresses the node offers to clients for a direct path (docs/iroh-tunnel.md): those
//! of NEOMOON_IROH_ADDRS, set for good, and those of `lan-addrs` in the service directory, which
//! the host service rewrites when the host's network changes (lib/lan.nu).

use std::{collections::BTreeSet, net::SocketAddr};

/// The addresses of `lan-addrs`, one `ip:port` a line; `#` starts a comment. A line that is no
/// address goes to `bad` (its number and text) and is skipped.
pub fn parse(text: &str, mut bad: impl FnMut(usize, &str)) -> BTreeSet<SocketAddr> {
    let mut addrs = BTreeSet::new();
    for (n, line) in text.lines().enumerate() {
        let line = line.split('#').next().unwrap_or("").trim();
        if line.is_empty() {
            continue;
        }
        match line.parse() {
            Ok(addr) => {
                addrs.insert(addr);
            }
            Err(_) => bad(n + 1, line),
        }
    }
    addrs
}

/// What of the file is offered, beside the fixed addresses.
#[derive(Debug, Default)]
pub struct Offered {
    fixed: BTreeSet<SocketAddr>,
    text: String,
    file: BTreeSet<SocketAddr>,
}

/// The addresses to stop offering and to start offering.
#[derive(Debug, PartialEq)]
pub struct Change {
    pub remove: Vec<SocketAddr>,
    pub add: Vec<SocketAddr>,
}

impl Offered {
    pub fn new(fixed: BTreeSet<SocketAddr>) -> Self {
        Offered {
            fixed,
            ..Default::default()
        }
    }

    /// Take TEXT, the file's content now (empty when there is none), and say what changes. A fixed
    /// address is never added or removed. Bad lines are told once, when the content changes.
    pub fn update(&mut self, text: &str, bad: impl FnMut(usize, &str)) -> Change {
        if text == self.text {
            return Change {
                remove: Vec::new(),
                add: Vec::new(),
            };
        }
        let new: BTreeSet<_> = parse(text, bad).difference(&self.fixed).copied().collect();
        let change = Change {
            remove: self.file.difference(&new).copied().collect(),
            add: new.difference(&self.file).copied().collect(),
        };
        self.text = text.to_owned();
        self.file = new;
        change
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn addr(s: &str) -> SocketAddr {
        s.parse().unwrap()
    }

    #[test]
    fn lines_are_addresses_and_bad_ones_are_skipped() {
        let mut bad = Vec::new();
        let got = parse(
            "# host\n192.0.2.1:47614\n\n  192.0.2.2:47614 # wifi\n192.0.2.3\nnonsense\n[2001:db8::1]:5\n",
            |n, l| bad.push((n, l.to_owned())),
        );
        assert_eq!(
            got.into_iter().collect::<Vec<_>>(),
            [
                addr("192.0.2.1:47614"),
                addr("192.0.2.2:47614"),
                addr("[2001:db8::1]:5")
            ]
        );
        assert_eq!(
            bad,
            [(5, "192.0.2.3".to_owned()), (6, "nonsense".to_owned())]
        );
    }

    #[test]
    fn a_changed_file_changes_only_its_own_addresses() {
        let mut offered = Offered::new([addr("192.0.2.9:1")].into());
        let mut update = |text: &str| offered.update(text, |_, _| {});
        let none = Change {
            remove: vec![],
            add: vec![],
        };
        assert_eq!(update(""), none);
        assert_eq!(
            update("192.0.2.1:1\n192.0.2.9:1\n"),
            Change {
                remove: vec![],
                add: vec![addr("192.0.2.1:1")]
            }
        );
        assert_eq!(update("192.0.2.1:1\n192.0.2.9:1\n"), none);
        assert_eq!(
            update("198.51.100.1:1\nbad\n"),
            Change {
                remove: vec![addr("192.0.2.1:1")],
                add: vec![addr("198.51.100.1:1")]
            }
        );
        // the file going takes its addresses, not the fixed one
        assert_eq!(
            update(""),
            Change {
                remove: vec![addr("198.51.100.1:1")],
                add: vec![]
            }
        );
    }
}
