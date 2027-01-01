# The board (docs/operating.md, "The board"): Backlog.md over ~/claude/context/backlog, as a page on this host's loopback.
# It has no sign-in, so the page is for this machine alone, and for every paired device, which the iroh node
# brings to the Unix socket (docs/iroh-tunnel.md, "Service forwards"). systemd holds the port and that socket, and the first
# visit starts the service, which has a loopback of its own and no other network.
self:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.programs.neomoon.board;
  context = "${config.home.homeDirectory}/claude/context";
  folder = "${context}/backlog";
  port = toString cfg.port;
  board = self.packages.${pkgs.stdenv.hostPlatform.system}.board;
  name = "neomoon-board";
  inside = pkgs.writeShellScript "neomoon-board" ''
    set -eu
    # Every role can write in the folder above, and a link there would show the page any folder of the home: what counts is
    # what is mounted here by now
    declare -A mounted
    while read -r _ _ _ from at _; do mounted[$at]=$from; done </proc/self/mountinfo
    for folder; do
      case ''${mounted[$folder]-} in
      */context/"''${folder#${context}/}") ;;
      *)
        echo "$folder is no folder but leads to ''${mounted[$folder]-nothing}: put the folder itself there" >&2
        exit 1
        ;;
      esac
    done
    [ -e ${folder}/config.yml ] || echo "$(<${../container/board.yml})" >${folder}/config.yml

    ${board}/bin/backlog browser --no-open --non-interactive --host 127.0.0.1 --port ${port} 3<&- 4<&- &
    # an answer, as it opens the port for a moment before, to see whether that is free
    answers() (
      exec 4<>/dev/tcp/127.0.0.1/${port}
      printf 'GET /api/version HTTP/1.0\r\nHost: 127.0.0.1\r\n\r\n' >&4
      read -r -t 5 line <&4 && [[ $line == *" 200 "* ]]
    )
    until answers 2>/dev/null; do
      kill -0 $! # it ended: so does this
      ${pkgs.coreutils}/bin/sleep 0.1
    done
    # from the two sockets that systemd holds outside to the page in here
    (LISTEN_FDS=2 LISTEN_PID=$BASHPID exec ${pkgs.systemd}/lib/systemd/systemd-socket-proxyd 127.0.0.1:${port}) &
    wait -n || true
    exit 1
  '';
  # Not systemd's own walls: for a user's unit it goes on without the one around the network where it cannot make it
  serve = pkgs.writeShellScript "neomoon-board-walls" ''
    set -euf
    ${pkgs.coreutils}/bin/mkdir -p ${folder}
    # The projects, as Backlog.md writes them into the board's settings: each a folder beside it, with a board of its own.
    # Every role can write there too, so nothing else is taken
    folders=(${folder})
    if [ -f ${folder}/config.yml ]; then
      while read -r key names || [ "$key" ]; do
        [ "$key" = projects: ] || continue
        for name in ''${names//[][\"\',]/ }; do
          if [[ ! $name =~ ^\./[A-Za-z0-9_-]+$ ]]; then
            echo "${folder}/config.yml: the project $name is no folder beside the board's" >&2
            exit 1
          fi
          folders+=("${context}/''${name#./}/backlog")
        done
      done <${folder}/config.yml
    fi
    binds=()
    for folder in "''${folders[@]}"; do binds+=(--bind "$folder" "$folder"); done
    exec ${pkgs.bubblewrap}/bin/bwrap --unshare-all --unshare-user --disable-userns --die-with-parent --new-session \
      --clearenv --setenv HOME /tmp --setenv BACKLOG_CWD ${context} \
      --ro-bind /nix/store /nix/store --proc /proc --dev /dev --tmpfs /tmp \
      "''${binds[@]}" --remount-ro / --chdir ${context} ${inside} "''${folders[@]}"
  '';
in
{
  options.programs.neomoon.board = {
    enable = lib.mkEnableOption "the board, a page with a card for each piece of work (Backlog.md over ~/claude/context/backlog), at http://127.0.0.1:<port>. It is a copy of the tracker until `neom-board-fill --switch` makes it the tracker. It has no sign-in: every program on this host can read and change the cards";
    port = lib.mkOption {
      type = lib.types.port;
      default = 6421;
      description = "Its port on 127.0.0.1, for the browser and, as the host service `board`, for the roles. Backlog.md's own default, 6420, is left to one that you run yourself.";
    };
  };

  config = lib.mkIf (config.programs.neomoon.enable && cfg.enable) {
    programs.neomoon.hostServices.board = {
      unit = "${name}.service";
      inherit (cfg) port;
    };

    systemd.user.sockets.${name} = {
      Unit = {
        Description = "Neomoon: the board's port, and its socket for paired devices";
        # stopped before systemd reads the new unit: one that names another socket would leave this one's file there
        X-SwitchMethod = "stop-start";
      };
      Socket = {
        ListenStream = [
          "127.0.0.1:${port}"
          "${config.home.homeDirectory}/claude/.services/proxy/fwd/all/board.sock"
        ];
        SocketMode = "0600";
        DirectoryMode = "0700";
        RemoveOnStop = true;
      };
      Install.WantedBy = [ "sockets.target" ];
    };

    systemd.user.services.${name} = {
      Unit = {
        Description = "Neomoon: the board (Backlog.md)";
        Requires = [ "${name}.socket" ];
        After = [ "${name}.socket" ];
        X-SwitchMethod = "restart";
      };
      Service = {
        ExecStart = "${pkgs.coreutils}/bin/env -i ${serve}";
        Restart = "on-failure";
        RestartSec = 2;

        NoNewPrivileges = true;
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_UNIX"
          "AF_NETLINK"
        ];
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        LockPersonality = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = [ "@system-service @mount" ];
        UMask = "0022";
        MemoryMax = "1G";
        TasksMax = 128;
      };
    };
  };
}
