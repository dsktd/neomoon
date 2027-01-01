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
  turn = self.packages.${pkgs.stdenv.hostPlatform.system}.neom-turn;
  # In the state folder, as no sandbox starts with a mount that overlaps it (Spec::check in
  # core/neomoon/src/sandbox.rs): who reaches the socket runs any command as the user
  queue = "${state}/pueue";
  queueConfig = pkgs.writeText "neomoon-pueue.yml" (
    builtins.toJSON {
      client = { };
      daemon.shell_command = [
        "${pkgs.bash}/bin/sh"
        "-c"
        "{{ pueue_command_string }}"
      ];
      shared = {
        pueue_directory = queue;
        runtime_directory = queue;
        use_unix_socket = true;
        unix_socket_path = "${queue}/pueue.socket";
        unix_socket_permissions = 384; # 0600
      };
    }
  );
  pueue = pkgs.writeShellScriptBin "neomoon-pueue" ''exec ${pkgs.pueue}/bin/pueue -c ${queueConfig} "$@"'';
  # Pueue pauses a group with waiting tasks when it starts. Those that ran before are noted, and run again after
  queueBefore = pkgs.writeShellApplication {
    name = "neomoon-pueue-before";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
    ];
    text = ''
      install -d -m 700 ${queue}
      cd ${queue}
      # after a kill or a boot it can name another program by now, and Pueue would not start. systemd runs only one
      rm -f pueue.pid
      # one that is still there is of a start that did not get to its end. From a file it cannot read Pueue starts empty
      if [ -e state.json ] && [ ! -e running ] &&
        jq -r '.groups | to_entries[] | select(.value.status == "Running").key' state.json >running.new; then
        mv running.new running
      fi
    '';
  };
  queueAfter = pkgs.writeShellApplication {
    name = "neomoon-pueue-after";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
      pueue
    ];
    text = ''
      until groups=$(neomoon-pueue group --json 2>/dev/null); do sleep 0.2; done
      has() { jq -e --arg name "$1" 'has($name)' <<<"$groups" >/dev/null; }
      has builds || neomoon-pueue group add builds
      neomoon-pueue parallel --group builds 1
      # paused until something counts the agents; its number and its pause are kept from then on
      has agents || {
        neomoon-pueue group add --parallel 1 agents
        neomoon-pueue pause --wait --group agents
      }
      if [ -e ${queue}/running ]; then
        while read -r name; do neomoon-pueue start --group "$name"; done <${queue}/running
        rm ${queue}/running
      fi
    '';
  };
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
    home.packages = [
      self.packages.${pkgs.stdenv.hostPlatform.system}.neomoon-v2-add
      pueue
      turn
    ];

    # The places of agents and builds. What it runs ends with it
    systemd.user.services.neomoon-pueue = {
      Unit = {
        Description = "Neomoon 2.0: the queue of agents and builds (Pueue)";
        StartLimitIntervalSec = 0;
        X-SwitchMethod = "restart";
      };
      Service = {
        # its state has the environment of who added a task
        UMask = "0077";
        ExecStartPre = "${queueBefore}/bin/neomoon-pueue-before";
        ExecStart = "${pkgs.pueue}/bin/pueued -c ${queueConfig}";
        ExecStartPost = "${queueAfter}/bin/neomoon-pueue-after";
        Restart = "always";
        RestartSec = 5;
      };
      Install.WantedBy = [ "default.target" ];
    };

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
        # a generation starts sessions with systemd-run and gives agents their places in the queue; after a boot the
        # manager's own PATH may lack both
        Environment = [
          "PATH=${
            lib.makeBinPath [
              pkgs.systemd
              pueue
            ]
          }"
        ];
        # the last two are of the containers' start, and after a boot an editor slot waited for that (service.py)
        ExecStartPre = "${pkgs.coreutils}/bin/mkdir -p ${generations} %t/claude-wayland.d %t/homun-bus";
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
          "NEOMOON_TURN_NAME=main" # not the user's own build, which goes first
          "PATH=${
            lib.makeBinPath [
              pkgs.bubblewrap
              pkgs.gitMinimal
              pkgs.nix
              pueue
            ]
          }"
        ];
        # main is read after this, so what lands from here on makes the file again
        ExecStartPre = "${pkgs.coreutils}/bin/rm -f ${wanted}";
        # the limit counts from when its turn comes: a hung test must not keep it, and waiting is no fault
        ExecStart = "${turn}/bin/neom-turn -- ${pkgs.coreutils}/bin/timeout -k 10 30m ${pkgs.python3}/bin/python3 -I ${stager}/v2-stage.py ${cfg.stageFrom}";
      };
    };
  };
}
