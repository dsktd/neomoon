//! What the user gives a role beside its spec, without systemd and with a bwrap that only says its arguments. A mount by the
//! real one is in nix/v2-trial-check.nix.

use std::env;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::os::unix::fs::symlink;
use std::path::Path;
use std::path::PathBuf;
use std::process::Command;
use std::process::Output;

use neomoon::Grant;
use neomoon::Mode;
use neomoon::NEOMOON;
use neomoon::Store;
use serde_json::Value;
use serde_json::json;

/// A home with the role `test`.
struct Host {
    home: PathBuf,
    store: Store,
}

fn tool(name: &str) -> PathBuf {
    let path = env::var_os("PATH").unwrap();
    let mut found = env::split_paths(&path).map(|folder| folder.join(name));
    found.find(|file| file.exists()).unwrap()
}

impl Host {
    fn new(name: &str) -> Host {
        let home = env::temp_dir().join(format!("neomoon-grant-{name}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&home);
        let v2 = home.join(".local/state/neomoon-v2");
        fs::create_dir_all(v2.join("test/home")).unwrap();
        let home = fs::canonicalize(&home).unwrap();
        let v2 = home.join(".local/state/neomoon-v2");
        let bwrap = v2.join("bwrap");
        fs::write(&bwrap, "#!/bin/sh\nprintf '%s\\n' \"$@\"\n").unwrap();
        fs::set_permissions(&bwrap, fs::Permissions::from_mode(0o755)).unwrap();
        fs::write(v2.join("filter"), "").unwrap();
        fs::create_dir(home.join("own")).unwrap();
        let host = Host {
            store: Store::open(&v2.join("state")).unwrap(),
            home,
        };
        host.write(json!({"ro": [], "rw": [host.path("own")]}));
        // as a start by systemd leaves it
        host.change(&format!(
            "INSERT INTO wanted VALUES ('test', '{}')",
            host.spec().display()
        ));
        host
    }

    fn change(
        &self,
        query: &str,
    ) {
        let store = self.path(".local/state/neomoon-v2/state/store.sqlite");
        let db = rusqlite::Connection::open(store).unwrap();
        db.execute(query, []).unwrap();
    }

    fn path(
        &self,
        name: &str,
    ) -> String {
        self.home.join(name).to_str().unwrap().to_owned()
    }

    fn folder(
        &self,
        name: &str,
    ) -> String {
        fs::create_dir_all(self.home.join(name)).unwrap();
        self.path(name)
    }

    /// A repository as git makes it, as far as it matters here; `git` is the folder of its data.
    fn repository(
        &self,
        git: &str,
    ) {
        for name in ["objects", "refs", "hooks"] {
            self.folder(&format!("{git}/{name}"));
        }
        for name in ["HEAD", "config"] {
            fs::write(self.home.join(git).join(name), "").unwrap();
        }
    }

    fn spec(&self) -> PathBuf {
        self.home.join(".local/state/neomoon-v2/test/role.json")
    }

    fn write(
        &self,
        more: Value,
    ) {
        let v2 = |name: &str| self.path(&format!(".local/state/neomoon-v2/{name}"));
        let mut spec = json!({
            "role": "test", "model": "haiku", "home": v2("test/home"), "claude": "/opt/claude", "filter": v2("filter"),
            "limits": {"memory": "4G", "tasks": 512, "cpus": "0-1"},
            "tools": {"bwrap": v2("bwrap"), "pasta": "/bin/pasta", "sh": tool("sh"), "cat": tool("cat")},
        });
        for (key, value) in more.as_object().unwrap() {
            spec[key] = value.clone();
        }
        fs::write(self.spec(), spec.to_string()).unwrap();
    }

    fn give(
        &self,
        path: &str,
        rw: bool,
        until: Option<i64>,
    ) -> Result<(), String> {
        let path = path.to_owned();
        let grant = Grant { path, rw, until };
        self.store
            .grant(&self.home, &self.spec(), &grant)
            .map_err(|e| format!("{e:#}"))
    }

    /// What a start would have, and its command.
    fn start(&mut self) -> (Vec<Grant>, Vec<String>) {
        let mut spec = self.store.load_spec(&self.spec()).unwrap();
        let laid = self
            .store
            .lay_grants(&mut spec, &self.spec(), &self.home)
            .unwrap();
        self.store.add_session("test", "test").unwrap();
        let mut command = self.store.command(&spec, "test", Mode::Plain).unwrap();
        // without the shell around it that writes the journal
        (laid, command.split_off(6))
    }

    fn show(
        &self,
        alive: bool,
    ) -> Vec<Value> {
        self.store.show_grants(&self.home, |_| Ok(alive)).unwrap()
    }
}

impl Drop for Host {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.home);
    }
}

