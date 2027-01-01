# 2.0's trial on a real systemd user manager: `nix build .#checks.x86_64-linux.v2-trial` (needs KVM).
# The units are those of ./v2-trial.nix, evaluated on stubs of the few home-manager options it sets
# installed where home-manager puts them and switched by sd-switch, as its activation does.
# home-manager itself is not here.
pkgs:
{ module, package }:
let
  inherit (pkgs) lib;
  home = "/home/me";
  dir = "${home}/.local/state/neomoon-v2";
  clone = "${home}/claude/.bare/neomoon.git";

  stubs =
    { lib, ... }:
    let
      any = lib.mkOption {
        type = lib.types.attrsOf lib.types.anything;
        default = { };
      };
    in
    {
      options = {
        home.homeDirectory = lib.mkOption { type = lib.types.str; };
        home.packages = lib.mkOption {
          type = lib.types.listOf lib.types.package;
          default = [ ];
        };
        systemd.user.paths = any;
        systemd.user.services = any;
        systemd.user.sockets = any;
      };
    };
  eval =
    enable:
    (lib.evalModules {
      modules = [
        module
        stubs
        {
          _module.args.pkgs = pkgs;
          home.homeDirectory = home;
          programs.neomoon.v2Trial = {
            inherit enable;
            stageFrom = clone;
          };
        }
      ];
    }).config;
  off = eval false;
  # with a time limit that a test can wait for
  on = lib.recursiveUpdate (eval true) {
    systemd.user.services.neomoon-v2-stage.Service.ExecStart =
      lib.replaceStrings [ " 30m " ] [ " 60s " ]
        (eval true).systemd.user.services.neomoon-v2-stage.Service.ExecStart;
  };

  render = lib.generators.toINI { listsAsDuplicateKeys = true; };
  # a unit folder as home-manager makes it: the units, and a link per target that wants one
  tree =
    user:
    pkgs.linkFarm "neomoon-v2-units" (
      lib.concatLists (
        lib.mapAttrsToList
          (
            kind: set:
            lib.concatLists (
              lib.mapAttrsToList (
                name: unit:
                let
                  file = "${name}.${kind}";
                  path = pkgs.writeText file (render unit);
                in
                map (at: {
                  name = at;
                  inherit path;
                }) ([ file ] ++ map (target: "${target}.wants/${file}") (unit.Install.WantedBy or [ ]))
              ) set
            )
          )
          {
            path = user.paths or { };
            service = user.services or { };
            socket = user.sockets or { };
          }
      )
    );
  # what a later configuration would change: the starter's unit, then the socket's too
  newService = lib.recursiveUpdate on.systemd.user {
    services.neomoon-v2-trial.Service.Environment =
      on.systemd.user.services.neomoon-v2-trial.Service.Environment
      ++ [ "SWITCHED=1" ];
  };
  newSocket = lib.recursiveUpdate newService { sockets.neomoon-v2-trial.Socket.Backlog = 64; };

  # the same program at another store path, and one that can do nothing
  second = pkgs.runCommand "neomoon-v2-second" { } ''
    mkdir -p $out/bin
    ln -s ${package}/bin/neomoon $out/bin/neomoon
  '';
  broken = pkgs.writeShellScriptBin "neomoon" "exit 1";
  # one that a session has a file of
  held = pkgs.runCommand "neomoon-v2-held" { } ''
    mkdir -p $out/bin
    ln -s ${package}/bin/neomoon $out/bin/neomoon
    echo held > $out/guide
  '';

  # a stand-in for this repository, with the tests that a landing brings
  flake = pkgs.writeText "flake.nix" ''
    {
      outputs = _: let
        make = name: text: derivation {
          inherit name;
          system = "${pkgs.stdenv.hostPlatform.system}";
          builder = "/bin/sh";
          args = [ "-c" text ];
        };
      in {
        packages.${pkgs.stdenv.hostPlatform.system}.neomoon-v2 = make "stand-in" "echo > $out";
        checks.${pkgs.stdenv.hostPlatform.system}.neomoon-v2-tests = make "stand-in-tests" "TESTS";
      };
    }
  '';
  land = tool "land" ''
    set -e
    cd ${home}/work
    sed "s|TESTS|$1|" ${flake} > flake.nix
    git add flake.nix
    git -c user.name=t -c user.email=t@t commit -q --allow-empty -m landing
    [ ! -e ${clone} ] || git push -q ${clone} main
    git rev-parse HEAD
  '';

  # a role whose sandbox is a sleep: the unit around it is the real one
  tool = name: text: "${pkgs.writeShellScript name text}";
  bwrap = tool "bwrap" "exec ${pkgs.coreutils}/bin/sleep infinity";
  spec = {
    role = "test";
    model = "haiku";
    home = "${home}/role";
    ro = [ bwrap ];
    rw = [ ];
    ports = [ ];
    limits = {
      memory = "1G";
      tasks = 64;
      cpus = "0";
    };
    env = { };
    links = { };
    claude = "/opt/claude";
    tools = {
      inherit bwrap;
      pasta = tool "pasta" ''while [ "$1" != -- ]; do shift; done; shift; exec "$@"'';
      sh = "${pkgs.bash}/bin/sh";
      cat = "${pkgs.coreutils}/bin/cat";
    };
    filter = "/dev/null";
  };
  role = pkgs.writeText "role.json" (builtins.toJSON spec);

  holds = pkgs.writeText "holds.json" (
    builtins.toJSON (
      spec
      // {
        ro = [
          bwrap
          "${held}/guide:/opt/guide"
        ];
      }
    )
  );

  # one in the real pasta, which asks three ports of the host's loopback and writes down what answers
  asks = tool "asks" ''
    for port in 9001 9002 9003; do
      echo "$port: $(${pkgs.socat}/bin/socat -T5 -u TCP4:127.0.0.1:$port - 2>/dev/null)"
    done >${home}/role/answers.new
    ${pkgs.coreutils}/bin/mv ${home}/role/answers.new ${home}/role/answers
    trap exit TERM # it is process 1 there, which else ignores it
    ${pkgs.coreutils}/bin/sleep infinity &
    wait
  '';
  reach = pkgs.writeText "reach.json" (
    builtins.toJSON (
      lib.recursiveUpdate spec {
        ro = [ asks ];
        host_ports = [
          9001
          9003
        ];
        tools = {
          bwrap = asks;
          pasta = "${pkgs.passt}/bin/pasta";
        };
      }
    )
  );

  # a role in the real sandbox, which writes down at its start what it sees of a folder
  papers = "${home}/papers";
  looks = tool "looks" ''
    cd
    {
      cat ${papers}/a || echo nothing
      touch ${papers}/b && echo writes
      touch ${papers}/.git/hooks/b || echo no hooks
      for f in /proc/[0-9]*/fd/*; do case $(readlink "$f") in ${papers}*) echo "open: $f" ;; esac; done
    } >seen.new 2>/dev/null
    mv seen.new seen
    exec sleep infinity
  '';
  # lets every call through
  filter = pkgs.runCommand "filter" { } ''printf '\006\0\0\0\0\0\377\177' >$out'';
  caged = pkgs.writeText "caged.json" (
    builtins.toJSON (
      lib.recursiveUpdate spec {
        home = "${home}/cage";
        ro = [ "/nix/store" ];
        env.PATH = "${pkgs.coreutils}/bin";
        claude = looks;
        inherit filter;
        tools = {
          bwrap = "${pkgs.bubblewrap}/bin/bwrap";
          pasta = "${pkgs.passt}/bin/pasta";
        };
      }
    )
  );
in
assert
  off.home.packages == [ ]
  && off.systemd.user.paths == { }
  && off.systemd.user.services == { }
  && off.systemd.user.sockets == { };
pkgs.testers.runNixOSTest {
  name = "neomoon-v2-trial";
  nodes.machine = {
    users.users.me = {
      isNormalUser = true;
      uid = 1000;
      linger = true;
    };
    environment.systemPackages = on.home.packages ++ [
      pkgs.git
      pkgs.jq
      pkgs.sd-switch
      pkgs.socat
    ];
    boot.kernelModules = [ "tun" ];
    nix.settings.substituters = lib.mkForce [ ];
    virtualisation.additionalPaths = [
      package
      second
      broken
      role
      reach
      holds
      caged
      (tree { })
      (tree on.systemd.user)
      (tree newService)
      (tree newSocket)
    ];
  };

  testScript = ''
    import json

    me = "runuser -u me -- env HOME=${home} XDG_RUNTIME_DIR=/run/user/1000 "
    unit = "neomoon-v2-trial"
    generations = "${dir}/generations"
    ask = """echo '{"ask":"health"}' | socat -t60 - UNIX-CONNECT:${dir}/state/neomoon.sock"""


    def user(command):
        return machine.succeed(me + command)


    def runs(n):
        machine.wait_until_succeeds(f"""{ask} | jq -e '.ok and .generation == "{n}"'""", timeout=120)


    def pid(name):
        return user(f"systemctl --user show -p MainPID --value {name}").strip()


    # as home-manager's activation does it: the new files, then sd-switch
    def switch(old, new):
        user("rm -rf ${home}/.config/systemd/user")
        # links stay links, else a boot starts nothing
        user(f"cp -r --no-preserve=mode {new} ${home}/.config/systemd/user")
        user(f"env DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus sd-switch --old-units {old} --new-units {new}")


    def active(name):
        machine.succeed(me + f"systemctl --user is-active {name}")


    off = "${tree { }}"
    on = "${tree on.systemd.user}"

    machine.wait_for_unit("user@1000.service")
    user("mkdir -p ${home}/.config/systemd")
    with subtest("switching it on starts its units"):
        switch(off, on)
        active(f"{unit}.socket")
        active(f"{unit}.service")
        # after a boot nothing else has made them when an editor's sandbox starts
        user("test -d /run/user/1000/claude-wayland.d -a -d /run/user/1000/homun-bus")

    def queue():
        active("neomoon-pueue.service")
        groups = json.loads(user("neomoon-pueue group --json"))
        tasks = json.loads(user("neomoon-pueue status --json"))["tasks"].values()
        return (
            {name: (group["status"], group["parallel_tasks"]) for name, group in groups.items() if name != "default"},
            [next(iter(task["status"])) for task in tasks],
        )


    with subtest("the queue has its groups, and a kill keeps them and what waits"):
        groups = {"agents": ("Paused", 1), "builds": ("Running", 1)}
        # the build of main, which there is none of yet, had its turn at the start
        machine.wait_until_succeeds(me + "systemctl --user is-failed neomoon-v2-stage.service", timeout=120)
        machine.wait_until_succeeds(me + "neomoon-pueue status --json | jq -e '.tasks | all(.status | has(\"Done\"))'", timeout=60)
        user("neomoon-pueue clean --group builds")
        assert queue() == (groups, []), queue()
        for _ in range(4):
            user("neomoon-pueue add --group builds 'sleep infinity'")
        machine.wait_until_succeeds("test $(pgrep -cxf 'sleep infinity') = 1", timeout=60)
        old = pid("neomoon-pueue.service")
        machine.succeed(f"kill -9 {old}")
        machine.wait_until_succeeds(
            me + "systemctl --user show -p NRestarts --value neomoon-pueue.service | grep -qx 1", timeout=60
        )
        machine.wait_until_succeeds(me + "systemctl --user is-active neomoon-pueue.service", timeout=60)
        machine.wait_until_succeeds("test $(pgrep -cxf 'sleep infinity') = 1", timeout=60)
        assert queue() == (groups, ["Done", "Running", "Queued", "Queued"]), queue()
        # what follows builds, and waits for its turn
        user("neomoon-pueue reset --force --groups builds")
        machine.wait_until_fails("pgrep -xf 'sleep infinity'", timeout=60)
        user("neomoon-pueue start --group builds")

    with subtest("a sound generation runs and answers"):
        user("neomoon-v2-add ${package}")
        runs(1)
        assert "roots/1" in user("nix-store --query --roots ${package}")

    with subtest("it makes a role's spec with nothing but what is in it"):
        launcher = f"{generations}/1/share/neomoon"
        made = "${home}/made"
        flakes = "NIX_CONFIG='experimental-features = nix-command flakes'"
        user(f"env {flakes} CLAUDE=/bin/sh {launcher}/tools/python3/bin/python3 -I {launcher}/core/neomoon/sandbox/trial.py spec {made}")
        # by this it is known that the role needs the generation
        machine.succeed(f"grep -F ${package}/share/ {made}/role.json")

    with subtest("a second one takes over"):
        user("neomoon-v2-add ${second}")
        runs(2)

    with subtest("a broken one is refused"):
        user("neomoon-v2-add ${broken}")
        machine.wait_until_succeeds(f"""jq -e '.bad["3"]' {generations}/verdicts.json""", timeout=120)
        runs(2)

    user("systemd-run --user --collect --unit=stand-in -p KillMode=control-group -- ${pkgs.coreutils}/bin/sleep infinity")
    session = pid("stand-in.service")

    def session_lives():
        assert pid("stand-in.service") == session != "0"

    user("mkdir ${home}/role")
    neomoon = "${package}/bin/neomoon"
    out = user(f"{neomoon} start ${dir}/state kept ${role}")
    kept = out.split(" in ")[1].split(";")[0]

    def kept_anew(old):
        machine.wait_until_succeeds(
            me + f"systemctl --user show -p MainPID --value {kept} | grep -vxE '0|{old}'", timeout=60
        )
        return pid(kept)

    with subtest("a sandbox reaches the port of the host it was given, and not the one beside it"):
        for port in (9001, 9002):  # nothing listens on 9003, which must not keep the session from starting
            listen = f"TCP4-LISTEN:{port},bind=127.0.0.1,fork,reuseaddr"
            machine.succeed(f"systemd-run --unit=host-{port} -- ${pkgs.socat}/bin/socat {listen} SYSTEM:'echo the host'")
            machine.wait_for_open_port(port, "127.0.0.1")
        user(f"{neomoon} start ${dir}/state reach ${reach}")
        machine.wait_until_succeeds("test -e ${home}/role/answers", timeout=60)
        answers = machine.succeed("cat ${home}/role/answers").splitlines()
        assert answers == ["9001: the host", "9002: ", "9003: "], answers
        user(f"{neomoon} stop ${dir}/state reach")

    with subtest("a folder that the user gives a role is there from its next start on, and gone after the one once it is taken back"):
        user("mkdir ${home}/cage ${papers}")
        user("git init -q ${papers}")
        user("sh -c 'echo paper > ${papers}/a'")
        grants = f"{neomoon} grant show ${dir}/state | jq -c '[.[] | [.has, .due]]'"

        def seen():
            machine.wait_until_succeeds("test -e ${home}/cage/seen", timeout=60)
            return machine.succeed("cat ${home}/cage/seen").splitlines()

        # `serve` starts it again, as after a restart by `neom`
        def again():
            user("rm ${home}/cage/seen")
            user(f"systemctl --user kill -s KILL {caged}")
            return seen()

        out = user(f"{neomoon} start ${dir}/state test ${caged}")
        caged = out.split(" in ")[1].split(";")[0]
        assert seen() == ["nothing", "no hooks"], seen()
        user(f"{neomoon} grant add ${dir}/state ${caged} ${papers} --rw")
        assert user(grants).strip() == "[[false,true]]", user(grants)
        now = again()
        assert now == ["paper", "writes", "no hooks"], now
        machine.wait_until_succeeds(me + grants + " | grep -Fx '[[true,false]]'", timeout=60)
        user(f"{neomoon} status ${dir}/state | grep -F 'The user gave you ${papers}, read-write, until the user takes it back.'")
        user(f"{neomoon} grant del ${dir}/state test ${papers}")
        assert user(grants).strip() == "[[true,true]]", user(grants)
        now = again()
        assert now == ["nothing", "no hooks"], now
        user(f"{neomoon} stop ${dir}/state test")

    with subtest("a wanted session that is killed is started again"):
        first = pid(kept)
        machine.succeed(f"kill -9 {first}")
        second = kept_anew(first)
        user(f"systemctl --user kill -s KILL {kept}")
        kept_anew(second)

    with subtest("it comes back after a boot, and no more once it is stopped"):
        machine.shutdown()
        machine.start()
        machine.wait_for_unit("user@1000.service")
        runs(2)
        kept_anew(0)
        machine.wait_until_succeeds(me + "systemctl --user is-active neomoon-pueue.service", timeout=60)
        assert queue()[0] == groups, queue()
        user(f"{neomoon} stop ${dir}/state kept")
        runs(2)
        machine.fail(me + f"systemctl --user is-active {kept}")
        user("systemd-run --user --collect --unit=stand-in -p KillMode=control-group -- ${pkgs.coreutils}/bin/sleep infinity")
        session = pid("stand-in.service")

    with subtest("a restart leaves the session alone"):
        starter = pid(f"{unit}.service")
        user(f"timeout 40 systemctl --user restart {unit}.service")
        assert pid(f"{unit}.service") != starter
        runs(2)
        session_lives()

    with subtest("the starter comes back after a crash"):
        starter = pid(f"{unit}.service")
        machine.succeed(f"kill -9 {starter}")
        machine.wait_until_succeeds(
            me + f"systemctl --user show -p NRestarts --value {unit}.service | grep -qx 1", timeout=60
        )
        runs(2)
        session_lives()

    with subtest("it ends in time, and a call then starts it again"):
        user(f"timeout 40 systemctl --user stop {unit}.service")
        machine.fail("pgrep -f 'bin/neomoon serve'")
        session_lives()
        runs(2)

    def land(tests):
        return user(f"${land} '{tests}'").strip()


    def result(what, timeout=300):
        machine.wait_until_succeeds(f"jq -e '{what}' ${dir}/staging/result.json", timeout=timeout)


    good = "echo > $out"
    before = user(f"ls {generations}")

    with subtest("a landing is built and tested, and kept from the garbage collector"):
        user("git init -q -b main ${home}/work")
        land(good)
        user("mkdir -p ${home}/claude/.bare")
        user("git clone -q --bare ${home}/work ${clone}")
        first = land(good)
        result(f'.staged.commit == "{first}"')
        package = user("jq -r .staged.package ${dir}/staging/result.json").strip()
        assert f"staging/roots/{first}" in user(f"nix-store --query --roots {package}")

    with subtest("of two quick landings the last is staged, also when git had packed main away"):
        user("systemd-run --user --collect --unit=busy --setenv=PATH=/run/current-system/sw/bin -- /run/current-system/sw/bin/neom-turn -- ${pkgs.coreutils}/bin/sleep infinity")
        user("git -C ${clone} pack-refs --all")
        skipped = land(good)
        last = land(good)
        machine.wait_until_succeeds(me + "systemctl --user show -p ActiveState --value neomoon-v2-stage.service | grep -qx activating", timeout=60)
        machine.wait_until_succeeds(me + "neomoon-pueue status --json | jq -e '[.tasks[] | select(.status | has(\"Queued\"))] | length == 1'", timeout=60)
        user("systemctl --user stop busy.service")
        result(f'.staged.commit == "{last}"')
        machine.fail(f"journalctl _UID=1000 | grep -F '{skipped}: '")

    with subtest("a red one is not"):
        red = land("exit 1")
        result(f'.tried.commit == "{red}" and .tried.result == "tests failed"')
        result(f'.staged.commit == "{last}"')

    with subtest("a hung test ends at the limit, and what landed meanwhile is built then"):
        hung = land("while :; do :; done")
        result(f'.tried.commit == "{hung}" and .tried.result == "building"')
        after = land(good)
        result(f'.staged.commit == "{after}"')
        machine.succeed("journalctl _UID=1000 | grep -F 'neomoon-v2-stage.service: Main process exited, code=exited, status=124'")

    assert user(f"ls {generations}") == before, "staging made a generation"

    def inode():
        return user("stat -c %i ${dir}/state/neomoon.sock")

    held = inode()
    for what, old, new in [
        ("starter", on, "${tree newService}"),
        ("socket", "${tree newService}", "${tree newSocket}"),
    ]:
        with subtest(f"a switch that changes the {what} leaves a new starter running"):
            starter = pid(f"{unit}.service")
            switch(old, new)
            # before any question, which would start a stopped one
            active(f"{unit}.socket")
            active(f"{unit}.service")
            assert pid(f"{unit}.service") != starter
            if what == "starter":
                assert inode() == held, "the socket was not held"
            session_lives()
            runs(2)

    with subtest("switching it off ends them all, and no session"):
        switch("${tree newSocket}", off)
        for name in [f"{unit}.socket", f"{unit}.service", "neomoon-pueue.service"]:
            machine.fail(me + f"systemctl --user is-active {name}")
        machine.fail("pgrep -f 'bin/neomoon'")
        session_lives()

    with subtest("old ones are removed, but none that is needed"):
        # 2 runs, outside the starter; 1 proved good; 3 proved good once and is bad now; 20 was
        # judged and is gone; a root alone is what an add that was cut off leaves
        user(f"systemd-run --user --collect --expand-environment=no --unit=other -- /bin/sh -c 'exec \"$0\" \"$@\"' {generations}/2/bin/neomoon serve /tmp/other")
        machine.wait_until_succeeds("test -S /tmp/other/neomoon.sock")
        machine.succeed(f"""echo '{{"bad":{{"3":{{}},"20":{{}}}},"good":[1,3]}}' > {generations}/verdicts.json""")
        user(f"ln -s ${package} {generations}/roots/0")
        # each another than the newest, which would not be added again
        add = "neomoon-v2-add ${package}"
        user(add)
        user("neomoon-v2-add ${second}")
        user(add)
        user("sh -c 'neomoon-v2-add ${second} & a=$!; neomoon-v2-add ${broken} && wait $a'")
        for n, there in [(0, False), (1, True), (2, True), (3, False), (20, False)] + [(n, True) for n in range(21, 26)]:
            path = f"{generations}/roots/{n}"
            machine.succeed(f"test {"" if there else "! "}-L {path}")
        user("systemctl --user stop other.service")
        user(add)
        for n, there in [(1, True), (2, False), (21, False), (22, True), (26, True)]:
            for path in [f"{generations}/{n}", f"{generations}/roots/{n}"]:
                machine.succeed(f"test {"" if there else "! "}-L {path}")

    with subtest("one that a session mounts is kept until the session is stopped"):
        user("neomoon-v2-add ${held}")
        user(f"{neomoon} start ${dir}/state holds ${holds}")
        for store in ["${second}", "${package}"] * 2 + ["${second}"]:
            user(f"neomoon-v2-add {store}")
        assert "roots/27" in user("nix-store --query --roots ${held}")
        machine.succeed(f"test -L {generations}/27")
        user(f"{neomoon} stop ${dir}/state holds")
        user(add)
        machine.fail(f"test -L {generations}/27")
  '';
}
