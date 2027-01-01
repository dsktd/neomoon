# The board's units (./board.nix) on a real systemd user manager, and the walls around the page: `nix build
# .#checks.x86_64-linux.board` (wants KVM). Evaluated on stubs of the home-manager options that they set.
pkgs:
{ module, board }:
let
  inherit (pkgs) lib;
  home = "/home/me";
  any = lib.mkOption {
    type = lib.types.attrsOf lib.types.anything;
    default = { };
  };
  units =
    (lib.evalModules {
      modules = [
        module
        {
          options = {
            home.homeDirectory = lib.mkOption { type = lib.types.str; };
            programs.neomoon.enable = lib.mkOption { type = lib.types.bool; };
            programs.neomoon.hostServices = any;
            systemd.user.services = any;
            systemd.user.sockets = any;
          };
          config = {
            _module.args.pkgs = pkgs;
            home.homeDirectory = home;
            programs.neomoon.enable = true;
            programs.neomoon.board.enable = true;
          };
        }
      ];
    }).config.systemd.user;
  file = pkgs.writeText "unit" (
    lib.generators.toINI { listsAsDuplicateKeys = true; } units.services.neomoon-board
  );
  socket = pkgs.writeText "unit" (
    lib.generators.toINI { listsAsDuplicateKeys = true; } units.sockets.neomoon-board
  );