fn run(command: &[String]) -> Output {
    Command::new(&command[0])
        .args(&command[1..])
        .output()
        .unwrap()
}

/// What bwrap is told to mount from open files: each place with the flag.
fn mounted(output: &Output) -> Vec<(String, String)> {
    let said = String::from_utf8(output.stdout.clone()).unwrap();
    let args: Vec<&str> = said.lines().collect();
    args.windows(3)
        .filter(|w| w[0].ends_with("bind-fd"))
        .map(|w| (w[2].to_owned(), w[0].to_owned()))
        .collect()
}

#[test]
fn a_grant_is_mounted_until_it_is_taken_back_or_over() {
    let mut host = Host::new("life");
    let (plain, before) = host.start();
    assert!(plain.is_empty());
    let (docs, work) = (host.folder("docs"), host.folder("it's \"work\" $x"));
    host.give(&docs, false, None).unwrap();
    host.give(&work, true, Some(4_000_000_000)).unwrap();
    let (laid, command) = host.start();
    assert_eq!(laid.len(), 2);
    let out = run(&command);
    assert!(out.status.success(), "{out:?}");
    let pairs = |list: &[(&str, &str)]| {
        let list = list.iter().map(|(a, b)| ((*a).to_owned(), (*b).to_owned()));
        list.collect::<Vec<_>>()
    };
    let both = [
        (docs.as_str(), "--ro-bind-fd"),
        (work.as_str(), "--bind-fd"),
    ];
    assert_eq!(mounted(&out), pairs(&both));

    // what it has now it is told once, as Neomoon's own words
    host.store.gave("test", &laid).unwrap();
    host.store.gave("test", &laid).unwrap();
    let told = host.store.messages("test").unwrap();
    assert_eq!(told.len(), 1, "{told:?}");
    assert_eq!(told[0].sender, NEOMOON);
    let first = format!("The user gave you {docs}, read-only, until the user takes it back.");
    assert!(told[0].text.starts_with(&first), "{}", told[0].text);
    assert!(told[0].text.contains("read-write, until 2096-10-0"));

    let state = |row: &Value| (row["has"] == true, row["due"] == true);
    assert!(host.show(true).iter().all(|r| state(r) == (true, false)));
    // one that rests has nothing, and is not to be started for it
    assert!(host.show(false).iter().all(|r| state(r) == (false, false)));

    host.store.ungrant("test", &docs).unwrap();
    assert!(host.store.ungrant("test", &docs).is_err());
    let rows = host.show(true);
    let gone = rows.iter().find(|r| r["path"] == docs.as_str()).unwrap();
    assert_eq!(state(gone), (true, true));
    // its time cannot be over when it is given, so it is written as the clock would leave it
    host.change("UPDATE grants SET until = 1");
    assert!(host.show(true).iter().all(|r| state(r) == (true, true)));
    let (laid, command) = host.start();
    assert!(laid.is_empty());
    assert_eq!(command, before);
    host.store.gave("test", &laid).unwrap();
    assert!(host.show(true).is_empty());
    assert!(host.give(&docs, false, Some(1)).is_err());
}

