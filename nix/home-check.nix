# Neomoon's home-manager module under the real home-manager, without anyone's dotfiles: `nix build
# .#checks.x86_64-linux.home` (about 4 minutes without KVM). A user activates it, goes to an older generation and back, and again.
# Not here: the containers (no podman, so the host service only has to stay up), the editor (neomacs = true
# fetches it), a GPU, a Claude sign-in. The units' own behaviour is ./v2-trial-check.nix and ./board-check.nix.
# `older` is what the machine starts from: dev/batch passes that of the last commit that passed, whose own options these
# settings must fit (one that a commit adds is set and checked for the new generation alone).
pkgs:
{
  module,
  package,
  older ? { inherit module package; },
}:
let
  home = "/home/me";

  generation =
    module: ports:
    (import "${pkgs.home-manager.src}/modules" {
      inherit pkgs;
      configuration = {
        imports = [ module ];
        home = {
          username = "me";
          homeDirectory = home;
          stateVersion = "26.05";
          enableNixpkgsReleaseCheck = false;
        };
        # its manual would be built for nothing
        manual.manpages.enable = false;
        programs.neomoon = {
          enable = true;
          fromStore = true;
          neomacs = false;
          v2Trial.enable = true;
          board = {
            enable = true;
            port = ports.board;
          };
          pages = {
            enable = true;
            port = ports.pages;
          };
        };
      };
    }).activationPackage;

  ports = {
    board = 6421;
    pages = 6422;
  };
  olderPorts = {
    board = 6431;
    pages = 6432;
  };
  current = generation module ports;
  previous = generation older.module olderPorts;
in
pkgs.testers.runNixOSTest {
  name = "neomoon-home";
  nodes.machine = {
    users.users.me = {
      isNormalUser = true;
      uid = 1000;
      linger = true;
    };
    environment.systemPackages = [
      pkgs.curl
      pkgs.jq
      pkgs.socat
    ];
    nix.settings.substituters = pkgs.lib.mkForce [ ];
    virtualisation.memorySize = 2048;
    virtualisation.additionalPaths = [
      current
      previous
      package
      older.package
    ];
  };

  testScript = ''
    me = "runuser -u me -- env HOME=${home} USER=me XDG_RUNTIME_DIR=/run/user/1000 "
    ask = """echo '{"ask":"health"}' | socat -t60 - UNIX-CONNECT:${home}/.local/state/neomoon-v2/state/neomoon.sock"""


    def user(command):
        return machine.succeed(me + command)


    def activate(generation):
        user(f"{generation}/activate")
        machine.wait_until_succeeds(f"test -z \"$({me}systemctl --user list-jobs --no-legend)\"", timeout=300)


    def works(ports, gone, generation="1"):
        board, pages = ports
        machine.wait_until_succeeds(f"""{ask} | jq -e '.ok and .generation == "{generation}"'""", timeout=600)
        machine.wait_until_succeeds(f"curl -sf -m 60 http://127.0.0.1:{board}/api/tasks", timeout=600)
        machine.wait_until_succeeds(f"curl -sf -m 60 http://127.0.0.1:{pages}/in.txt | grep -qx inside", timeout=600)
        machine.succeed(f"curl -sf -m 60 http://127.0.0.1:{pages}/ | grep -q in.txt")
        status = machine.succeed(f"curl -s -m 60 -o /dev/null -w '%{{http_code}}' http://127.0.0.1:{pages}/out.txt")
        assert status == "404", status
        for port in gone:
            machine.fail(f"curl -s -m 5 http://127.0.0.1:{port}/")
        failed = user("systemctl --user list-units --state=failed --plain --no-legend")
        assert failed == "", failed
        for name in ["host", "pueue", "v2-trial", "board", "pages"]:
            unit = f"neomoon-{name}.service"
            state = user(f"systemctl --user show -p ActiveState -p NRestarts --value {unit}").split()
            assert sorted(state) == ["0", "active"], (unit, state)


    # what runs, since when, and what the home links to; each switch restarts the host service, so that it looks again
    def snapshot():
        units = user("systemctl --user show -p Id -p MainPID -p ActiveEnterTimestampMonotonic 'neomoon*'")
        links = user("find ${home}/.config ${home}/.nix-profile ${home}/.local/state/home-manager ${home}/.local/state/nix -type l -printf '%p %l\\n'")
        return set(units.strip().split("\n\n")), set(links.splitlines())


    current = ("${toString ports.board}", "${toString ports.pages}")
    older = ("${toString olderPorts.board}", "${toString olderPorts.pages}")
    # each switch to another version of 2.0 makes it the newest generation
    second, third, fourth = ${
      if older.package.outPath == package.outPath then ''"1", "1", "1"'' else ''"2", "3", "4"''
    }

    machine.wait_for_unit("user@1000.service")
    user("mkdir -p ${home}/claude/design")
    user("sh -c 'echo inside >${home}/claude/design/in.txt; echo outside >${home}/out.txt'")
    user("ln -s ${home}/out.txt ${home}/claude/design/out.txt")

    # the one that is installed may be from before the switch added its version: by hand it changes nothing else
    def activate_previous():
        activate("${previous}")
        user("${home}/.nix-profile/bin/neomoon-v2-add ${older.package}")


    with subtest("a first activation, of what is installed"):
        activate_previous()
        works(older, current)

    with subtest("from there to this one"):
        activate("${current}")
        works(current, older, second)

    with subtest("back to the older one"):
        activate_previous()
        works(older, current, third)

    with subtest("and to this one again"):
        activate("${current}")
        works(current, older, fourth)

    with subtest("the same activation again changes nothing and restarts nothing"):
        before = snapshot()
        activate("${current}")
        works(current, older, fourth)
        for was, now in zip(before, snapshot()):
            assert was == now, f"before: {was - now}\nafter: {now - was}"
  '';
}
