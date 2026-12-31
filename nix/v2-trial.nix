# Neomoon 2.0's starter (docs/operating.md), on with Neomoon itself and idle until a role moves: the starter as a user unit that holds the
# socket, and the command that adds a generation. The starter comes with the host's configuration,
# the generations do not. It adds units of its own and touches none of the others.
self:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.programs.neomoon.v2Trial;
  # outside ~/claude: a session that could write here would run its code on the host
  dir = "${config.home.homeDirectory}/.local/state/neomoon-v2";
  state = "${dir}/state";
  generations = "${dir}/generations";
  program = self.packages.${pkgs.stdenv.hostPlatform.system}.neomoon-v2-program;
  name = "neomoon-v2-trial";
  # a landing makes this file, and it starts the build that removes it
  wanted = "${dir}/staging/wanted";
  locks = "${config.home.homeDirectory}/claude/.services/locks";
  stager = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./v2-stage.py
      ./untrusted.py
    ];
  };
in
{
  options.programs.neomoon.v2Trial = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = config.programs.neomoon.enable or false;
      defaultText = lib.literalExpression "programs.neomoon.enable";
      description = "Neomoon 2.0 beside everything of today, which it does not touch: the user units neomoon-v2-trial (socket and service: the starter, which runs the newest good generation of ~/.local/state/neomoon-v2/generations and idles while there is none) and the command neomoon-v2-add, which builds a generation and puts it there. `neom move` needs it.";
    };
    stageFrom = lib.mkOption {
      type = lib.types.nullOr (lib.types.strMatching "/[A-Za-z0-9_./-]+");
      default = null;
      example = "/home/me/claude/.bare/neomoon.git";
      description = "For a host where Neomoon is developed: the bare clone whose main is built and tested at each landing (the user units neomoon-v2-landed and neomoon-v2-stage). What passed waits in ~/.local/state/neomoon-v2/staging and nothing runs it. Needs Nix's build sandbox (`sandbox = true`, `sandbox-fallback = false`).";
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = [ self.packages.${pkgs.stdenv.hostPlatform.system}.neomoon-v2-add ];

    # held by systemd, so that a call made while the starter restarts waits
    systemd.user.sockets.${name} = {
      Unit = {
        Description = "Neomoon 2.0 trial: its socket";
        # a switch restarts it, and the service with it; stopped and started again (home-manager's
        # default) it would take the service down and leave it so
        X-SwitchMethod = "restart";
      };
      Socket = {
        ListenStream = "${state}/neomoon.sock";
        SocketMode = "0600";
        DirectoryMode = "0700";
      };
      Install.WantedBy = [ "sockets.target" ];
    };

    # Sessions are units of their own (systemd-run), so they are in no cgroup that ends with this one
    systemd.user.services.${name} = {
      Unit = {
        Description = "Neomoon 2.0 trial: the starter";
        Requires = [ "${name}.socket" ];
        After = [ "${name}.socket" ];
        # no number of failures ends the retrying
        StartLimitIntervalSec = 0;
        # a switch restarts it in one job: between a stop and a start a call could start the old one
        X-SwitchMethod = "restart";
      };
      Service = {
        # a generation starts sessions with systemd-run; after a boot the manager's own PATH may lack it
        Environment = [ "PATH=${pkgs.systemd}/bin" ];
        ExecStartPre = "${pkgs.coreutils}/bin/mkdir -p ${generations}";
        # the mechanic, once it has moved, hears what became of a generation
        ExecStart = "${program}/bin/neomoon-starter ${generations} ${state} --tell mechanic";
        Restart = "always";
        RestartSec = 5;
        # the starter ends its generation itself (10 s at most); what is left then is killed
        KillMode = "mixed";
        TimeoutStopSec = 30;
      };
      Install.WantedBy = [ "default.target" ];
    };

    # A path unit does not see a file change while its service runs, and a build takes minutes. So the
    # change makes a file, in an instant, and that file starts the build: one made during a build is
    # there when it ends.
    systemd.user.paths = lib.mkIf (cfg.stageFrom != null) {
      neomoon-v2-landed = {
        Unit = {
          Description = "Neomoon 2.0: main moved";
          # what landed while nothing watched
          Wants = [ "neomoon-v2-landed.service" ];
        };
        # git writes main as a file of its own, or among the packed ones
        Path.PathChanged = [
          "${cfg.stageFrom}/refs/heads/main"
          "${cfg.stageFrom}/packed-refs"
        ];
        Install.WantedBy = [ "default.target" ];
      };
      neomoon-v2-stage = {
        Unit.Description = "Neomoon 2.0: a landing waits to be built";
        Path.PathExists = wanted;
        Install.WantedBy = [ "default.target" ];
      };
    };
    systemd.user.services.neomoon-v2-landed = lib.mkIf (cfg.stageFrom != null) {
      Unit = {
        Description = "Neomoon 2.0: ask for a build of main";
        # a service at its start limit takes its path unit down with it
        StartLimitIntervalSec = 0;
      };
      Service = {
        Type = "oneshot";
        # a path unit started 200 times in 2 s stops watching, and sessions can write main that often
        ExecStartPre = "${pkgs.coreutils}/bin/sleep 1";
        ExecStart = "${pkgs.coreutils}/bin/install -D -m 600 /dev/null ${wanted}";
      };
    };
    systemd.user.services.neomoon-v2-stage = lib.mkIf (cfg.stageFrom != null) {
      Unit = {
        Description = "Neomoon 2.0: build and test main, and run nothing of it";
        StartLimitIntervalSec = 0;
        # a switch lets a build end
        X-SwitchMethod = "keep-old";
      };
      Service = {
        Type = "oneshot";
        Nice = 19;
        # git's pack and the evaluation are as large as a landing makes them; the builds are the daemon's
        MemoryMax = "4G";
        MemorySwapMax = 0;
        Environment = [
          "PATH=${
            lib.makeBinPath [
              pkgs.bubblewrap
              pkgs.gitMinimal
              pkgs.nix
            ]
          }"
        ];
        # main is read after this, so what lands from here on makes the file again
        ExecStartPre = [
          "${pkgs.coreutils}/bin/rm -f ${wanted}"
          "${pkgs.coreutils}/bin/mkdir -p ${locks}"
        ];
        # the limit counts from when the lock is had: a hung test must not keep it, and waiting is no fault
        ExecStart = "${pkgs.util-linux}/bin/flock -o ${locks}/build.lock ${pkgs.coreutils}/bin/timeout -k 10 30m ${pkgs.python3}/bin/python3 -I ${stager}/v2-stage.py ${cfg.stageFrom}";
      };
    };
  };
}
