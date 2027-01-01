//! Without claude, systemd or bwrap: the argument lists and the refusals.

use std::fs;
use std::path::Path;

use neomoon::Mode;
use neomoon::Spec;
use neomoon::Store;
use neomoon::host_config;
use neomoon::host_device;
use serde_json::Value;
use serde_json::json;

fn sample() -> Value {
    json!({
        "role": "test",
        "model": "haiku",
        "home": "/w/home",
        "ro": ["/w/etc:/etc", "/w/work/docs", "/nix/store/b"],
        "rw": ["/w/work", "/w/store/nix:/nix"],
        "ports": [47312, 47313],
        "limits": {"memory": "4G", "tasks": 512, "cpus": "0-1"},
        "env": {"PATH": "/nix/store/c/bin"},
        "links": {"/lib64/ld-linux-x86-64.so.2": "/nix/store/g/lib/ld-linux-x86-64.so.2"},
        "claude": "/opt/claude",
        "tools": {"bwrap": "/nix/store/b/bin/bwrap", "pasta": "/nix/store/p/bin/pasta",
                  "sh": "/nix/store/s/bin/sh", "cat": "/nix/store/c/bin/cat"},
        "filter": "/w/filter",
        "settings": "/opt/settings.json",
        "plugins": ["/opt/plugin", "/opt/other"]
    })
}

fn has(
    args: &[String],
    run: &[&str],
) -> bool {
    args.windows(run.len()).any(|w| w == run)
}

/// The host's side of every mount.
fn sources(args: &[String]) -> Vec<&str> {
    let mut sources: Vec<&str> = args
        .windows(2)
        .filter(|w| w[0].ends_with("bind") || w[0].ends_with("bind-try"))
        .map(|w| w[1].as_str())
        .collect();
    sources.sort();
    sources
}

