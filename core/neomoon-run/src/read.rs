//! What another host may run here: a list, pure. Every program, subcommand and option is named;
//! what is not named is refused, so a new option of a program is refused too.
//!
//! What is left out on purpose: anything that writes, starts another program or takes a path or a
//! host; git (it runs programs a repository's own config names, and containers write the
//! repositories); file contents (a link a container made could point anywhere); the command lines of
//! all processes and the environment of units (they hold secrets; `systemctl status` shows the
//! command lines of the one unit it is asked about).

/// What the words that are no option may be.
enum Words {
    None,
    /// The first is one of these, and no other word follows but `show`.
    One(&'static [&'static str]),
    /// The first is one of these, then names of units.
    Units(&'static [&'static str]),
}

struct Rule {
    program: &'static str,
    /// Options without a value.
    flags: &'static [&'static str],
    /// Options with one, as `--name value` or `--name=value`.
    values: &'static [&'static str],
    words: Words,
}

const RULES: &[Rule] = &[
    Rule {
        program: "journalctl",
        flags: &["--user", "-b", "--boot", "-k", "--dmesg", "-r", "--reverse", "--utc", "--list-boots", "--disk-usage"],
        values: &["-u", "--unit", "--user-unit", "-n", "--lines", "-S", "--since", "-U", "--until", "-p", "--priority", "-g", "--grep", "-t", "--identifier"],
        words: Words::None,
    },
    Rule {
        program: "systemctl",
        flags: &["--user", "--failed", "-a", "--all", "-l", "--full"],
        values: &["-n", "--lines", "-t", "--type", "--state"],
        words: Words::Units(&["status", "is-active", "is-failed", "is-enabled", "list-units", "list-unit-files", "list-timers"]),
    },
    Rule {
        program: "ps",
        flags: &["-e", "-A"],
        values: &["-o", "--sort"],
        words: Words::None,
    },
    Rule {
        program: "podman",
        flags: &["-a", "--all"],
        values: &[],
        words: Words::One(&["ps"]),
    },
    Rule {
        program: "ip",
        flags: &["-br", "-brief", "-4", "-6"],
        values: &[],
        words: Words::One(&["addr", "link", "route", "neigh"]),
    },
    Rule { program: "df", flags: &["-h", "-T", "-i", "-hT"], values: &[], words: Words::None },
    Rule { program: "free", flags: &["-h", "-m", "-g"], values: &[], words: Words::None },
    Rule { program: "lsblk", flags: &["-f", "-m"], values: &[], words: Words::None },
    Rule { program: "uname", flags: &["-a", "-r"], values: &[], words: Words::None },
    Rule { program: "uptime", flags: &["-p", "-s"], values: &[], words: Words::None },
    Rule { program: "nixos-version", flags: &["--json"], values: &[], words: Words::None },
];

/// The columns `ps -o` may show: never `args` or `environ`.
const COLUMNS: &[&str] = &["pid", "ppid", "user", "comm", "etime", "etimes", "time", "pcpu", "pmem", "rss", "vsz", "stat", "ni", "nlwp", "lstart"];

/// The programs, for a refusal's text and `on <host>` alone.
pub fn programs() -> String {
    RULES.iter().map(|r| r.program).collect::<Vec<_>>().join(", ")
}

fn unit(s: &str) -> bool {
    !s.starts_with('-') && !s.is_empty() && s.bytes().all(|b| b.is_ascii_alphanumeric() || b"@._:-*\\".contains(&b))
}