#[test]
fn what_is_neomoons_the_hosts_or_a_key_is_refused_and_what_holds_it() {
    let host = Host::new("kept");
    for name in [
        ".config/neomoon/roles",
        ".config/claude",
        ".claude/projects",
        ".ssh",
        ".gnupg",
        ".local/share/claude/mechanic",
        ".local/share/claude-secrets/inbox",
        ".local/state/neomoon-v2/state",
        ".local/state/neomoon-v2/other/home",
        "claude/.services/usage-db",
        "claude/.build/wow-addons/config/a",
        "keys/ssh",
    ] {
        host.folder(name);
    }
    // one that the user keeps elsewhere
    fs::remove_dir(host.home.join(".ssh")).unwrap();
    symlink("keys/ssh", host.home.join(".ssh")).unwrap();
    let mut refused: Vec<String> = [
        ".config",
        ".config/neomoon",
        ".config/neomoon/roles",
        ".config/claude",
        ".claude",
        ".claude/projects",
        ".gnupg",
        ".local",
        ".local/share",
        ".local/share/claude",
        ".local/share/claude/mechanic",
        ".local/share/claude-secrets/inbox",
        ".local/state",
        ".local/state/neomoon-v2",
        ".local/state/neomoon-v2/state",
        ".local/state/neomoon-v2/other",
        ".local/state/neomoon-v2/other/home",
        "claude",
        "claude/.services",
        "claude/.services/usage-db",
        "claude/.build",
        "claude/.build/wow-addons/config/a",
        "keys",
        "keys/ssh",
    ]
    .map(|name| host.path(name))
    .into();
    let above = host
        .home
        .ancestors()
        .map(|p| p.to_str().unwrap().to_owned());
    refused.extend(above);
    refused.extend(["/proc", "/sys", "/dev", "/dev/shm", "/proc/self"].map(str::to_owned));
    for path in &refused {
        for rw in [false, true] {
            assert!(host.give(path, rw, None).is_err(), "{path} {rw}");
        }
    }
    let why = host.give(&host.path(".config"), false, None).unwrap_err();
    assert!(why.contains(".config/neomoon, which no role"), "{why}");
    assert!(host.store.grants("test").unwrap().is_empty());
}

#[test]
fn a_link_is_not_followed_at_a_start_nor_after_its_check() {
    let mut host = Host::new("link");
    let (folder, other) = (host.folder("top/folder"), host.folder("other"));
    symlink("top", host.home.join("way")).unwrap();
    let why = host
        .give(&host.path("way/folder"), false, None)
        .unwrap_err();
    assert!(why.contains("goes through a link"), "{why}");

    host.give(&folder, true, None).unwrap();
    let (_, command) = host.start();
    assert!(run(&command).status.success());
    // swapped once the command is made
    for (name, target) in [("top/folder", other.as_str()), ("top", "moved")] {
        let place = host.home.join(name);
        fs::rename(&place, host.home.join("moved")).unwrap();
        symlink(target, &place).unwrap();
        let out = run(&command);
        assert!(!out.status.success() && out.stdout.is_empty(), "{out:?}");
        assert!(String::from_utf8_lossy(&out.stderr).contains("goes through a link"));
        // and the next start is without it
        assert!(host.start().0.is_empty(), "{name}");
        fs::remove_file(&place).unwrap();
        fs::rename(host.home.join("moved"), &place).unwrap();
        assert_eq!(host.start().0.len(), 1);
    }
    fs::remove_dir(&folder).unwrap();
    assert!(host.start().0.is_empty());
    assert!(
        host.show(true)[0]["why"]
            .as_str()
            .unwrap()
            .contains("not there")
    );
}