#[test]
fn every_wall_is_there_and_no_other_path() {
    let spec = Spec::parse(&sample().to_string()).unwrap();
    let args = spec.args(Mode::Unit, "u.service", "/s/1.input", "/s/1.journal", None);
    for wall in [
        &["--unshare-user"][..],
        &["--unshare-pid"],
        &["--unshare-ipc"],
        &["--unshare-uts"],
        &["--unshare-cgroup"],
        &["--new-session"],
        &["--die-with-parent"],
        &["--cap-drop", "ALL"],
        &["--clearenv"],
        &["--remount-ro", "/"],
        &["--seccomp", "9"],
        &["-t", "127.0.0.1/47312,47313"],
        &["-u", "none", "-T", "none", "-U", "none"],
        &["--no-map-gw"],
        &["-p", "MemoryMax=4G"],
        &["-p", "MemorySwapMax=0"],
        &["-p", "TasksMax=512"],
        &["-p", "AllowedCPUs=0-1"],
        &[
            "-p",
            r#"ExecStopPost=/nix/store/s/bin/sh -c 'echo >>"$$1"' sh "/s/ended""#,
        ],
        &["--unit=u.service"],
        &["--ro-bind", "/s/1.input", "/run/neomoon/input"],
        &["--ro-bind", "/s/prompt", "/run/neomoon/prompt"],
        &["--append-system-prompt-file", "/run/neomoon/prompt"],
        &["--settings", "/opt/settings.json"],
        &["--setenv", "ENABLE_CLAUDEAI_MCP_SERVERS", "false"],
        &["--plugin-dir", "/opt/plugin", "--plugin-dir", "/opt/other"],
        &["--bind", "/w/home", "/home/role"],
        // claude's tools run in the cage, and what its own shell reads is empty
        &["--ro-bind", "/s/cage", "/run/neomoon/cage"],
        &["--setenv", "CLAUDE_CODE_SHELL_PREFIX", "/run/neomoon/cage"],
        &["--setenv", "CLAUDE_CONFIG_DIR", "/home/role/.claude"],
        &["--ro-bind", "/s/empty", "/home/role/.bashrc"],
        &["--ro-bind", "/s/empty", "/home/role/.bash_profile"],
        &["--ro-bind", "/s/empty", "/home/role/.claude/settings.json"],
        &[
            "--ro-bind",
            "/s/empty",
            "/home/role/.claude/settings.local.json",
        ],
    ] {
        assert!(has(&args, wall), "{wall:?}");
    }
    assert_eq!(
        sources(&args),
        [
            "/nix/store/b",
            "/s/1.input",
            "/s/cage",
            "/s/empty",
            "/s/empty",
            "/s/empty",
            "/s/empty",
            "/s/prompt",
            "/w/etc",
            "/w/home",
            "/w/store/nix",
            "/w/work",
            "/w/work/docs"
        ]
    );
    let at = |what: &str| args.iter().position(|a| a == what).unwrap();
    // what acts through the user's account is off
    let denied = &args[at("--disallowedTools") + 1];
    assert!(denied.split(',').any(|tool| tool == "RemoteTrigger"));
    // the pipe has lost its name before claude runs
    let feed = args.iter().find(|a| a.contains("mkfifo")).unwrap();
    assert!(feed.find("rm /tmp/input").unwrap() < feed.find(r#"exec "$@""#).unwrap());
    // the journal is named once, to the shell outside bwrap
    assert_eq!(args.iter().filter(|a| *a == "/s/1.journal").count(), 1);
    assert!(at("/s/1.journal") < at("/nix/store/b/bin/bwrap"));
    // a read-only folder in a writable one is mounted after it
    assert!(at("/w/work") < at("/w/work/docs"));

    let plain = spec.args(Mode::Plain, "u.service", "/s/1.input", "/s/1.journal", None);
    assert!(
        !plain
            .iter()
            .any(|a| a == "systemd-run" || a.ends_with("/pasta"))
    );
    assert!(has(&plain, &["--cap-drop", "ALL"]) && has(&plain, &["--seccomp", "9"]));
    assert_eq!(sources(&plain), sources(&args));
}

#[test]
fn a_bad_spec_is_refused() {
    let check = |key: &str, value: Value| {
        let mut spec = sample();
        spec[key] = value;
        Spec::parse(&spec.to_string()).and_then(|s| {
            s.check(Path::new("/w/state"), Path::new("/w/role.json"))?;
            s.startable()
        })
    };
    check("role", json!("test")).unwrap();
    for (key, value) in [
        ("surprise", json!(1)),
        ("home", Value::Null),
        ("limits", json!({"memory": "4G"})),
        ("ro", json!(["relative"])),
        ("ro", json!(["/a/../b"])),
        ("ro", json!(["/"])),
        ("ro", json!(["/w"])),
        ("rw", json!(["/w/state/sessions"])),
        ("ro", json!(["/a:/proc/x"])),
        ("rw", json!(["/w"])),
        ("rw", json!(["/nix/store"])),
        ("filter", json!("/w/home/filter")),
        ("ro", json!(["/w/etc:/etc"])), // no bwrap for the cage
        ("settings", json!("settings.json")),
        (
            "bus",
            json!({"words": "/w/work/words", "inbox": "/w/inbox.jsonl", "stream": "/w/stream",
                "heartbeat": "/w/heartbeat"}),
        ),
        ("rest", json!("yes")),
        ("bus", json!({"words": "/words"})),
        ("plugins", json!(["/opt/../plugin"])),
        ("ports", json!([0])),
        ("env", json!({"HOME": "/x"})),
    ] {
        assert!(check(key, value.clone()).is_err(), "{key} {value}");
    }
}

#[test]
fn only_the_host_ports_a_spec_names_are_opened() {
    let parse = |ports: Value| {
        let mut spec = sample();
        spec["host_ports"] = ports;
        Spec::parse(&spec.to_string())
    };
    let outward = |spec: &Spec, mode| {
        let args = spec.args(mode, "u.service", "/s/1.input", "/s/1.journal", None);
        let at = args.iter().position(|a| a == "-T");
        at.map(|at| args[at..at + 4].join(" "))
    };
    // no list, no opening, and never UDP
    let none = Spec::parse(&sample().to_string()).unwrap();
    assert_eq!(outward(&none, Mode::Unit).unwrap(), "-T none -U none");
    let none = parse(json!([])).unwrap();
    assert_eq!(outward(&none, Mode::Unit).unwrap(), "-T none -U none");
    let two = parse(json!([9001, 80])).unwrap();
    assert_eq!(outward(&two, Mode::Unit).unwrap(), "-T 9001,80 -U none");
    assert_eq!(outward(&two, Mode::Plain), None);

    for wrong in [
        json!(9001),
        json!("all"),
        json!(["9001"]),
        json!(["9001-9002"]),
        json!(["auto"]),
        json!([0]),
        json!([-1]),
        json!([65536]),
        json!([9001.5]),
        json!([null]),
        json!([[9001, 9002]]),
        // pasta does not start with the first, and forwards the second in a circle
        json!([9001, 9001]),
        json!([47312]),
    ] {
        assert!(parse(wrong.clone()).is_err(), "{wrong}");
    }

    // the sign-in needs none
    let dir = std::env::temp_dir().join(format!("neomoon-host-ports-{}", std::process::id()));
    let _ = fs::remove_dir_all(&dir);
    let login = Store::open(&dir).unwrap().login_command(&two, Mode::Unit);
    assert!(has(&login.unwrap(), &["-T", "none", "-U", "none"]));
    fs::remove_dir_all(&dir).unwrap();
}

/// The sample with a program in claude's place, without what only claude has.
fn program() -> Value {
    let mut spec = sample();
    let keys = spec.as_object_mut().unwrap();
    for key in ["claude", "model", "settings", "plugins"] {
        keys.remove(key);
    }
    spec["program"] = json!(["/opt/service", "--once"]);
    spec
}

#[test]
fn a_program_has_the_same_walls_and_nothing_of_claude() {
    let spec = Spec::parse(&program().to_string()).unwrap();
    let claude = Spec::parse(&sample().to_string()).unwrap();
    let args = |spec: &Spec, mode| spec.args(mode, "u.service", "/s/1.input", "/s/1.journal", None);
    for mode in [Mode::Unit, Mode::Plain] {
        let (ours, theirs) = (args(&spec, mode), args(&claude, mode));
        assert!(ours.ends_with(&["--".into(), "/opt/service".into(), "--once".into()]));
        // the walls, limits and network are claude's
        let walls = |args: &[String]| {
            let from = args.iter().position(|a| a == "--unshare-user").unwrap();
            let to = args.iter().position(|a| a == "--remount-ro").unwrap();
            let own = [
                "--ro-bind /s/1.input /run/neomoon/input",
                "--ro-bind /s/prompt /run/neomoon/prompt",
                "--ro-bind /s/cage /run/neomoon/cage",
                "--ro-bind /s/empty /home/role/.bashrc",
                "--ro-bind /s/empty /home/role/.bash_profile",
                "--ro-bind /s/empty /home/role/.claude/settings.json",
                "--ro-bind /s/empty /home/role/.claude/settings.local.json",
                "--setenv CLAUDE_CODE_SHELL_PREFIX /run/neomoon/cage",
                "--setenv CLAUDE_CONFIG_DIR /home/role/.claude",
            ];
            let mut said = args[from..to].join(" ");
            for own in own {
                said = said.replace(&format!(" {own}"), "");
            }
            said
        };
        assert_eq!(walls(&ours), walls(&theirs));
        assert_eq!(
            sources(&ours),
            [
                "/nix/store/b",
                "/w/etc",
                "/w/home",
                "/w/store/nix",
                "/w/work",
                "/w/work/docs"
            ]
        );
        let said = ours.join(" ");
        for none in [
            "/s/1.journal",
            "/s/1.input",
            "prompt",
            "stream-json",
            "/run/neomoon/cage",
            "/nix/store/c/bin/cat",
        ] {
            assert!(!said.contains(none), "{none}: {said}");
        }
    }
    let unit = args(&spec, Mode::Unit);
    assert!(has(&unit, &["--unit=u.service"]) && has(&unit, &["-p", "MemoryMax=4G"]));
    assert!(unit.iter().any(|a| a.ends_with(r#"sh "/s/ended""#)));

    // the one wall that is a program's own: no network
    let parse = |mut spec: Value, network: Value| {
        spec["network"] = network;
        Spec::parse(&spec.to_string())
    };
    let mut alone = program();
    alone["ports"] = json!([]); // as service.py has it
    let with = parse(alone.clone(), json!(true)).unwrap();
    let without = parse(alone.clone(), json!(false)).unwrap();
    for mode in [Mode::Unit, Mode::Plain] {
        let mut with = args(&with, mode);
        if let Some(pasta) = with.iter().position(|a| a.ends_with("/pasta")) {
            let end = pasta + with[pasta..].iter().position(|a| a == "--").unwrap();
            with.drain(pasta..=end);
        }
        let mut without = args(&without, mode);
        let net = without.iter().position(|a| a == "--unshare-net").unwrap();
        without.remove(net);
        assert_eq!(without, with);
    }
    assert!(!unit.iter().any(|a| a == "--unshare-net"));
    assert!(parse(alone.clone(), json!("no")).is_err());
    assert!(parse(program(), json!(false)).is_err()); // it has ports
    alone["host_ports"] = json!([9001]);
    assert!(parse(alone, json!(false)).is_err());
    let mut claude = sample();
    claude["ports"] = json!([]);
    for network in [true, false] {
        assert!(parse(claude.clone(), json!(network)).is_err());
    }
}

fn on_lan(ports: Value) -> Value {
    let mut spec = program();
    spec["lan_ports"] = ports;
    spec
}

#[test]
fn a_program_is_given_the_lan_ports_it_names() {
    let inward = |spec: Value, mode| {
        let spec = Spec::parse(&spec.to_string()).unwrap();
        let args = spec.args(mode, "u.service", "/s/1.input", "/s/1.journal", None);
        let from = args.iter().position(|a| a == "-t")?;
        let to = args.iter().position(|a| a == "-T").unwrap();
        Some(args[from..to].join(" "))
    };
    let both = on_lan(json!({"tcp": [8443, 8080], "udp": [47614]}));
    assert_eq!(
        inward(both.clone(), Mode::Unit).unwrap(),
        "-t 127.0.0.1/47312,47313 -t 0.0.0.0/8443,8080 -u 0.0.0.0/47614"
    );
    assert_eq!(inward(both, Mode::Plain), None);
    let mut alone = on_lan(json!({"udp": [47614]}));
    alone["ports"] = json!([]);
    assert_eq!(
        inward(alone, Mode::Unit).unwrap(),
        "-t none -u 0.0.0.0/47614"
    );
    for wrong in [
        json!([47614]),
        json!({"sctp": [1]}),
        json!({"udp": ["all"]}),
        json!({"udp": [47614, 47614]}),
        json!({"tcp": [0]}),
        json!({"tcp": [47312]}), // in ports
    ] {
        let why = Spec::parse(&on_lan(wrong.clone()).to_string()).unwrap_err();
        assert!(
            !why.to_string().contains("unknown key \"lan_ports\""),
            "{wrong}: {why}"
        );
    }
    let mut offline = on_lan(json!({"udp": [47614]}));
    offline["ports"] = json!([]);
    offline["network"] = json!(false);
    assert!(Spec::parse(&offline.to_string()).is_err());
}

#[test]
fn a_role_that_asks_for_a_lan_port_is_refused() {
    for ports in [json!({"udp": [47614]}), json!({})] {
        let mut role = sample();
        role["lan_ports"] = ports;
        let why = Spec::parse(&role.to_string()).unwrap_err().to_string();
        assert_eq!(why, "lan_ports: only a program is given one");
    }
}

#[test]
fn a_lan_port_that_the_host_does_not_name_is_refused() {
    let named = |ports: Value, config: Value| {
        Spec::parse(&on_lan(ports).to_string())
            .unwrap()
            .lan_named(&config.to_string())
            .map_err(|e| e.to_string())
    };
    let (tcp, udp) = (json!({"tcp": [8443]}), json!({"udp": [47614]}));
    let entry = |more: Value| {
        let mut entry = json!({"host": 8443, "container": 8443, "scope": "lan"});
        entry
            .as_object_mut()
            .unwrap()
            .extend(more.as_object().unwrap().clone());
        json!({"ports": [entry]})
    };
    named(tcp.clone(), entry(json!({}))).unwrap();
    named(json!({"udp": [8443]}), entry(json!({"proto": "udp"}))).unwrap();
    named(udp.clone(), json!({"remote": {"iroh_port": 47614}})).unwrap();

    for config in [
        json!({}),
        entry(json!({"scope": "host"})),
        entry(json!({"proto": "udp"})),
        entry(json!({"from": "host"})),
        entry(json!({"host": 8080})),
        json!({"ports": [{"host": 8443, "container": 8443}]}), // the scope is host without one
        json!({"remote": {"iroh_port": 8443}}),                // that one is UDP
    ] {
        let why = named(tcp.clone(), config.clone()).expect_err(&config.to_string());
        assert!(
            why.contains("tcp 8443") && why.contains("programs.neomoon.ports"),
            "{why}"
        );
    }
    for config in [
        json!({"remote": {"iroh_port": 47615}}),
        json!({"remote": {"iroh": false, "iroh_port": 47614}}),
        json!({"ports": [{"host": 47614, "container": 47614, "scope": "lan"}]}),
    ] {
        let why = named(udp.clone(), config.clone()).expect_err(&config.to_string());
        assert!(
            why.contains("udp 47614") && why.contains("programs.neomoon.remote.iroh.port"),
            "{why}"
        );
    }
}

#[test]
fn a_list_of_lan_ports_outside_the_nix_store_is_refused() {
    let dir = std::env::temp_dir().join(format!("neomoon-lan-{}", std::process::id()));
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).unwrap();
    let file = dir.join("config.json");
    assert!(host_config(&file).is_err());
    fs::write(&file, r#"{"remote": {"iroh_port": 47614}}"#).unwrap();
    std::os::unix::fs::symlink(&file, dir.join("link.json")).unwrap();
    for name in ["config.json", "link.json"] {
        let why = host_config(&dir.join(name)).unwrap_err().to_string();
        assert!(why.contains("not in /nix/store"), "{why}");
    }
    fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn a_sign_in_has_the_masks_of_a_session() {
    let dir = std::env::temp_dir().join(format!("neomoon-login-{}", std::process::id()));
    let _ = fs::remove_dir_all(&dir);
    let store = Store::open(&dir).unwrap();
    let spec = Spec::parse(&sample().to_string()).unwrap();
    let login = store.login_command(&spec, Mode::Plain).unwrap();
    let empty = fs::canonicalize(&dir).unwrap().join("empty");
    assert_eq!(fs::read(&empty).unwrap(), b"");
    let session = spec.args(Mode::Plain, "u.service", "/s/1.input", "/s/1.journal", None);
    let masked: Vec<&String> = session
        .windows(3)
        .filter(|w| w[0] == "--ro-bind" && w[1] == "/s/empty")
        .map(|w| &w[2])
        .collect();
    assert_eq!(masked.len(), 4);
    for file in masked {
        let mask = ["--ro-bind", empty.to_str().unwrap(), file];
        assert!(has(&login, &mask), "{file}");
    }
    assert!(login.ends_with(&["auth".into(), "login".into(), "--claudeai".into()]));
    let program = Spec::parse(&program().to_string()).unwrap();
    assert!(store.login_command(&program, Mode::Plain).is_err());
    fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn a_spec_names_claude_or_a_program() {
    let parse = |spec: Value| Spec::parse(&spec.to_string());
    parse(program()).unwrap();
    let mut both = program();
    both["claude"] = json!("/opt/claude");
    assert!(parse(both).is_err());
    let mut neither = program();
    neither.as_object_mut().unwrap().remove("program");
    assert!(parse(neither).is_err());
    for (key, value) in [
        ("program", json!([])),
        ("program", json!("/opt/service")),
        ("program", json!(["service"])),
        ("program", json!(["/opt/service", 1])),
        ("model", json!("haiku")),
        ("prompt", json!([])),
        ("settings", json!("/opt/settings.json")),
        ("plugins", json!([])),
        (
            "bus",
            json!({"words": "/x/words", "inbox": "/x/inbox.jsonl", "stream": "/x/stream",
                "heartbeat": "/x/heartbeat"}),
        ),
        ("rest", json!(true)),
    ] {
        let mut spec = program();
        spec[key] = value.clone();
        assert!(parse(spec).is_err(), "{key} {value}");
    }
}

#[test]
fn a_prompt_behind_a_link_is_refused() {
    let dir = std::env::temp_dir().join(format!("neomoon-prompt-{}", std::process::id()));
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(dir.join("home")).unwrap();
    fs::create_dir(dir.join("bwrap")).unwrap();
    let dir = fs::canonicalize(&dir).unwrap();
    let store = Store::open(&dir.join("state")).unwrap();
    fs::write(dir.join("guide.md"), "You are the test role.").unwrap();
    std::os::unix::fs::symlink("guide.md", dir.join("link.md")).unwrap();
    let load = |prompt: &str| {
        let mut spec = sample();
        spec["home"] = json!(dir.join("home"));
        spec["ro"] = json!([format!("{}/bwrap:/nix/store/b", dir.display())]);
        spec["rw"] = json!([]);
        spec["prompt"] = json!([dir.join(prompt)]);
        fs::write(dir.join("role.json"), spec.to_string()).unwrap();
        store.load_spec(&dir.join("role.json"))
    };
    load("guide.md").unwrap();
    let refused = load("link.md").unwrap_err().to_string();
    assert!(refused.contains("goes through a link"), "{refused}");
    fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn an_optional_mount_that_is_gone_or_a_link_is_left_out() {
    let dir = std::env::temp_dir().join(format!("neomoon-optional-{}", std::process::id()));
    let _ = fs::remove_dir_all(&dir);
    for name in ["home", "here", "other"] {
        fs::create_dir_all(dir.join(name)).unwrap();
    }
    let dir = fs::canonicalize(&dir).unwrap();
    std::os::unix::fs::symlink("other", dir.join("link")).unwrap();
    let store = Store::open(&dir.join("state")).unwrap();
    let load = |optional: &[&str]| {
        let mut spec = program();
        spec["home"] = json!(dir.join("home"));
        spec["ro"] = json!([dir.join("here"), dir.join("gone")]);
        spec["rw"] = json!([dir.join("link")]);
        spec["optional"] = json!(optional.iter().map(|n| dir.join(n)).collect::<Vec<_>>());
        fs::write(dir.join("role.json"), spec.to_string()).unwrap();
        store.load_spec(&dir.join("role.json"))
    };
    let spec = load(&["here", "gone", "link"]).unwrap();
    let left: Vec<&str> = spec.sources().collect();
    assert_eq!(
        left,
        [dir.join("here"), dir.join("home")].map(|p| p.to_str().unwrap().to_owned())
    );
    // only those that are named so
    assert!(load(&["here", "link"]).is_err());
    assert!(load(&["here", "gone"]).is_err());
    fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn the_second_run_is_told_to_resume() {
    let dir = std::env::temp_dir().join(format!("neomoon-resume-{}", std::process::id()));
    let _ = fs::remove_dir_all(&dir);
    let mut store = Store::open(&dir).unwrap();
    store.add_session("s1", "test").unwrap();
    let guide = dir.join("guide.md");
    fs::write(&guide, "You are the test role.").unwrap();
    let mut sample = sample();
    sample["prompt"] = json!([guide]);
    let spec = Spec::parse(&sample.to_string()).unwrap();
    let first = store.command(&spec, "s1", Mode::Plain).unwrap();
    assert!(!first.iter().any(|a| a == "--resume"));
    let prompt = fs::read_to_string(dir.join("sessions/s1/prompt")).unwrap();
    assert!(prompt.contains("from=\"user\"") && prompt.ends_with("\n\nYou are the test role."));
    assert!(has(&first, &["--chdir", "/home/role"]));
    let cage = dir.join("sessions/s1/cage");
    let text = fs::read_to_string(&cage).unwrap();
    let wall = "/nix/store/b/bin/bwrap --unshare-user";
    assert!(text.contains(wall), "{text}");
    let mode = std::os::unix::fs::PermissionsExt::mode(&fs::metadata(&cage).unwrap().permissions());
    assert_eq!(mode & 0o777, 0o755);

    let id = "0f8fad5b-d9cb-469f-a165-70867728950e";
    let init = json!({"type": "system", "subtype": "init", "session_id": id});
    fs::write(store.journal_path("s1", 1), format!("{init}\n")).unwrap();
    store.new_run("s1").unwrap();
    let second = store.command(&spec, "s1", Mode::Plain).unwrap();
    assert!(has(&second, &["--resume", id]));
    fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn a_start_is_refused_while_a_run_is_alive() {
    let dir = std::env::temp_dir().join(format!("neomoon-start-{}", std::process::id()));
    let _ = fs::remove_dir_all(&dir);
    let mut store = Store::open(&dir).unwrap();
    let dead = |_: &str| Ok(false);
    let living = |_: &str| Ok(true);

    let plain = store.claim("s1", "test", Mode::Plain, dead).unwrap();
    assert_eq!(plain.0, 2);
    assert!(store.claim("s1", "test", Mode::Plain, dead).is_err());
    assert!(store.claim("s1", "test", Mode::Unit, dead).is_err());
    assert_eq!(store.run("s1").unwrap(), 2);
    drop(plain);

    assert_eq!(store.claim("s1", "test", Mode::Unit, dead).unwrap().0, 3);
    assert!(store.claim("s1", "test", Mode::Unit, living).is_err());
    assert_eq!(store.run("s1").unwrap(), 3);
    assert_eq!(store.claim("s1", "test", Mode::Unit, dead).unwrap().0, 4);
    fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn a_program_is_given_the_devices_it_names_and_no_other() {
    let parse = |mut spec: Value, devices: Value| {
        spec["devices"] = devices;
        Spec::parse(&spec.to_string())
    };
    let args = |spec: &Spec, mode| spec.args(mode, "u.service", "/s/1.input", "/s/1.journal", None);
    let named = [
        "/dev/dri",
        "/dev/dri/renderD128",
        "/dev/dri/card0",
        "/dev/udmabuf",
    ];
    // what mesa reads about a card has colons in its name
    let card = "/sys/devices/pci0000:00/0000:00:03.1/0000:0e:00.0";
    let mut drawn = program();
    let ro = drawn["ro"].as_array_mut().unwrap();
    ro.extend([json!(card), json!(format!("{card}:/w/card"))]);
    let given = parse(drawn.clone(), json!(named)).unwrap();
    let plain = Spec::parse(&drawn.to_string()).unwrap();
    for mode in [Mode::Unit, Mode::Plain] {
        let mut with = args(&given, mode);
        for to in [card, "/w/card"] {
            assert!(with.windows(3).any(|w| w == ["--ro-bind", card, to]));
        }
        let dev = with.iter().position(|a| a == "--dev").unwrap();
        for device in named {
            let bind = ["--dev-bind", device, device];
            let at = with.windows(3).position(|w| w == bind).expect(device);
            // over the sandbox's own /dev
            assert!(at > dev, "{device}");
            with.drain(at..at + 3);
        }
        // and nothing else changes
        assert_eq!(with, args(&plain, mode));
    }
    let empty = parse(drawn, json!([])).unwrap();
    assert_eq!(args(&empty, Mode::Unit), args(&plain, Mode::Unit));

    let refused = |spec: Value, devices: Value| {
        let why = parse(spec, devices.clone()).unwrap_err().to_string();
        assert!(
            why.contains("devices: ") || why.contains("plain absolute path"),
            "{devices}: {why}"
        );
    };
    for wrong in [
        json!("/dev/dri"),
        json!([1]),
        json!(["dri"]),
        json!(["/dev"]),
        json!(["/dev/kvm"]),
        json!(["/dev/null"]),
        json!(["/dev/udmabuf/x"]),
        json!(["/dev/dri/by-path/x"]),
        json!(["/dev/dri/../kvm"]),
        json!(["/dev/dri/.."]),
        json!(["/dev/dri/"]),
        json!(["/dev/dri2"]),
        json!(["/sys"]),
    ] {
        let why = parse(program(), wrong.clone()).unwrap_err().to_string();
        assert!(!why.contains("unknown key"), "{wrong}: {why}");
        if wrong != json!([1]) {
            refused(program(), wrong);
        }
    }
    // an agent's role gets none
    refused(sample(), json!(["/dev/dri"]));
    refused(sample(), json!([]));
}

#[test]
fn a_device_that_the_host_does_not_have_as_named_is_refused() {
    let dir = std::env::temp_dir().join(format!("neomoon-device-{}", std::process::id()));
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(dir.join("home")).unwrap();
    fs::create_dir(dir.join("bwrap")).unwrap();
    let dir = fs::canonicalize(&dir).unwrap();
    fs::write(dir.join("file"), "").unwrap();
    std::os::unix::fs::symlink("/dev/null", dir.join("link")).unwrap();

    host_device(Path::new("/dev/null"), false).unwrap();
    host_device(&dir, true).unwrap();
    for (path, folder, why) in [
        (dir.join("none"), false, "does not have"),
        (dir.join("link"), false, "goes through a link"),
        (dir.join("file"), false, "no character device"),
        (dir.clone(), false, "no character device"),
        (dir.join("file"), true, "no folder"),
        (Path::new("/dev/null").into(), true, "no folder"),
    ] {
        let said = host_device(&path, folder).map_err(|e| e.to_string());
        assert!(
            said.as_ref().is_err_and(|e| e.contains(why)),
            "{}: {said:?}",
            path.display()
        );
    }

    let mut spec = program();
    spec["home"] = json!(dir.join("home"));
    spec["ro"] = json!([format!("{}/bwrap:/nix/store/b", dir.display())]);
    spec["rw"] = json!([]);
    spec["devices"] = json!(["/dev/dri/neomoon-none"]);
    fs::write(dir.join("role.json"), spec.to_string()).unwrap();
    let store = Store::open(&dir.join("state")).unwrap();
    let why = store
        .load_spec(&dir.join("role.json"))
        .unwrap_err()
        .to_string();
    assert!(why.contains("does not have /dev/dri/neomoon-none"), "{why}");
    fs::remove_dir_all(&dir).unwrap();
}
