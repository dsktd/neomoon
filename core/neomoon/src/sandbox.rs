//! A role's spec and, from it, the argument list of its sandbox. Pure: nothing here looks at the
//! host. The walls are those of the experiment with bubblewrap and pasta: an empty root that holds
//! what the spec names, no capabilities, a cleared environment, a system call filter and, with
//! pasta, none of the host's loopback but the ports in `host_ports`. A program may have no network.

use std::collections::BTreeMap;
use std::path::Path;
use std::path::PathBuf;

use anyhow::Context;
use anyhow::Result;
use anyhow::bail;
use anyhow::ensure;
use serde_json::Map;
use serde_json::Value;

use crate::Bus;
use crate::ENDED;
use crate::check_name;

/// The folder of the GPU's nodes, the one device folder a spec may name.
pub(crate) const DRI: &str = "/dev/dri";
/// The role's state folder inside the sandbox.
const HOME: &str = "/home/role";
/// The run's input file inside the sandbox, read-only.
const INPUT: &str = "/run/neomoon/input";
/// What is added to claude's system prompt: this file inside the sandbox, and its name beside the journal.
const PROMPT_FILE: &str = "/run/neomoon/prompt";
pub(crate) const PROMPT_NAME: &str = "prompt";
/// What runs each command of claude's tools, likewise: claude puts it before them (`CLAUDE_CODE_SHELL_PREFIX`).
const CAGE_FILE: &str = "/run/neomoon/cage";
pub(crate) const CAGE_NAME: &str = "cage";
/// Empty for claude, and not to be written even by it: a shell of its own outside the cage runs the first two, and an `env`
/// in the others can take the cage away. A role's settings are the spec's.
const EMPTIED: [&str; 4] = [
    "/home/role/.bashrc",
    "/home/role/.bash_profile",
    "/home/role/.claude/settings.json",
    "/home/role/.claude/settings.local.json",
];
pub(crate) const EMPTY_NAME: &str = "empty";
/// claude's state, in one folder: a file mounted read-only is writable again once claude has put a new one in its place.
const STATE: &str = "/home/role/.claude";

/// claude's tools that act through the user's account, so past the sandbox, and would ask nobody.
/// The account's connectors have a switch of their own, `NO_CONNECTORS`.
const OUTSIDE: &str = "RemoteTrigger,PushNotification,SavePlugin,SendMessage,SendToProject,SendToProjectContext,Artifact,mcp__claude-code-remote";
const NO_CONNECTORS: [&str; 3] = ["--setenv", "ENABLE_CLAUDEAI_MCP_SERVERS", "false"];

/// Outside the sandbox: claude's stdout is a pipe, and only `cat` holds the journal.
const JOURNAL: &str = r#"j=$1 c=$2; shift 2; "$@" | "$c" >>"$j""#;
/// The filter is opened right before bwrap, as pasta and systemd-run hand no open file on.
const FILTER: &str = r#"f=$1; shift; exec "$@" 9<"$f""#;
/// The same with what the user gave the role, pairs of a number and a path up to `--`: each is opened and only then seen to
/// be what was checked, as bwrap mounts what is open. So no link put there in between is followed.
const OPENED: &str = r#"f=$1 r=$2; shift 2
while [ "$1" != -- ]; do
  eval "exec $1<\"\$2\"" || exit 1
  [ "$("$r" "/proc/self/fd/$1")" = "$2" ] || { echo "$2 goes through a link" >&2; exit 1; }
  shift 2
