# Neomoon 2.0's starter (docs/operating.md), on with Neomoon itself and idle until a role moves: the starter as a user unit that holds the
# socket, and the generation that the switch adds. Older ones stay beside it, as the starter goes back to one that
# proved good. It adds units of its own and touches none of the others.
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
  add = self.packages.${pkgs.stdenv.hostPlatform.system}.neomoon-v2-add;
  program = self.packages.${pkgs.stdenv.hostPlatform.system}.neomoon-v2-program;
  name = "neomoon-v2-trial";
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
in
{
  options.programs.neomoon.v2Trial = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = config.programs.neomoon.enable or false;
      defaultText = lib.literalExpression "programs.neomoon.enable";
      description = "Neomoon 2.0 beside everything of today, which it does not touch: the user units neomoon-v2-trial (socket and service: the starter, which runs the newest good generation of ~/.local/state/neomoon-v2/generations and idles while there is none). A switch adds this configuration's version there, as the newest. `neom move` needs it.";
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = [
      add
      pueue
      turn
    ];

    # Before the units change: a switch that cannot add it stops here, and what runs goes on
    home.activation.neomoonGeneration =
      lib.hm.dag.entryBetween [ "reloadSystemd" ] [ "writeBoundary" ]
        ''
          run ${add}/bin/neomoon-v2-add ${self.packages.${pkgs.stdenv.hostPlatform.system}.neomoon-v2}
        '';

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
  };
}