in
pkgs.testers.runNixOSTest {
  name = "neomoon-board";
  nodes.machine = {
    users.users.me = {
      isNormalUser = true;
      uid = 1000;
      linger = true;
    };
    environment.systemPackages = [
      board
      pkgs.curl
      pkgs.jq
    ];
  };

  testScript = ''
    import json

    me = "runuser -u me -- env HOME=${home} XDG_RUNTIME_DIR=/run/user/1000 BACKLOG_CWD=${home}/claude/context "
    folder = "${home}/claude/context/backlog"
    page = "http://127.0.0.1:6421"
    # as the iroh node brings a paired device's browser, with what that sends
    device = "--unix-socket ${home}/claude/.services/proxy/fwd/all/board.sock"
    site = "http://board.localhost:18444"


    def user(command):
        return machine.succeed(me + command)


    def status(*options):
        return machine.succeed(f"curl -s -m 60 -o /dev/null -w '%{{http_code}}' {' '.join(options)}")


    machine.wait_for_unit("user@1000.service")
    user("mkdir -p ${home}/.config/systemd/user ${home}/private")
    user("cp ${file} ${home}/.config/systemd/user/neomoon-board.service")
    user("cp ${socket} ${home}/.config/systemd/user/neomoon-board.socket")
    user("systemctl --user set-environment A_SECRET=of-the-session")
    user("systemctl --user daemon-reload")
    user("systemctl --user start neomoon-board.socket")

    with subtest("the first visit makes the folder and starts the page, on the loopback alone"):
        machine.fail(f"test -e {folder}")
        machine.wait_until_succeeds(f"curl -sf -m 60 {page}/api/tasks", timeout=180)
        machine.succeed(f"grep -q 'Needs you' {folder}/config.yml")
        machine.succeed("test $(stat -c %U ${home}/claude/context/backlog/config.yml) = me")
        assert "127.0.0.1:6421 " in machine.succeed("ss -Hltn 'sport = 6421'")
        assert len(machine.succeed("ss -Hltn 'sport = 6421'").splitlines()) == 1

    with subtest("no other site can frame it, read it or write to it"):
        for path in ("/", "/board"):
            assert "frame-ancestors 'none'" in machine.succeed(f"curl -si {page}{path}"), path
        for header in ("Host: evil.example:6421", "Origin: http://evil.example", "Origin: null", "Origin: http://127.0.0.1:8000"):
            assert status(f"-H '{header}'", f"{page}/api/tasks") == "403", header
        assert status(f"-H 'Origin: {page}'", f"{page}/api/tasks") == "200"

    with subtest("a paired device reaches it by the socket, under its own name there and no other"):
        assert machine.succeed("stat -c '%U %a' ${home}/claude/.services/proxy/fwd/all/board.sock").split() == ["me", "600"]
        machine.fail(f"runuser -u nobody -- curl -s -m 5 {device} {site}/api/tasks")
        for path in ("/board/", "/api/tasks"):
            assert status(device, f"-H 'Origin: {site}'", f"{site}{path}") == "200", path
        for name in ("evil.example:18444", "graphs.localhost:18444", "x.board.localhost:18444"):
            assert status(device, f"http://{name}/api/tasks") == "403", name
        for origin in ("http://evil.example", "null", "http://board.localhost:8000", "http://graphs.localhost:18444", page):
            assert status(device, f"-H 'Origin: {origin}'", f"{site}/api/tasks") == "403", origin

        upgrade = "--http1.1 -H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: AAAAAAAAAAAAAAAAAAAAAA=='"
        for origin, answer in ((site, "101"), ("http://evil.example", "403")):
            got = machine.execute(f"curl -s -m 5 -o /dev/null -w '%{{http_code}}' {device} {upgrade} -H 'Origin: {origin}' {site}/")[1]
            assert got == answer, (origin, got)

    with subtest("a card made by the command is on the page, and the command it names is not run"):
        user("backlog task create one -s Ideas")
        assert '"one"' in machine.succeed(f"curl -sf {page}/api/tasks")
        card = f"{folder}/tasks/'task-1 - one.md'"
        machine.succeed(f"sed -i 's|^status: Ideas|&\\nonStatusChange: echo > {folder}/ran|' {card}")
        machine.succeed(f"grep -q onStatusChange {card}")
        move = json.dumps({"taskId": "TASK-1", "targetStatus": "Ready", "orderedTaskIds": ["TASK-1"]})
        assert status("-H 'Content-Type: application/json'", f"-d '{move}'", f"{page}/api/tasks/reorder") == "200"
        assert '"Ready"' in machine.succeed(f"curl -sf {device} {site}/api/tasks")
        move = move.replace("Ready", "Needs you")
        assert status(device, f"-H 'Origin: {site}'", "-H 'Content-Type: application/json'", f"-d '{move}'", f"{site}/api/tasks/reorder") == "200"
        machine.succeed(f"grep -q '^status: Needs you' {card}")
        user("backlog task edit 1 -s Running")
        machine.succeed(f"grep -q '^status: Running' {card}")
        machine.fail(f"test -e {folder}/ran")

    main = machine.succeed("pgrep -x bun").strip()
    with subtest("it sees its folder and the store, no network and nothing of the session's environment"):
        assert machine.succeed(f"ls -A /proc/{main}/root${home} /proc/{main}/root${home}/claude/context").split() == [
            f"/proc/{main}/root${home}:", "claude", f"/proc/{main}/root${home}/claude/context:", "backlog"
        ]
        assert set(machine.succeed(f"ls -A /proc/{main}/root").split()) <= {"dev", "home", "nix", "proc", "tmp"}
        machine.succeed(f"touch /proc/{main}/root{folder}/here && rm {folder}/here")
        for place in ("/x", "${home}/x", "${home}/claude/context/x", "/nix/store/x"):
            machine.fail(f"touch /proc/{main}/root{place}")
        assert machine.succeed(f"nsenter -t {main} -n ls /sys/class/net; nsenter -t {main} -n ip -br link").split()[-4] == "lo"
        machine.succeed("ping -c1 -W5 $(hostname -I | cut -d' ' -f1)")
        machine.fail(f"nsenter -t {main} -n ping -c1 -W5 $(hostname -I | cut -d' ' -f1)")
        processes = machine.succeed(f"cat /sys/fs/cgroup$(cut -d: -f3 /proc/{main}/cgroup)/cgroup.procs").split()
        assert main in processes, processes
        for process in processes:
            machine.fail(f"grep -aq A_SECRET /proc/{process}/environ")

    with subtest("a part that ends takes the service with it, and both come back"):
        machine.succeed("pkill -KILL bun")
        machine.wait_until_succeeds(f"curl -sf -m 60 {page}/api/tasks", timeout=180)
        user("systemctl --user stop neomoon-board.service")
        assert status(device, f"{site}/api/tasks") == "200"

    with subtest("a link in place of the folder is refused"):
        user("systemctl --user stop neomoon-board.service")
        user(f"mv {folder} {folder}.away")
        user(f"ln -s ${home}/private {folder}")
        machine.execute(f"curl -s -m 5 {page}/api/tasks")
        machine.wait_until_succeeds("journalctl _UID=1000 | grep 'is no folder but leads to /home/me/private'", timeout=60)
        assert user("ls -A ${home}/private") == ""
        user(f"rm {folder}")
        user(f"mv {folder}.away {folder}")

    with subtest("two projects are on one page, each in a folder of its own, and no other folder is a project"):
        context = "${home}/claude/context"
        for name, prefix in (("neomoon", "task"), ("wow", "wow")):
            user(f"mkdir -p {context}/{name}/backlog")
            user(f"sed 's/^task_prefix:.*/task_prefix: {prefix}/; s/^project_name:.*/project_name: {name}/; w {context}/{name}/backlog/config.yml' {folder}/config.yml")
        user("backlog workspace add neomoon wow")
        user("backlog --project wow task create two -s Ideas")
        user("systemctl --user restart neomoon-board.service")
        listed = f"curl -sf -m 60 {page}/api/workspace"
        machine.wait_until_succeeds(f"{listed} | grep -q wow", timeout=180)
        machine.succeed(f"curl -sf '{page}/projects/wow/api/tasks' | grep -q WOW-1")
        main = machine.succeed("pgrep -x bun").strip()
        assert machine.succeed(f"ls -A /proc/{main}/root{context}").split() == ["backlog", "neomoon", "wow"]

        user("systemctl --user stop neomoon-board.service")
        user(f"mv {context}/wow {context}/wow.away")
        user("mkdir -p ${home}/private/backlog")
        user(f"ln -s ${home}/private {context}/wow")
        machine.execute(f"curl -s -m 5 {page}/api/workspace")
        machine.wait_until_succeeds("journalctl _UID=1000 | grep 'wow/backlog is no folder but leads to /home/me/private/backlog'", timeout=60)
        user("systemctl --user stop neomoon-board.service")
        user(f"sed -i 's|./wow|../../private|' {folder}/config.yml")
        machine.execute(f"curl -s -m 5 {page}/api/workspace")
        machine.wait_until_succeeds("journalctl _UID=1000 | grep 'the project ../../private is no folder beside'", timeout=60)
  '';
}
