# The pages (docs/operating.md, "The pages"): ~/claude/design as a site, read only, for this machine and every paired device.
# systemd holds its port and its socket as it does the board's (./board.nix), and the first visit starts Caddy on them.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.programs.neomoon.pages;
  claude = "${config.home.homeDirectory}/claude";
  folder = "${claude}/design";
  name = "neomoon-pages";
  site = ../container/pages;
  # Of the host it has the store and that folder, and no network: a link that leads out of the folder leads nowhere
  serve = pkgs.writeShellScript name ''
    ${pkgs.coreutils}/bin/mkdir -p ${folder}
    [ "$(${pkgs.coreutils}/bin/realpath ${folder})" = "$(${pkgs.coreutils}/bin/realpath ${claude})/design" ] || {
      echo "${folder} is no folder but a link: put the folder itself there" >&2
      exit 1
    }
    exec ${pkgs.bubblewrap}/bin/bwrap --unshare-all --unshare-user --disable-userns --die-with-parent --new-session \
      --clearenv --setenv HOME /tmp --setenv FOLDER ${folder} --setenv PAGES ${site} \
      --ro-bind /nix/store /nix/store --proc /proc --dev /dev --tmpfs /tmp \
      --ro-bind ${folder} ${folder} --remount-ro / \
      ${pkgs.caddy}/bin/caddy run --config ${site}/Caddyfile --adapter caddyfile
  '';
in
{
  options.programs.neomoon.pages = {
    enable = lib.mkEnableOption "the pages, the designs and documents of ~/claude/design as a site at http://127.0.0.1:<port> and on every paired device. It has no sign-in and changes nothing";
    port = lib.mkOption {
      type = lib.types.port;
      default = 6422;
      description = "Its port on 127.0.0.1, for the browser and, as the host service `pages`, for the roles.";
    };
  };

  config = lib.mkIf (config.programs.neomoon.enable && cfg.enable) {
    programs.neomoon.hostServices.pages = {
      unit = "${name}.service";
      inherit (cfg) port;
    };

    systemd.user.sockets.${name} = {
      Unit = {
        Description = "Neomoon: the pages' port, and their socket for paired devices";
        X-SwitchMethod = "stop-start";
      };
      Socket = {
        ListenStream = [
          "127.0.0.1:${toString cfg.port}"
          "${claude}/.services/proxy/fwd/all/pages.sock"
        ];
        SocketMode = "0600";
        DirectoryMode = "0700";
        RemoveOnStop = true;
      };
      Install.WantedBy = [ "sockets.target" ];
    };

    systemd.user.services.${name} = {
      Unit = {
        Description = "Neomoon: the pages (designs and documents)";
        Requires = [ "${name}.socket" ];
        After = [ "${name}.socket" ];
        X-SwitchMethod = "restart";
      };
      Service = {
        ExecStart = "${pkgs.coreutils}/bin/env -i ${serve}";
        Restart = "on-failure";
        RestartSec = 2;
        NoNewPrivileges = true;
        UMask = "0077";
        MemoryMax = "256M";
        TasksMax = 64;
      };
    };
  };
}