#[test]
fn gits_settings_in_a_writable_folder_stay_as_they_are() {
    let mut host = Host::new("git");
    let code = host.folder("code");
    host.repository("code/a/b/.git");
    host.repository("code/a/b/.git/modules/sub");
    host.repository("code/bare.git");
    // a folder that a role made to look like one hides none below it
    host.repository("code/fake");
    host.repository("code/fake/real/.git");
    fs::remove_dir(host.home.join("code/bare.git/hooks")).unwrap();
    host.folder("code/tree");
    fs::write(host.home.join("code/tree/.git"), "gitdir: x").unwrap();
    host.give(&code, true, None).unwrap();
    let out = run(&host.start().1);
    let mounts = mounted(&out);
    let flag = |name: &str| {
        let path = host.path(name);
        let found = mounts.iter().find(|(place, _)| *place == path);
        found
            .unwrap_or_else(|| panic!("{name}: {mounts:?}"))
            .1
            .as_str()
    };
    for git in [
        "a/b/.git",
        "a/b/.git/modules/sub",
        "bare.git",
        "fake/real/.git",
    ] {
        for name in ["hooks", "config"] {
            assert_eq!(flag(&format!("code/{git}/{name}")), "--ro-bind-fd");
        }
        // none of the folders on the way can be moved away
        let mut way = Path::new(git);
        while way != Path::new("") {
            assert_eq!(flag(&format!("code/{}", way.display())), "--bind-fd");
            way = way.parent().unwrap();
        }
    }
    assert_eq!(flag("code/tree/.git"), "--ro-bind-fd");

    for inside in ["code/a/b/.git/hooks", "code/bare.git/refs"] {
        let why = host.give(&host.path(inside), true, None).unwrap_err();
        assert!(why.contains("git data"), "{why}");
    }
    // read-only needs none of it
    host.give(&code, false, None).unwrap();
    assert_eq!(mounted(&run(&host.start().1)).len(), 1);
    // settings that lie elsewhere could not be kept
    fs::remove_dir(host.home.join("code/a/b/.git/hooks")).unwrap();
    symlink(
        host.folder("elsewhere"),
        host.home.join("code/a/b/.git/hooks"),
    )
    .unwrap();
    let why = host.give(&code, true, None).unwrap_err();
    assert!(why.contains("goes through a link"), "{why}");
}

#[test]
fn a_file_is_given_to_read_alone_and_the_sandboxs_own_places_stay() {
    let host = Host::new("fits");
    host.folder("papers");
    let file = host.path("papers/a.pdf");
    fs::write(&file, "").unwrap();
    host.give(&file, false, None).unwrap();
    let why = host.give(&file, true, None).unwrap_err();
    assert!(
        why.contains(&format!("{}, or", host.path("papers"))),
        "{why}"
    );

    let why = host.give(&host.folder("own/part"), true, None).unwrap_err();
    assert!(why.contains("has it already"), "{why}");
    let (shown, mask) = (host.folder("shown"), host.folder("shown/mask"));
    let nothing = host.folder("nothing");
    host.write(json!({
        "ro": [shown, format!("{nothing}:{mask}"), format!("{nothing}:{}", host.path("big/missing"))],
        "links": {host.path("linked/env"): "/bin/env"},
    }));
    host.give(&shown, true, None).unwrap();
    for name in ["shown/mask", "shown/mask/in", "big", "linked"] {
        let why = host.give(&host.folder(name), false, None).unwrap_err();
        assert!(why.contains("the sandbox has its own"), "{name}: {why}");
    }
    assert!(host.give("/tmp", false, None).is_err());

    // a service gets none
    let mut spec: Value = serde_json::from_str(&fs::read_to_string(host.spec()).unwrap()).unwrap();
    spec["program"] = json!(["/bin/sh"]);
    for key in ["claude", "model"] {
        spec.as_object_mut().unwrap().remove(key);
    }
    fs::write(host.spec(), spec.to_string()).unwrap();
    let why = host.give(&file, false, None).unwrap_err();
    assert!(why.contains("is a service"), "{why}");
}
