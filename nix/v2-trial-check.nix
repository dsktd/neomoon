# 2.0's trial on a real systemd user manager: `nix build .#checks.x86_64-linux.v2-trial` (needs KVM).
# The units are those of ./v2-trial.nix, evaluated on stubs of the few home-manager options it sets
# and installed where home-manager puts them. home-manager itself, with its activation, is not here.
pkgs:
{ module, package }:
let
  inherit (pkgs) lib;
  home = "/home/me";
  dir = "${home}/.local/state/neomoon-v2";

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
          programs.neomoon.v2Trial.enable = enable;
        }
      ];
    }).config;
  off = eval false;
  on = eval true;

  render = lib.generators.toINI { listsAsDuplicateKeys = true; };
  units = pkgs.linkFarm "neomoon-v2-units" (
    lib.mapAttrsToList (name: unit: {
      name = "${name}.service";
      path = pkgs.writeText "${name}.service" (render unit);
    }) on.systemd.user.services
    ++ lib.mapAttrsToList (name: unit: {
      name = "${name}.socket";
      path = pkgs.writeText "${name}.socket" (render unit);
    }) on.systemd.user.sockets
  );

  # the same program at another store path, and one that can do nothing
  second = pkgs.runCommand "neomoon-v2-second" { } ''
    mkdir -p $out/bin
    ln -s ${package}/bin/neomoon $out/bin/neomoon
  '';
  broken = pkgs.writeShellScriptBin "neomoon" "exit 1";
in
assert off.home.packages == [ ] && off.systemd.user.services == { } && off.systemd.user.sockets == { };
pkgs.testers.runNixOSTest {
  name = "neomoon-v2-trial";
  nodes.machine = {
    users.users.me = {
      isNormalUser = true;
      uid = 1000;
      linger = true;
    };
    environment.systemPackages = on.home.packages ++ [
      pkgs.jq
      pkgs.socat
    ];
    nix.settings.substituters = lib.mkForce [ ];
    virtualisation.additionalPaths = [
      package
      second
      broken
    ];
  };

  testScript = ''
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


    machine.wait_for_unit("user@1000.service")
    user("mkdir -p ${home}/.config/systemd/user")
    user("cp ${units}/neomoon-v2-trial.service ${units}/neomoon-v2-trial.socket ${home}/.config/systemd/user/")
    user("systemctl --user daemon-reload")
    user(f"systemctl --user enable --now {unit}.socket {unit}.service")

    with subtest("a sound generation runs and answers"):
        user("neomoon-v2-add ${package}")
        runs(1)
        assert "roots/1" in user("nix-store --query --roots ${package}")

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

    with subtest("old ones are removed, the running one is kept"):
        # keep 1: only the new one and the one that runs while it is added
        user("env NEOMOON_V2_KEEP=1 neomoon-v2-add ${package}")
        for n, there in [(1, False), (2, True), (3, False), (4, True)]:
            for path in [f"{generations}/{n}", f"{generations}/roots/{n}"]:
                machine.succeed(f"test {"" if there else "! "}-L {path}")
        runs(4)
  '';
}