/// Why ARGV may not run, or nothing.
pub fn check(argv: &[String]) -> Result<(), String> {
    let (program, rest) = argv.split_first().ok_or("no command")?;
    let rule = RULES
        .iter()
        .find(|r| r.program == program)
        .ok_or_else(|| format!("{program} is not on the read list: {}", programs()))?;
    if argv.iter().any(|a| a.len() > 500 || a.contains(['\0', '\n'])) || argv.len() > 40 {
        return Err("too long, or a line break in it".into());
    }
    let mut words = vec![];
    let mut columns = false;
    let mut args = rest.iter();
    while let Some(arg) = args.next() {
        if !arg.starts_with('-') {
            words.push(arg.as_str());
            continue;
        }
        if rule.flags.contains(&arg.as_str()) {
            continue;
        }
        let (name, value) = match arg.split_once('=') {
            Some((name, value)) if name.starts_with("--") => (name, Some(value)),
            _ => (arg.as_str(), None),
        };
        if !rule.values.contains(&name) {
            return Err(format!("{program}: the option {arg} is not on the read list"));
        }
        let value = match value {
            Some(v) => v,
            None => args.next().ok_or_else(|| format!("{program}: {name} needs a value"))?,
        };
        if value.starts_with('-') && !(name == "--sort" || value[1..].starts_with(|c: char| c.is_ascii_digit())) {
            return Err(format!("{program}: {name} needs a value, not {value}"));
        }
        if program == "ps" {
            columns |= name == "-o";
            if let Some(bad) = value.split(',').find(|c| !COLUMNS.contains(&c.trim_start_matches(['-', '+']))) {
                return Err(format!("ps: the column {bad} is not on the read list: {}", COLUMNS.join(",")));
            }
        }
    }
    if program == "ps" && !columns {
        return Err("ps: name the columns, as -e -o pid,comm,pcpu,rss".into());
    }
    let (first, more) = match words.split_first() {
        None => (None, &[][..]),
        Some((first, more)) => (Some(*first), more),
    };
    let ok = match rule.words {
        Words::None => first.is_none(),
        Words::One(names) => first.is_some_and(|f| names.contains(&f)) && (more.is_empty() || (program == "ip" && more == ["show"])),
        Words::Units(names) => first.is_none_or(|f| names.contains(&f)) && more.iter().all(|u| unit(u)),
    };
    if ok {
        return Ok(());
    }
    Err(match rule.words {
        Words::None => format!("{program} takes options only here"),
        Words::One(names) | Words::Units(names) => format!("{program} may only: {}", names.join(", ")),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn run(line: &str) -> Result<(), String> {
        check(&line.split(' ').map(str::to_owned).collect::<Vec<_>>())
    }

    #[test]
    fn reading_is_allowed() {
        for line in [
            "journalctl --user -u neomoon-host.service -n 50",
            "journalctl -b -p err --since=today",
            "journalctl --since -1h --lines=20 -k",
            "systemctl --failed",
            "systemctl --user status neomoon-host getty@tty1.service",
            "systemctl list-timers --all",
            "ps -e -o pid,comm,rss --sort -rss",
            "podman ps -a",
            "ip -br addr",
            "ip route show",
            "df -h",
            "free -h",
            "nixos-version",
        ] {
            assert_eq!(run(line), Ok(()), "{line}");
        }
    }

    #[test]
    fn everything_else_is_refused() {
        for line in [
            "",
            "sh -c id",
            "/bin/journalctl",
            "cat /etc/passwd",
            "git status",
            "journalctl --vacuum-size=1M",
            "journalctl --rotate",
            "journalctl --cursor-file=/tmp/x",
            "journalctl --cursor-file /tmp/x",
            "journalctl --file=/x",
            "journalctl -D /x",
            "journalctl --root=/x",
            "journalctl /usr/bin/x",
            "journalctl _UID=0",
            "journalctl -u --vacuum-size=1M",
            "journalctl -u",
            "journalctl -n5",
            "journalctl --vacuum-t=1s",
            "systemctl stop x",
            "systemctl restart neomoon-host",
            "systemctl show x",
            "systemctl cat x",
            "systemctl -H root@x status",
            "systemctl --host=x status",
            "systemctl status /etc/shadow",
            "systemctl status -- x",
            "ps aux",
            "ps -e",
            "ps -e -o pid,args",
            "ps -e -o environ",
            "ps -e -o pid=X",
            "podman rm x",
            "podman ps x",
            "podman logs x",
            "ip addr add 1.2.3.4 dev x",
            "ip route flush",
            "ip -batch x",
            "df /home",
            "lsblk -o NAME",
        ] {
            assert!(run(line).is_err(), "{line}");
        }
        assert!(check(&[]).is_err());
        assert!(check(&["uptime".into(), "x\ny".into()]).is_err());
    }
}
