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
  package = self.packages.${pkgs.stdenv.hostPlatform.system}.neomoon-v2;
  name = "neomoon-v2-trial";
in
{
  options.programs.neomoon.v2Trial.enable = lib.mkOption {
    type = lib.types.bool;
    default = config.programs.neomoon.enable or false;
    defaultText = lib.literalExpression "programs.neomoon.enable";
    description = "Neomoon 2.0 beside everything of today, which it does not touch: the user units neomoon-v2-trial (socket and service: the starter, which runs the newest good generation of ~/.local/state/neomoon-v2/generations and idles while there is none) and the command neomoon-v2-add, which builds a generation and puts it there. `neom move` needs it.";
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
        ExecStart = "${package}/bin/neomoon-starter ${generations} ${state} --tell mechanic";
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