done
shift; exec "$@" 9<"$f""#;
/// The first of those numbers, and how many there may be: a program may have 1024 files open.
const OPEN: usize = 10;
const MOST_OPEN: usize = 800;
/// claude replaces the shell, so the sandbox ends with it, `tail` too. The pipe has no name once both hold it, claude's
/// sockets have a folder for the cage to cover, and a home from before the cage has its `.claude.json` in the new place.
/// claude loads the memory by itself, past its deny rules, and would follow a link to the sign-in that is there from before the cage.
/// One that ends in /proc may lead there only once claude runs (`/proc/self/task/<n>/cwd`).
const FEED: &str = r#"mkfifo /tmp/input || exit 1; tail -c +1 -f /run/neomoon/input >/tmp/input &
exec </tmp/input; rm /tmp/input; mkdir -m 700 /tmp/cc-socks
s=$CLAUDE_CONFIG_DIR; [ -e "$s/.claude.json" ] || [ ! -f "$HOME/.claude.json" ] || { mkdir -p "$s"; cp "$HOME/.claude.json" "$s"; }
for l in "$s"/projects/*/memory/*; do [ ! -L "$l" ] || case $(readlink -m "$l") in "$s"/.* | /proc/*) rm "$l" ;; esac; done
exec "$@""#;
/// Namespaces of their own for what a tool runs, with the same uid: from there the kernel refuses claude's memory and open
/// files. Of its state only the folders are there, read-only, the memory too: claude would follow a link that a tool put
/// there, also when it reads the memory again after a compaction. The sign-in is a file beside
/// them, and claude puts a new one in its place under other names, which a mount over that file would not hide. No new
/// process namespace: a job in the background lives on when its command ends.
const CAGE: &str = r#"#!/bin/sh
c=$1 s=$CLAUDE_CONFIG_DIR; shift
for d in "$s"/*; do [ -L "$d" ] || [ ! -d "$d" ] || set -- "$@" --ro-bind-try "$d" "$d"; done
exec BWRAP --unshare-user --uid 1000 --gid 100 --die-with-parent --dev-bind / / \
  --tmpfs "$s" "$@" --remount-ro "$s" --tmpfs /tmp/cc-socks -- "${SHELL:-/bin/sh}" -c "$c"
"#;

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Mode {
    /// A systemd user unit with limits, and a network of its own through pasta.
    Unit,
    /// Inside a container: neither, so the sandbox shares the container's network.
    Plain,
}

#[derive(Debug)]
struct Mount {
    from: String,
    to: String,
    rw: bool,
    /// Given by the user beside the spec: mounted as `OPENED` has it.
    given: bool,
}

/// What runs in the sandbox.
#[derive(Debug)]
enum Runs {
    Claude {
        path: String,
        model: String,
        /// Inside the sandbox.
        settings: Option<String>,
        plugins: Vec<String>,
    },
    /// A service's command, inside the sandbox. Nothing is said to it and it has no prompt, sign-in
    /// or `bus`, and does not rest.
    Program(Vec<String>),
}

#[derive(Debug)]
pub struct Spec {
    pub role: String,
    runs: Runs,
    pub(crate) home: String,
    mounts: Vec<Mount>,
    /// Sources of mounts that a start does without once the host has them no more.
    optional: Vec<String>,
    ports: Vec<u16>,
    /// Ports on the host's loopback that answer on the sandbox's own.
    host_ports: Vec<u16>,
    /// Ports on every IPv4 interface of the host that a program's own answer, each at its number: only ones that the host's
    /// configuration names (`lan_named`).
    lan_tcp: Vec<u16>,
    lan_udp: Vec<u16>,
    /// Without it a program has a loopback of its own and nothing else, in a container too.
    network: bool,
    memory: String,
    tasks: u64,
    cpus: String,
    env: BTreeMap<String, String>,
    links: BTreeMap<String, String>,
    /// The host's device nodes that a program is given.
    pub(crate) devices: Vec<String>,
    bwrap: String,
    pasta: String,
    sh: String,
    cat: String,
    filter: String,
    /// Files of the host whose text is added to claude's system prompt.
    pub(crate) prompt: Vec<String>,
    pub(crate) bus: Option<Bus>,
    /// Whether it is ended when it is idle for long.
    pub(crate) rest: bool,
}

impl Spec {
    pub fn parse(json: &str) -> Result<Spec> {
        let value: Value = serde_json::from_str(json).context("the spec is not JSON")?;
        let keys = [
            "role",
            "model",
            "home",
            "ro",
            "rw",
            "ports",
            "limits",
            "env",
            "links",
            "claude",
            "tools",
            "filter",
            "prompt",
            "settings",
            "plugins",
            "bus",
            "rest",
            "program",
            "host_ports",
            "lan_ports",
            "network",
            "devices",
            "optional",
        ];
        let top = object(&value, "the spec", &keys)?;
        let limits = object(
            &top_value(top, "limits"),
            "limits",
            &["memory", "tasks", "cpus"],
        )?
        .clone();
        let tools = object(
            &top_value(top, "tools"),
            "tools",
            &["bwrap", "pasta", "sh", "cat"],
        )?
        .clone();

        let mut mounts = Vec::new();
        for (key, rw) in [("ro", false), ("rw", true)] {
            for entry in list(top, key)? {
                let entry = text(entry, key)?;
                // a colon in a name is none of ours: a graphics card is /sys/devices/pci0000:00/0000:00:03.1
                let (from, to) = entry
                    .find(":/")
                    .map_or((&entry[..], &entry[..]), |n| (&entry[..n], &entry[n + 1..]));
                mounts.push(Mount {
                    from: plain_path(from)?,
                    to: plain_path(to)?,
                    rw,
                    given: false,
                });
            }
        }
        let ports = port_list(top, "ports")?;
        let host_ports = port_list(top, "host_ports")?;
        for (n, port) in host_ports.iter().enumerate() {
            // pasta refuses the one, and forwards the other in a circle
            ensure!(
                !host_ports[..n].contains(port) && !ports.contains(port),
                "host_ports: {port} is named twice, or in ports too"
            );
        }
        let lan = match top.get("lan_ports") {
            None => Map::new(),
            Some(lan) => object(lan, "lan_ports", &["tcp", "udp"])?.clone(),
        };
        let (lan_tcp, lan_udp) = (port_list(&lan, "tcp")?, port_list(&lan, "udp")?);
        for (n, port) in lan_tcp.iter().enumerate() {
            ensure!(
                !lan_tcp[..n].contains(port) && !ports.contains(port) && !host_ports.contains(port),
                "lan_ports: tcp {port} is named twice, or in ports or host_ports too"
            );
        }
        for (n, port) in lan_udp.iter().enumerate() {
            ensure!(
                !lan_udp[..n].contains(port),
                "lan_ports: udp {port} is named twice"
            );
        }
        let network = match top.get("network") {
            None => true,
            Some(network) => network.as_bool().context("network: not true or false")?,
        };
        ensure!(
            network
                || [&ports, &host_ports, &lan_tcp, &lan_udp]
                    .iter()
                    .all(|p| p.is_empty()),
            "network: false, but ports, host_ports or lan_ports name some"
        );
        let env = strings(top, "env")?;
        ensure!(!env.contains_key("HOME"), "env: HOME is {HOME}");
        let links = strings(top, "links")?;
        for (link, target) in &links {
            plain_path(link)?;
            plain_path(target)?;
        }
        let paths = |key| -> Result<Vec<String>> {
            list(top, key)?
                .iter()
                .map(|path| plain_path(&text(path, key)?))
                .collect()
        };
        let devices = paths("devices")?;
        for device in &devices {
            ensure!(
                [DRI, "/dev/udmabuf"].contains(&device.as_str())
                    || Path::new(device).parent() == Some(Path::new(DRI)),
                "devices: {device} is not {DRI}, a node in it or /dev/udmabuf"
            );
        }
        let bus = match top.get("bus") {
            None => None,
            Some(bus) => {
                let bus = object(
                    bus,
                    "bus",
                    &["words", "inbox", "stream", "heartbeat", "busy"],
                )?;
                Some(Bus {
                    words: plain_path(&field(bus, "words")?)?,
                    inbox: plain_path(&field(bus, "inbox")?)?,
                    stream: plain_path(&field(bus, "stream")?)?,
                    heartbeat: plain_path(&field(bus, "heartbeat")?)?,
                    busy: bus
                        .get("busy")
                        .map(|path| plain_path(&text(path, "busy")?))
                        .transpose()?,
                })
            }
        };
        let runs = match (top.get("claude"), top.get("program")) {
            (Some(_), None) => {
                ensure!(
                    !top.contains_key("devices"),
                    "devices: only a program is given one"
                );
                ensure!(
                    !top.contains_key("lan_ports"),
                    "lan_ports: only a program is given one"
                );
                ensure!(!top.contains_key("network"), "network: claude has one");
                let model = field(top, "model")?;
                check_name(&model)?;
                Runs::Claude {
                    path: plain_path(&field(top, "claude")?)?,
                    model,
                    settings: top
                        .get("settings")
                        .map(|path| plain_path(&text(path, "settings")?))
                        .transpose()?,
                    plugins: paths("plugins")?,
                }
            }
            (None, Some(_)) => {
                for key in ["model", "prompt", "settings", "plugins", "bus", "rest"] {
                    ensure!(!top.contains_key(key), "{key}: a program has none");
                }
                let mut words = list(top, "program")?
                    .iter()
                    .map(|word| text(word, "program"));
                let mut command = vec![plain_path(&words.next().context("program: empty")??)?];
                for word in words {
                    command.push(word?);
                }
                Runs::Program(command)
            }
            _ => bail!("claude or program: one of the two"),
        };
        let role = field(top, "role")?;
        check_name(&role)?;
        Ok(Spec {
            role,
            runs,
            home: plain_path(&field(top, "home")?)?,
            mounts,
            optional: paths("optional")?,
            ports,
            host_ports,
            lan_tcp,
            lan_udp,
            network,
            memory: field(&limits, "memory")?,
            tasks: limits
                .get("tasks")
                .and_then(Value::as_u64)
                .context("limits: tasks is not a number")?,
            cpus: field(&limits, "cpus")?,
            env,
            links,
            devices,
            bwrap: plain_path(&field(&tools, "bwrap")?)?,
            pasta: plain_path(&field(&tools, "pasta")?)?,
            sh: plain_path(&field(&tools, "sh")?)?,
            cat: plain_path(&field(&tools, "cat")?)?,
            filter: plain_path(&field(top, "filter")?)?,
            prompt: paths("prompt")?,
            bus,
            rest: match top.get("rest") {
                None => false,
                Some(rest) => rest.as_bool().context("rest: not true or false")?,
            },
        })
    }

    /// Refuse to start from a spec that an older version made. No part of `check`: a session that runs from one is
    /// still to be heard and spoken to.
    pub fn startable(&self) -> Result<()> {
        // without it in the sandbox no command of claude's would run
        ensure!(
            self.is_program()
                || self
                    .mounts
                    .iter()
                    .any(|m| !m.rw && Path::new(&self.bwrap).starts_with(&m.to)),
            "{} is not in the sandbox, read-only: make the spec anew",
            self.bwrap
        );
        Ok(())
    }

    /// Whether it asks for a port on the LAN.
    pub(crate) fn on_lan(&self) -> bool {
        !self.lan_tcp.is_empty() || !self.lan_udp.is_empty()
    }

    /// Refuse a port on the LAN that the host's configuration, the JSON `config`, does not name.
    pub fn lan_named(
        &self,
        config: &str,
    ) -> Result<()> {
        let config: Value =
            serde_json::from_str(config).context("the host's configuration is not JSON")?;
        let entries = config["ports"].as_array().map_or(&[][..], Vec::as_slice);
        let declared = |proto: &str, port: u16| {
            entries.iter().any(|entry| {
                entry["host"] == port
                    && entry["scope"] == "lan"
                    && entry["proto"].as_str().unwrap_or("tcp") == proto
                    && entry["from"].as_str().unwrap_or("container") == "container"
            })
        };
        let remote = &config["remote"];
        for &port in &self.lan_tcp {
            ensure!(
                declared("tcp", port),
                "lan_ports: this host does not open tcp {port}: name it in programs.neomoon.ports with scope lan"
            );
        }
        for &port in &self.lan_udp {
            // as lib/lan.nu reads it
            let iroh = remote["iroh"] != false && remote["iroh_port"] == port;
            ensure!(
                iroh || declared("udp", port),
                "lan_ports: this host does not open udp {port}: name it in programs.neomoon.ports with proto udp and scope lan, \
                 or as programs.neomoon.remote.iroh.port"
            );
        }
        Ok(())
    }

    /// Refuse a spec by which claude could reach Neomoon's state, change what makes its next
    /// sandbox, or cover the sandbox's own places.
    pub fn check(
        &self,
        state: &Path,
        spec_file: &Path,
    ) -> Result<()> {
        for source in self.sources() {
            let source = Path::new(source);
            ensure!(
                !source.starts_with(state) && !state.starts_with(source),
                "{} overlaps Neomoon's state in {}",
                source.display(),
                state.display()
            );
        }
        let writable = self.mounts.iter().filter(|m| m.rw).map(|m| &m.from);
        for folder in writable.chain([&self.home]) {
            let outside = [&self.filter, &self.bwrap, &self.pasta, &self.sh, &self.cat]
                .map(Path::new)
                .into_iter()
                // who can write there speaks as the user
                .chain(self.bus.iter().map(|bus| Path::new(&bus.words)))
                .chain([spec_file]);
            for file in outside {
                ensure!(
                    !file.starts_with(folder) && !Path::new(folder).starts_with(file),
                    "{} is in {folder}, which the sandbox can write",
                    file.display()
                );
            }
        }
        for mount in &self.mounts {
            let to = Path::new(&mount.to);
            ensure!(
                to != Path::new(HOME)
                    && !["/proc", "/dev", "/run/neomoon"]
                        .iter()
                        .any(|own| to.starts_with(own)),
                "{} is the sandbox's own place",
                mount.to
            );
        }
        Ok(())
    }

    /// Leave out the optional mounts whose source is not `there`.
    pub(crate) fn leave_out(
        &mut self,
        there: impl Fn(&str) -> bool,
    ) {
        let optional = &self.optional;
        self.mounts
            .retain(|m| !optional.contains(&m.from) || there(&m.from));
    }

    /// Add what the user gave the role at `path`, each of the `mounts` at its own place, if it fits beside the spec's and
    /// passes the `check`; else nothing is changed. `there` is whether the host has a path.
    pub(crate) fn give(
        &mut self,
        path: &Path,
        mounts: &BTreeMap<PathBuf, bool>,
        there: impl Fn(&str) -> bool,
        check: impl Fn(&Spec) -> Result<()>,
    ) -> Result<()> {
        let name = path.display();
        let over = self
            .mounts
            .iter()
            .filter(|m| path.starts_with(&m.to))
            .max_by_key(|m| m.to.len());
        if let Some(m) = over {
            // such as a mask over what may hold a key
            ensure!(m.from == m.to, "{name}: the sandbox has its own {}", m.to);
            ensure!(
                mounts[path] && !m.rw,
                "{name}: the role has it already, with {}",
                m.to
            );
        }
        // bwrap cannot make a place in a folder of the host's
        let missing = self
            .mounts
            .iter()
            .map(|m| m.to.as_str())
            .filter(|to| !there(to));
        let links = self.links.keys().map(String::as_str);
        for own in missing.chain(links).chain(["/tmp", "/bin/sh", HOME]) {
            ensure!(
                !Path::new(own).starts_with(path),
                "{name}: the sandbox has its own {own}"
            );
        }
        let open = self.mounts.iter().filter(|m| m.given).count();
        ensure!(
            open + mounts.len() <= MOST_OPEN,
            "{name} holds too many repositories: name the one that is needed"
        );
        let before = self.mounts.len();
        for (place, &rw) in mounts {
            // the spec's own keeps a folder in its place too
            if rw && place != path && self.mounts.iter().any(|m| Path::new(&m.to) == place) {
                continue;
            }
            let place = place
                .to_str()
                .with_context(|| format!("not a plain path: {}", place.display()))?;
            self.mounts.push(Mount {
                from: place.to_owned(),
                to: place.to_owned(),
                rw,
                given: true,
            });
        }
        let checked = check(self);
        if checked.is_err() {
            self.mounts.truncate(before);
        }
        checked
    }

    /// The host's folders and files that the sandbox sees.
    pub fn sources(&self) -> impl Iterator<Item = &str> {
        self.mounts
            .iter()
            .map(|m| m.from.as_str())
            .chain([self.home.as_str()])
    }

    pub fn is_program(&self) -> bool {
        matches!(self.runs, Runs::Program(_))
    }

    /// The whole command of a run: claude on the run's two files, with the prompt's file beside
    /// them, or the program, which has none of these.
    pub fn args(
        &self,
        mode: Mode,
        unit: &str,
        input: &str,
        journal: &str,
        resume: Option<&str>,
    ) -> Vec<String> {
        let mut args = Vec::new();
        if mode == Mode::Unit {
            args = strs(&[
                "systemd-run",
                "--user",
                "--collect",
                "--quiet",
                "--expand-environment=no",
            ]);
            args.push(format!("--unit={unit}"));
            for property in [
                format!("MemoryMax={}", self.memory),
                "MemorySwapMax=0".to_owned(),
                format!("TasksMax={}", self.tasks),
                format!("AllowedCPUs={}", self.cpus),
                "KillMode=control-group".to_owned(),
                // however it ends; `$$` is systemd's `$`
                format!(
                    r#"ExecStopPost={} -c 'echo >>"$$1"' sh "{}""#,
                    self.sh,
                    Path::new(journal).with_file_name(ENDED).display()
                ),
            ] {
                args.extend(["-p".to_owned(), property]);
            }
            args.push("--".to_owned());
        }
        let (path, model, settings, plugins) = match &self.runs {
            Runs::Claude {
                path,
                model,
                settings,
                plugins,
            } => (path, model, settings, plugins),
            // its output is the unit's
            Runs::Program(command) => {
                let command: Vec<&str> = command.iter().map(String::as_str).collect();
                args.extend(self.sandbox(mode, &[], &self.ports, &self.host_ports, &command));
                return args;
            }
        };
        args.extend(strs(&[&self.sh, "-c", JOURNAL, "sh", journal, &self.cat]));
        let mut claude = vec![
            "/bin/sh",
            "-c",
            FEED,
            "sh",
            path,
            "-p",
            "--input-format",
            "stream-json",
            "--output-format",
            "stream-json",
            "--verbose",
            "--replay-user-messages",
            // the screens show a reply while it is written
            "--include-partial-messages",
            "--model",
            model,
            // the sandbox is the boundary; nothing inside it is asked about
            "--dangerously-skip-permissions",
            "--disallowedTools",
            OUTSIDE,
            "--append-system-prompt-file",
            PROMPT_FILE,
        ];
        if let Some(settings) = settings {
            claude.extend(["--settings", settings]);
        }
        for plugin in plugins {
            claude.extend(["--plugin-dir", plugin]);
        }
        if let Some(id) = resume {
            claude.extend(["--resume", id]);
        }
        let beside = |name| {
            let path = Path::new(journal).with_file_name(name);
            path.to_string_lossy().into_owned()
        };
        let (prompt, cage, empty) = (beside(PROMPT_NAME), beside(CAGE_NAME), beside(EMPTY_NAME));
        let mut own = vec![(input, INPUT), (&prompt, PROMPT_FILE), (&cage, CAGE_FILE)];
        own.extend(masks(&empty));
        args.extend(self.sandbox(mode, &own, &self.ports, &self.host_ports, &claude));
        args
    }

    /// The text of the file that runs the commands of claude's tools.
    pub(crate) fn cage(&self) -> String {
        CAGE.replace("BWRAP", &self.bwrap)
    }

    /// The same sandbox for the one sign-in, on the user's terminal.
    pub(crate) fn login_args(
        &self,
        mode: Mode,
        empty: &str,
    ) -> Result<Vec<String>> {
        let Runs::Claude { path, .. } = &self.runs else {
            bail!("a program has no sign-in");
        };
        let command = [path, "auth", "login", "--claudeai"];
        Ok(self.sandbox(mode, &masks(empty), &[], &[], &command))
    }

    fn sandbox(
        &self,
        mode: Mode,
        own: &[(&str, &str)],
        ports: &[u16],
        host_ports: &[u16],
        command: &[&str],
    ) -> Vec<String> {
        let mut args = Vec::new();
        if mode == Mode::Unit && self.network {
            let forward = |flag: &str, lists: &[(&str, &[u16])]| {
                let mut said = Vec::new();
                for (address, ports) in lists.iter().filter(|(_, ports)| !ports.is_empty()) {
                    let ports: Vec<String> = ports.iter().map(u16::to_string).collect();
                    said.extend([flag.to_owned(), format!("{address}{}", ports.join(","))]);
                }
                if said.is_empty() {
                    said = strs(&[flag, "none"]);
                }
                said
            };
            let lan = "0.0.0.0/";
            // without -T and -U pasta hands all of the host's loopback ports in; --no-map-gw: the
            // gateway's address would be the host
            args = strs(&[&self.pasta, "--config-net", "--quiet"]);
            args.extend(forward(
                "-t",
                &[("127.0.0.1/", ports), (lan, &self.lan_tcp)],
            ));
            args.extend(forward("-u", &[(lan, &self.lan_udp)]));
            args.extend(forward("-T", &[("", host_ports)]));
            args.extend(strs(&["-U", "none"]));
            args.extend(strs(&["--no-map-gw", "--dns-forward", "169.254.1.1", "--"]));
        }
        let given: Vec<&str> = self
            .mounts
            .iter()
            .filter(|m| m.given)
            .map(|m| m.from.as_str())
            .collect();
        let script = if given.is_empty() { FILTER } else { OPENED };
        args.extend(strs(&[&self.sh, "-c", script, "sh", &self.filter]));
        if !given.is_empty() {
            let readlink = Path::new(&self.cat).with_file_name("readlink");
            args.push(readlink.to_string_lossy().into_owned());
            for (n, path) in given.into_iter().enumerate() {
                args.extend([(OPEN + n).to_string(), path.to_owned()]);
            }
            args.push("--".to_owned());
        }
        args.push(self.bwrap.clone());
        args.extend(strs(&["--unshare-user", "--uid", "1000", "--gid", "100"]));
        if !self.network {
            args.push("--unshare-net".to_owned());
        }
        args.extend(strs(&[
            "--unshare-pid",
            "--unshare-ipc",
            "--unshare-uts",
            "--unshare-cgroup",
            "--new-session",
            "--die-with-parent",
            "--cap-drop",
            "ALL",
            "--clearenv",
            "--proc",
            "/proc",
            "--dev",
            "/dev",
        ]));
        // parents before what lies in them
        let mut mounts = vec![
            (Path::new("/tmp"), strs(&["--tmpfs", "/tmp"])),
            (Path::new(HOME), strs(&["--bind", &self.home, HOME])),
        ];
        // numbered in the order in which they are opened above
        let mut open = OPEN..;
        for m in &self.mounts {
            let flag = if m.rw { "--bind" } else { "--ro-bind" };
            let number = if m.given { open.next() } else { None };
            let bind = match number {
                Some(n) => strs(&[&format!("{flag}-fd"), &n.to_string(), &m.to]),
                None => strs(&[flag, &m.from, &m.to]),
            };
            mounts.push((Path::new(&m.to), bind));
        }
        for device in &self.devices {
            mounts.push((Path::new(device), strs(&["--dev-bind", device, device])));
        }
        mounts.sort_by(|a, b| a.0.cmp(b.0));
        args.extend(mounts.into_iter().flat_map(|m| m.1));
        for (link, target) in &self.links {
            args.extend(strs(&["--symlink", target, link]));
        }
        args.extend(strs(&["--symlink", &self.sh, "/bin/sh"]));
        for (from, to) in own {
            args.extend(strs(&["--ro-bind", from, to]));
        }
        // claude finds a conversation by its folder: not the caller's, where that exists inside
        args.extend(strs(&["--chdir", HOME, "--setenv", "HOME", HOME]));
        for (name, value) in &self.env {
            args.extend(strs(&["--setenv", name, value]));
        }
        // after the spec's, so that it holds
        args.extend(strs(&NO_CONNECTORS));
        if !self.is_program() {
            args.extend(strs(&["--setenv", "CLAUDE_CONFIG_DIR", STATE]));
            args.extend(strs(&["--setenv", "CLAUDE_CODE_SHELL_PREFIX", CAGE_FILE]));
        }
        // a container's own filter refuses sethostname
        if mode == Mode::Unit {
            args.extend(strs(&["--hostname", "neomoon"]));
        }
        args.extend(strs(&["--remount-ro", "/", "--seccomp", "9", "--"]));
        args.extend(strs(command));
        args
    }
}

/// The mounts that put the file `empty` over each of `EMPTIED`, for a session and for its sign-in.
fn masks(empty: &str) -> [(&str, &str); EMPTIED.len()] {
    EMPTIED.map(|file| (empty, file))
}

fn strs(args: &[&str]) -> Vec<String> {
    args.iter().map(|&a| a.to_owned()).collect()
}

fn object<'a>(
    value: &'a Value,
    what: &str,
    keys: &[&str],
) -> Result<&'a Map<String, Value>> {
    let map = value
        .as_object()
        .with_context(|| format!("{what}: missing or not an object"))?;
    for key in map.keys() {
        ensure!(keys.contains(&key.as_str()), "{what}: unknown key {key:?}");
    }
    Ok(map)
}

fn top_value(
    map: &Map<String, Value>,
    key: &str,
) -> Value {
    map.get(key).cloned().unwrap_or_default()
}

fn text(
    value: &Value,
    what: &str,
) -> Result<String> {
    let text = value.as_str().filter(|s| !s.is_empty());
    Ok(text
        .with_context(|| format!("{what}: missing or not a string"))?
        .to_owned())
}

fn field(
    map: &Map<String, Value>,
    key: &str,
) -> Result<String> {
    text(&top_value(map, key), key)
}

/// An absent list is empty.
fn list<'a>(
    map: &'a Map<String, Value>,
    key: &str,
) -> Result<&'a [Value]> {
    match map.get(key) {
        None => Ok(&[]),
        Some(value) => Ok(value
            .as_array()
            .with_context(|| format!("{key}: not a list"))?),
    }
}

/// Plain numbers: no range and no word of pasta's.
fn port_list(
    map: &Map<String, Value>,
    key: &str,
) -> Result<Vec<u16>> {
    list(map, key)?
        .iter()
        .map(|port| {
            let port = port.as_u64().and_then(|p| u16::try_from(p).ok());
            port.filter(|&p| p > 0)
                .with_context(|| format!("{key}: not a port"))
        })
        .collect()
}

/// An absent table is empty.
fn strings(
    map: &Map<String, Value>,
    key: &str,
) -> Result<BTreeMap<String, String>> {
    let Some(value) = map.get(key) else {
        return Ok(BTreeMap::new());
    };
    let table = value
        .as_object()
        .with_context(|| format!("{key}: not an object"))?;
    table
        .iter()
        .map(|(k, v)| Ok((k.clone(), text(v, k)?)))
        .collect()
}

/// Absolute, not `/`, and nothing in it that means another place.
fn plain_path(path: &str) -> Result<String> {
    let parts = path.strip_prefix('/').map(|rest| rest.split('/'));
    ensure!(
        parts.is_some_and(|mut p| p.all(|c| !["", ".", ".."].contains(&c))),
        "not a plain absolute path: {path:?}"
    );
    Ok(path.to_owned())
}
