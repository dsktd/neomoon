# The home-manager module of Neomoon: `inputs.neomoon.homeManagerModules.default`. Everything specific
# to a host is an option of programs.neomoon; the defaults name no one.
self:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.programs.neomoon;
  units = import ./units.nix;
  screen = import ./screen.nix { inherit lib; };
  home = config.home.homeDirectory;

  # The wrapper reads this one file for everything specific to the machine
  # (lib/hostcfg.nu in the wrapper); unset options are left out.
  hostConfig =
    lib.filterAttrs (_: v: v != null && v != [ ] && v != false) {
      inherit (cfg)
        user
        settop
        cpuset
        memory
        gpu
        kvm
        roles
        ;
      wayland_unfiltered = cfg.waylandUnfiltered;
      inherit (cfg) allow;
      report = if cfg.reportRepo == null then null else { repo = cfg.reportRepo; };
      neomoon = lib.mapNullable (c: if c == { } then null else c) (
        lib.filterAttrs (_: v: v != null) {
          inherit (cfg) config neomacs;
          avatar = cfg.userAvatar;
          # Only the path: the host never builds it for this, the editor container fetches it
          neomacs_store = lib.mapNullable (p: builtins.unsafeDiscardStringContext "${p}") cfg.neomacsPackage;
          neomacs_cache = lib.mapNullable (c: {
            inherit (c) url;
            key = c.publicKey;
          }) cfg.neomacsCache;
        }
      );
      host_services =
        if cfg.hostServices == { } then
          null
        else
          lib.mapAttrs (_: lib.filterAttrs (_: v: v != null)) cfg.hostServices;
      role_services = if cfg.roleServices == [ ] then null else cfg.roleServices;
      # a host service's port is a relay from the host (lib/ports.nu), declared like the others
      ports = map (p: lib.filterAttrs (_: v: v != null) p) (
        cfg.ports
        ++ map (s: {
          host = s.port;
          container = s.port;
          from = "host";
        }) (lib.filter (s: s.port != null) (lib.attrValues cfg.hostServices))
      );
      # what the host service looks for games with (lib/games.nu)
      games =
        if !cfg.games.enable then
          null
        else
          {
            inherit (cfg.games) allow deny;
            node = "${pkgs.nodejs}/bin/node";
            arrpc = "${pkgs.arrpc}/lib/node_modules/arrpc/src";
          };
      inherit (cfg) mounts;
      edge = if cfg.edgeDomain == null then null else { domain = cfg.edgeDomain; };
      # remote.gateway and remote.iroh: the containers' starts enable those services (run.nu, remote-env);
      # left out while off, so a host that enabled them by hand keeps its markers
      remote =
        let
          r = lib.filterAttrs (_: v: v != null) {
            gateway = if cfg.remote.gateway.enable then true else null;
            iroh = if cfg.remote.iroh.enable then true else null;
            iroh_port = cfg.remote.iroh.port;
            apk =
              if apk.enable then
                {
                  app_id = apk.appId;
                  app_name = apk.appName;
                }
              else
                null;
          };
        in
        if r == { } then null else r;
    }
    // lib.optionalAttrs (!cfg.manager) { manager = false; };

  # The hosts whose Nix store is read here, each at a port of 127.0.0.1 (docs/host-packages.md)
  nixFrom = import ./shops.nix {
    inherit lib;
    inherit (pkgs) nix;
  } cfg.hosts;
  shops = nixFrom.ports;

  mountType = lib.types.submodule {
    options = {
      path = lib.mkOption {
        type = lib.types.str;
        description = "Host path, mounted at the same path in the container.";
      };
      mode = lib.mkOption {
        type = lib.types.enum [
          "ro"
          "rw"
        ];
        default = "ro";
      };
    };
  };

  # What the host service runs with; podman and systemd come from the host. The setuid wrappers go before
  # the system's profile: it has a plain newuidmap, with which podman's first call after a boot fails.
  toolPath = lib.concatStringsSep ":" (
    map (p: "${p}/bin") (
      with pkgs;
      [
        nushell
        just
        git
        chafa
        imagemagick
        xdg-dbus-proxy
        iproute2
        python3
      ]
    )
    ++ [
      "${home}/.local/bin"
      "${home}/.nix-profile/bin"
      "/run/wrappers/bin"
      "/run/current-system/sw/bin"
      "/usr/local/bin"
      "/usr/bin"
      "/bin"
    ]
  );

  # neomoon-sign and neomoon-askd, the host half of an allow
  allowPkg = self.packages.${pkgs.stdenv.hostPlatform.system}.neomoon-sign;

  # fromStore: `neom` and the host service run the flake's package from the store (docs/updates.md)
  store = cfg.fromStore;
  url = cfg.url;
  rev = self.rev or self.dirtyRev or "unknown";

  # Before each start of the host service: clone on a first switch, and bring a clone from
  # before the service existed to the pin once (bootstrap.sh)
  bootstrap = pkgs.writeShellScript "neomoon-bootstrap" (builtins.readFile ./bootstrap.sh);

  defaultDir = "${home}/.local/share/neomoon";
  resolveDir = "d=${cfg.dir}\n";
  hostPre = pkgs.writeShellScript "neomoon-host-pre" "${resolveDir}exec ${bootstrap} \"$d\" ${rev} ${url}\n";
  hostRun =
    if store then
      "${cfg.package}/bin/neom host run"
    else
      pkgs.writeShellScript "neomoon-host-run" "${resolveDir}exec \"$d/run.nu\" host run\n";
  # ~/.local/bin/neom: a link to run.nu, or for the default directory a script that finds it
  launcher =
    if cfg.dir == defaultDir then
      { source = pkgs.writeShellScript "neom" "${resolveDir}exec \"$d/run.nu\" \"$@\"\n"; }
    else
      { source = config.lib.file.mkOutOfStoreSymlink "${cfg.dir}/run.nu"; };

  # The phone APK (remote.apk): the user unit neomoon-apk runs container/android/build.sh in the
  # flake's dev shell `android`, from the flake's own source in the store (fromStore or not: a clone
  # follows the same pin). It builds into a host-only directory and publishes the result into the
  # gateway's apk/ directory (apk-publish.py), which serves it to paired phones: every container
  # can write under ~/claude, so the unit never opens a path there for writing itself.
  apk = cfg.remote.apk;
  # with its context: the script keeps the source alive (a GC root through the generation)
  apkSrc = self.outPath;
  apkRoot = "${home}/claude";
  apkPub = ".services/neomoon-gateway/apk";
  # host-only: the build's output and logs, the stamps and the version codes (no container sees them)
  apkCache = "${home}/.cache/neomoon-apk";
  apkState = "${home}/.local/state/neomoon/apk";
  apkKeystore =
    if apk.keystoreFile != null then apk.keystoreFile else "${apkState}/${apk.appId}.keystore";
  # What the APK is made of, the paths build.sh reads (and the version code its git fallback looks
  # at): a launcher commit that touches none of them starts no build
  apkFiles = builtins.path {
    name = "neomoon-apk-inputs";
    path = self.outPath;
    filter =
      path: type:
      let
        rel = lib.removePrefix "${toString self.outPath}/" (toString path);
      in
      lib.any
        (p: rel == p || lib.hasPrefix "${p}/" rel || (type == "directory" && lib.hasPrefix "${rel}/" p))
        [
          "flake.nix"
          "flake.lock"
          "container/android"
          "container/emacs-next/remote/nm-boot.el"
          "container/services/neomoon-iroh"
          "container/emacs/fonts"
        ];
  };
  # The stamp a good build leaves in apkState; activation starts the unit only when it differs
  apkStamp = builtins.hashString "sha256" (
    builtins.toJSON {
      files = builtins.unsafeDiscardStringContext "${apkFiles}";
      inherit (apk) appId appName;
      keystore = apkKeystore;
    }
  );
  # The commit's minute, as build.sh takes it from git in a clone (the store copy has no history)
  apkCommitMinute = if (self.lastModified or 0) > 0 then toString (self.lastModified / 60) else "0";
  apkPublish = "${pkgs.python3}/bin/python3 -I ${./apk-publish.py} ${lib.escapeShellArg apkRoot} ${apkPub}";
  apkBuild = pkgs.writeShellScript "neomoon-apk-build" ''
    set -u
    state=${lib.escapeShellArg apkState}
    cache=${lib.escapeShellArg apkCache}
    out=$cache/out
    (umask 077 && mkdir -p "$state" "$out" "$cache/tmp")
    chmod 700 "$state" "$out"
    # the whole run in one host-only file, published into apk/ for the containers (pub, below)
    exec >"$out/build.log" 2>&1
    # quoted once here: appName may hold $, ` or ' (only " & < > | \ and newlines are refused)
    export APP_ID=${lib.escapeShellArg apk.appId} APP_NAME=${lib.escapeShellArg apk.appName}
    # The version code: the commit's minute, but always above this app id's last good build, so a
    # rebuild at the same commit (a new appName or keystore, a retry) is still offered to phones
    last=$(cat "$state/$APP_ID.version-code" 2>/dev/null) || last=0
    case $last in "" | *[!0-9]*) last=0 ;; esac
    code=${apkCommitMinute}
    [ "$code" -gt "$last" ] || code=$((last + 1))
    echo "neomoon-apk: building $APP_ID ($APP_NAME) version $code from ${apkSrc}, $(date -Is)"
    # the keystore's directory is the user's alone; build.sh makes the key 0600
    ks=${lib.escapeShellArg apkKeystore}
    (umask 077 && mkdir -p "$(dirname "$ks")")
    # the Emacs tree is copied and built under TMPDIR: on disk, not a tmpfs /tmp
    export TMPDIR=$cache/tmp
    export NEOMOON_KEYSTORE="$ks" NEOMOON_APK_OUT="$out" VERSION_CODE="$code"
    rm -f "$state/built-from" "$out/neomoon.apk" "$out/neomoon.apk.version" "$out/neomoon.apk.app-id"
    echo ${apkStamp} >"$state/building"
    pub() { ${apkPublish} "$@" || echo "neomoon-apk: could not publish into ~/claude/${apkPub}"; }
    # --profile: the dev shell (SDK, NDK, the iroh client) is a GC root, not fetched again after a collection
    nix --extra-experimental-features 'nix-command flakes' develop --no-write-lock-file \
      --profile "$cache/dev-shell" \
      ${lib.escapeShellArg "path:${apkSrc}#android"} -c bash ${apkSrc}/container/android/build.sh &
    pid=$!
    # A stop ends the loop at once: the build may outlive the signal, and another minute's sleep
    # would hold up the shutdown
    stop=
    trap 'stop=1; kill $pid 2>/dev/null' TERM INT
    # progress for the containers: the log, published once a minute while the build runs
    while [ -z "$stop" ] && kill -0 "$pid" 2>/dev/null; do
      pub "$out/build.log"
      sleep 60 &
      wait $!
    done
    wait "$pid"
    rc=$?
    if [ "$rc" = 0 ] && [ -s "$out/neomoon.apk" ]; then
      # the APK first, the version code last: a manifest read in between offers nothing new
      if ${apkPublish} "$out/neomoon.apk" "$out/neomoon.apk.app-id" "$out/neomoon.apk.version"; then
        echo "$code" >"$state/$APP_ID.version-code"
        echo ${apkStamp} >"$state/built-from"
        rm -f "$state/building"
        echo "neomoon-apk: done, $(date -Is)"
      else
        echo "neomoon-apk: built, but publishing into ~/claude/${apkPub} was refused, $(date -Is)"
        rc=1
      fi
    else
      [ "$rc" = 0 ] && rc=1
      echo "neomoon-apk: failed (exit $rc), $(date -Is); the logs beside this one say why"
    fi
    pub "$out/build.log" "$out/configure.log" "$out/make.log"
    exit "$rc"
  '';

  portType = lib.types.submodule {
    options = {
      host = lib.mkOption {
        type = lib.types.port;
        description = "Port on the host.";
      };
      container = lib.mkOption {
        type = lib.types.port;
        description = "Port in the container.";
      };
      proto = lib.mkOption {
        type = lib.types.enum [
          "tcp"
          "udp"
        ];
        default = "tcp";
      };
      from = lib.mkOption {
        type = lib.types.enum [
          "container"
          "host"
        ];
        default = "container";
        description = "container: the host port reaches the container's; host: the container reaches the host's.";
      };
      scope = lib.mkOption {
        type = lib.types.enum [
          "host"
          "lan"
        ];
        default = "host";
        description = "host: listen on 127.0.0.1; lan: on every IPv4 interface (put something that authenticates in front).";
      };
    };
  };
in
{
  imports = [
    (import ./auto-follow.nix self)
    (import ./v2-trial.nix self)
    (import ./board.nix self)
    ./pages.nix
    ./compat.nix
    (lib.mkRemovedOptionModule [
      "programs"
      "neomoon"
      "slots"
    ] "Declare a slot as programs.neomoon.screen.slots.<name>.")
    (lib.mkRemovedOptionModule
      [
        "programs"
        "neomoon"
        "localModel"
      ]
      "The local model support is gone. Run a model server as a host service: programs.neomoon.hostServices.<name> = { unit; port; }."
    )
    (lib.mkRemovedOptionModule [
      "programs"
      "neomoon"
      "editorNext"
    ] "Declare a slot's roles in programs.neomoon.screen.slots.<name>.roles.")
  ];

  options.programs.neomoon = {
    url = lib.mkOption {
      type = lib.types.str;
      default = "https://github.com/dsktd/neomoon.git";
      description = "Where the host service clones the launcher from, and the pin's source.";
    };
    fromStore = lib.mkEnableOption "running Neomoon from the Nix store: `neom` (and `neomoon`) is `package` on PATH, and the host service runs it, with no clone, pin or auto-follow. A switch is the update: the service restarts, sees the package's rev (NEOMOON_REV) differ from the image record's, and builds and rolls the image from the store source. Off keeps the clone at `dir`";
    package = lib.mkOption {
      type = lib.types.package;
      default = self.packages.${pkgs.stdenv.hostPlatform.system}.default;
      defaultText = lib.literalExpression "the flake's packages.default";
      description = "The launcher that `fromStore` installs and the host service runs.";
    };
    enable = lib.mkEnableOption "the host side of the Neomoon launcher (the launcher): `neom` on PATH, its config file and its host service";

    dir = lib.mkOption {
      type = lib.types.str;
      default = defaultDir;
      defaultText = lib.literalExpression ''"''${home}/.local/share/neomoon"'';
      example = "${home}/claude/_tools/neomoon";
      description = "Directory the launcher runs from: a git clone the host service makes when it is missing. The service checks it out at the commit the flake lock pins (input `neomoon`) while it has no local changes or commits, then builds the image for that commit and recreates the containers, all in the background (`neom host show` says how far it is). Or point at a checkout to run live: its own commits are left alone.";
    };
    user = lib.mkOption {
      type = lib.types.str;
      default = config.home.username;
      description = "The host user the containers act for.";
    };
    userAvatar = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "🙂";
      description = "The avatar in the header of the user's own messages in Neomoon: an emoji, or the path of an image. Null shows the icon of the device each message was sent from.";
    };
    settop = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "user@host the screensaver's settop poll connects to; null disables the poll.";
    };
    reportRepo = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "owner/inbox";
      description = "Private repository (owner/name) `neom-report` files bug reports into; null leaves reporting off.";
    };
    edgeDomain = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "example.net";
      description = "The public domain of the edge service (host config key `edge.domain`): it serves file.share.<domain>, page.share.<domain> and test.<domain> through the relay box. Null turns the edge off: its commands refuse and the manager's guide does not mention it.";
    };
    cpuset = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "12-15,28-31";
      description = "CPUs the Manager's container is pinned to; null keeps the launcher's default.";
    };
    memory = lib.mkOption {
      type = lib.types.nullOr (lib.types.strMatching "none|[1-9][0-9]*g");
      default = null;
      example = "12g";
      description = "The most memory each role's container may take, the editors' excepted; null is 60 % of the machine's, \"none\" no limit.";
    };
    gpu = lib.mkEnableOption "/dev/dri inside the Manager's container";
    kvm = lib.mkEnableOption "/dev/kvm inside the Manager's container (accelerated emulators)";
    waylandUnfiltered = lib.mkEnableOption "the compositor's own Wayland socket in the containers, for a compositor without wp_security_context_v1 (a container can then make input and read the screen)";
    manager = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Whether the manager's container runs its Claude session. false: it runs only its services, and the mechanic, which then always runs, gets what is sent to the manager; the session goes on where it ended when this is true again (docs/operating.md, \"A host without the manager's session\").";
    };
    roles = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "mechanic" ];
      description = "Side roles whose containers always start with the Manager's.";
    };
    roleSettings = lib.mkOption {
      type = lib.types.attrsOf (lib.types.attrsOf lib.types.anything);
      default = { };
      example = lib.literalExpression ''
        {
          manager = { name = "Ada"; pronouns = "she/her"; emoji = "🧮"; colour = [ 240 200 90 ]; };
          reviewer = { name = "Reviewer"; job = "Reviews branches."; identity = "You are the reviewer role."; container = true; };
        }
      '';
      description = "Host-local roles, one per key: the fields of a role file (docs/custom-roles.md), written to the role's file in the config directory. A built-in key overrides the fields it sets; any other key is a new role. A key not set here keeps its hand-written file.";
    };
    claudeSettings = lib.mkOption {
      type = lib.types.attrsOf (lib.types.attrsOf lib.types.anything);
      default = { };
      example = {
        mechanic.permissions.allow = [ "Bash(just *)" ];
      };
      description = "Claude Code settings per role (the fields of its settings.json), laid over the shipped ones at every container start. Permission lists add up; docs/operating.md, \"A role's Claude settings\".";
    };
    ports = lib.mkOption {
      type = lib.types.listOf portType;
      default = [ ];
      description = "Port relays that are always open, next to those added with `neom port add`; `neom port del` refuses them.";
    };
    games = {
      enable = lib.mkEnableOption "looking for running games on this host: once a minute the host service compares the running programs with the list of games that comes with arRPC (its process scan only: no server, no port, nothing is sent). While one runs the containers are held at the CPU mode `low`, and the budget governor waits";
      allow = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [ "MyGame.exe" ];
        description = "Programs that are games too, by file name, for what the list misses.";
      };
      deny = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Programs that are no game, by file name, whatever the list says.";
      };
    };
    hostServices = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            unit = lib.mkOption {
              type = lib.types.strMatching "[A-Za-z0-9_.@-]+\\.(service|target)";
              description = "The systemd user unit.";
            };
            port = lib.mkOption {
              type = lib.types.nullOr lib.types.port;
              default = null;
              description = "The port it answers on at the host's 127.0.0.1; the containers reach it at the same one.";
            };
          };
        }
      );
      default = { };
      example = {
        penpot = {
          unit = "penpot.target";
          port = 9001;
        };
      };
      description = "Systemd user units of this host that a session may start and stop, each as the service of that name (`claude-services start <name>`), for tools whose containers run on the host. Declared here only: a session names one, it cannot say what runs. Off until started.";
    };
    roleServices = lib.mkOption {
      type = lib.types.listOf (lib.types.strMatching "[A-Za-z0-9_-]{1,40}");
      default = [ ];
      example = [ "my-project" ];
      description = "Services of the Manager's container that the manager and the mechanic may start, stop and restart on 2.0, by name. Such a service runs outside their sandbox: a restart runs the code they last wrote for it.";
    };
    mounts = lib.mkOption {
      type = lib.types.listOf mountType;
      default = [ ];
      example = [
        { path = "/srv/data"; }
        {
          path = "/srv/scratch";
          mode = "rw";
        }
      ];
      description = "Host paths mounted into the Manager's container at every start, with no expiry, next to those added with `neom mount add`; `neom mount del` refuses them.";
    };
    config = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "/home/me/.config/doom";
      description = "Directory of your own Emacs configuration for Neomoon, loaded over its plain one; a Doom directory makes Neomoon a Doom build. null keeps Neomoon as it is (plain on a new host).";
    };
    neomacs = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Whether Neomoon runs in Neomacs (the claude-neomacs service, which builds Neomacs in the container on its first start). Set false to opt out.";
    };
    neomacsPackage = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = null;
      example = lib.literalExpression "inputs.neomacs.packages.x86_64-linux.neomacs";
      description = "The Neomacs build the editor container runs, by store path: claude-neomacs fetches it (from neomacsCache, then the container's substituters) in place of building its built-in pin, and builds that pin only when the fetch fails. null keeps the built-in pin.";
    };
    neomacsCache = lib.mkOption {
      type = lib.types.nullOr (
        lib.types.submodule {
          options = {
            url = lib.mkOption {
              type = lib.types.str;
              example = "https://example.cachix.org";
            };
            publicKey = lib.mkOption {
              type = lib.types.str;
              example = "example.cachix.org-1:AAAA...";
            };
          };
        }
      );
      default = null;
      description = "A binary cache that holds neomacsPackage (a Cachix your CI pushes to), trusted for that one fetch.";
    };
    screen = screen.options;
    cleanup.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Clean ~/claude once a day: the user timer neomoon-clean runs `claude-disk-hygiene clean --apply` on the host, which removes finished worktrees of ~/claude/.bare and cargo build dirs that are orphaned or idle.";
    };
    units = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Enable the host service neomoon-host, which answers the containers' requests, keeps them up and follows the pin (`neom host systemd add` otherwise, which never moves the clone).";
    };
    remote = {
      gateway.enable = lib.mkEnableOption "the remote Neomoon's gateway (the neomoon-gateway service in the editor's container): the host config key remote.gateway, which removes its `disabled` marker and starts it at every start of that container. Off writes nothing: the marker stays as `neom device add|del` or the user left it";
      iroh.enable = lib.mkEnableOption "the iroh node (the neomoon-iroh service in the Manager's container, docs/iroh-tunnel.md) for remote clients on no shared network: the host config key remote.iroh, which removes its `disabled` marker at every start of that container. Off writes nothing. Its `allowed` lines stay the user's";
      iroh.port = lib.mkOption {
        type = lib.types.nullOr (lib.types.ints.between 1 65535);
        default = null;
        example = 47614;
        description = "UDP port of the iroh node's direct path on the LAN (docs/iroh-tunnel.md): the host config key remote.iroh_port. The launcher relays it from every IPv4 interface to the port after it in the Manager's container, which the node binds, and the host service writes the host's current LAN addresses for the node to offer, so it follows the network. It listens on every network the machine joins, and the host's firewall must allow it. null opens nothing";
      };
      apk = {
        enable = lib.mkEnableOption "the phone APK of this host: with `units`, the user unit neomoon-apk builds it (container/android/build.sh in the flake's dev shell `android`) into the gateway's apk/ directory, which serves it to paired phones as a runtime update. A switch starts it only when the APK's inputs (its part of the launcher source, appId, appName, the keystore path) changed since its last good build. x86_64 only";
        appId = lib.mkOption {
          type = lib.types.strMatching "[a-zA-Z][a-zA-Z0-9_]*(\\.[a-zA-Z][a-zA-Z0-9_]*)+";
          default = "net.dsktd.neomoon";
          example = "net.dsktd.neomoon.laptop";
          description = "The app's Android id. A second host's app needs its own, or a phone overwrites one app with the other (or refuses it, signed by another key). The phone's updater refuses an APK of another id.";
        };
        appName = lib.mkOption {
          # build.sh puts it into sed commands and XML attributes: no newline either
          type = lib.types.strMatching "[^\"&<>|\\\\\n]+";
          default = "Neomoon";
          example = "Neomoon (laptop)";
          description = "The app's label: under its icon, on its Share entry and notifications.";
        };
        keystoreFile = lib.mkOption {
          # build.sh single-quotes it for make's recipe: no ', $ or newline
          type = lib.types.nullOr (lib.types.strMatching "[^'$\n]+");
          default = null;
          example = "/run/secrets/neomoon-apk.keystore";
          description = "The signing keystore (alias \"Emacs keystore\", password `android`), outside the store and the containers. null: ~/.local/state/neomoon/apk/<appId>.keystore, made (mode 600) by the first build. Keep a backup: Android installs an update only over an APK signed with the same key, so a lost key means reinstalling the app and pairing again.";
        };
      };
    };
    hosts = lib.mkOption {
      default = { };
      example = {
        desktop = {
          id = "<neomoon-run id>";
          read = true;
          commits = true;
          messages = true;
          sessions = true;
          words = true;
          packages = true;
        };
      };
      description = "The user's other hosts, by name: with `units`, the user unit neomoon-run, through which a session here runs a reading command there (`on <name> <command>`, docs/remote-run.md), sends a role there a note (`neom-msg send <role>@<name>`) and the launcher's commits travel (docs/host-commits.md). Empty: no unit.";
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            id = lib.mkOption {
              type = lib.types.strMatching "[0-9a-f]{64}";
              description = "What `nix run ~/claude/_tools/neomoon#neomoon-run -- id` prints on that host: its public key.";
            };
            read = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Whether that host's sessions may run the reading commands of the list here.";
            };
            commits = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Whether the launcher's commits travel between that host and this one: it may fetch this checkout's main, and its main is taken in here, code that then runs here. Set it on both.";
            };
            messages = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Whether notes travel between the roles of that host and of this one (`neom-msg send <role>@<name>`, docs/remote-run.md): it lets that host's sessions put a short line of text in front of a role here, which the role reads as data. Set it on both.";
            };
            sessions = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Whether that host and this one show each other their roles' sessions, as tabs in the editor (docs/session-shim.md): every container there can then read the transcripts here, with whatever a session printed, and nothing can be done to a session that way. Set it on both.";
            };
            words = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Whether you can write to that host's roles from the editor here, and to the roles here from the editor there (docs/session-shim.md): such a message has your authority, so whoever sits at that host's editor can give the roles here orders. Set it on both, with `sessions`.";
            };
            devices = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Whether the devices paired with that host (its phone) may follow the sessions here, with `sessions`, and write to the roles here, with `words`, through that host's gateway (docs/remote-run.md). Set it on the host that is seen. Which device asks is that host's word, not proven: whatever can open its gateway's socket there can write here with your authority.";
            };
            packages = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Whether that host and this one fetch from each other what one of them has built with Nix, instead of building it again (docs/host-packages.md): each can read the other's whole Nix store, and installs what it finds there, so whoever controls that host can run programs here. The ready mark of each, the commits it has built for, can be fetched by the other too. Set it on both.";
            };
          };
        }
      );
    };
    allow = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Allow permission requests in a popup on the host (docs/ask-sign.md): with `units`, the user units neomoon-ask (askd, the verifier the permission hook asks) and neomoon-sign (the popup that answers, `neom sign watch`, in the graphical session), and the host config key `allow`, which the doctor reads. false leaves the terminal prompt as the only way to allow.";
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        # `<command> | neom in` tells the role the command too: a pipe does not show it, and the plain
        # history is written only after it ends. Only a line with `neom in` is kept, for that line alone
        programs.nushell.extraConfig = ''
          $env.config.hooks.pre_execution = ($env.config.hooks.pre_execution | default [] | append {||
            let line = commandline
            if $line =~ '\bneom in\b' { $env.NEOM_IN_COMMAND = $line } else { hide-env --ignore-errors NEOM_IN_COMMAND }
          })
        '';
        # The host-local roles (lib/roles.nu), mounted into the containers
        xdg.configFile =
          lib.mapAttrs' (
            key: role: lib.nameValuePair "neomoon/roles/${key}.json" { text = builtins.toJSON role; }
          ) cfg.roleSettings
          # and the user's Claude settings per role (container/role-settings)
          // lib.mapAttrs' (
            key: settings:
            lib.nameValuePair "neomoon/claude/${key}/settings.json" { text = builtins.toJSON settings; }
          ) cfg.claudeSettings;
      }
      {
        # the launcher builds its image with just on first start
        # neomoon-term is the host terminal (docs/host-term.md), neomoon-wayland the
        # containers' filtered Wayland socket (the user unit run.nu writes) and neomoon-sign the
        # host signer (`neom sign`, docs/ask-sign.md)
        home.packages = [
          pkgs.just
        ]
        ++ lib.optional store cfg.package
        ++ (
          with self.packages.${pkgs.stdenv.hostPlatform.system};
          [
            neomoon-term
            neomoon-wayland
            neomoon-sign
          ]
          ++ lib.optional (cfg.hosts != { }) neomoon-run
        );

        # Same as `just install`: a link to the launcher
        home.file = lib.mkIf (!store) {
          ".local/bin/neom" = launcher;
          ".local/bin/neomoon" = launcher;
          # the old name
          ".local/bin/homun" = launcher;
        };

        # The pin: the commit of the flake lock's input `neomoon`. The host service brings the clone to
        # it (only while the clone holds no local changes or commits), then builds the image and rolls
        # the containers, all in the background.
        xdg.configFile."neomoon/pin" = lib.mkIf (!store) { text = builtins.toJSON { inherit rev url; }; };

        # A switch only tells the service to look again; `neom host show` says how far it is. The same
        # generation activated again has nothing to tell, so it only starts a stopped one. Its
        # Conflicts= stops the unit under its old name, so the service never runs twice.
        home.activation.restartNeomoonHost = lib.mkIf cfg.units (
          lib.hm.dag.entryAfter [ "reloadSystemd" ] ''
            verb=restart
            [ "''${oldGenPath:-}" != "$newGenPath" ] || verb=start
            run ${config.systemd.user.systemctlPath} --user $verb --no-block neomoon-host.service \
              || echo "warning: could not $verb neomoon-host.service; see: systemctl --user status neomoon-host" >&2
          ''
        );

        xdg.configFile."claude/config.json".text = builtins.toJSON hostConfig;

        # The packages of 2.0's editor. The link keeps them, so they go back with a home generation
        xdg.configFile."neomoon/editor" = lib.mkIf (cfg.v2Trial.enable && cfg.neomacs) {
          source = import ./editor.nix self {
            inherit pkgs;
            neomacs = cfg.neomacsPackage;
          };
        };

        # The editor's slots and settings, mounted into the containers (lib/slots.nu)
        xdg.configFile."neomoon/screen.json".text = screen.render cfg.screen;

        # The one host process next to the containers: it answers their requests, keeps them up and
        # follows the pin (bin/neom-host in the launcher)
        systemd.user.services.neomoon-host = lib.mkIf cfg.units {
          Unit = {
            Description = "Neomoon host service: requests from the containers, supervision, updates";
            Conflicts = units.old "neomoon-host.service";
          };
          Service = {
            Type = "simple";
            # Containers started from here must outlive a restart of the service
            KillMode = "process";
            WorkingDirectory = home;
            Environment = [
              "PATH=${toolPath}"
              "GIT_SSL_CAINFO=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"
            ];
            ExecStart = "${hostRun}";
            Restart = "always";
            RestartSec = 30;
            # The clone is made and moved before each start; the store is the code, nothing to prepare
          }
          // lib.optionalAttrs (!store) { ExecStartPre = "${hostPre}"; };
          Install.WantedBy = [ "default.target" ];
        };

        # The phone APK (remote.apk): a oneshot, no Install section. Activation starts it after a switch
        # only when the stamp of its last good build differs from this generation's (its part of the
        # launcher source, appId, appName, keystore path), so an unchanged switch builds nothing; a
        # failed build leaves no stamp and the next switch tries again. `systemctl --user start
        # neomoon-apk` builds again by hand.
        systemd.user.services.neomoon-apk = lib.mkIf (cfg.units && apk.enable) {
          Unit = {
            Description = "Neomoon's phone APK: build it for the gateway (container/android/build.sh)";
            # The step below starts it. sd-switch would restart a build that runs, and give up the whole
            # switch after 2 minutes
            X-SwitchMethod = "keep-old";
          };
          Service = {
            Type = "oneshot";
            ExecStart = "${apkBuild}";
            # a build of Emacs and the iroh client: long, and the desktop goes first
            TimeoutStartSec = "4h";
            Nice = 19;
            IOSchedulingClass = "idle";
            Environment = [
              "PATH=${
                lib.makeBinPath (
                  with pkgs;
                  [
                    nix
                    bash
                    coreutils
                    git
                  ]
                )
              }:${toolPath}"
              "NIX_SSL_CERT_FILE=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"
              "SSL_CERT_FILE=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"
            ];
          };
        };
        # The switch ends when the build does, and fails with it. A build of these same inputs that
        # still runs is waited for; one of older inputs is restarted with the new ones.
        home.activation.neomoonApk = lib.mkIf (cfg.units && apk.enable) (
          lib.hm.dag.entryAfter [ "reloadSystemd" "restartNeomoonHost" ] ''
            apk_state=${lib.escapeShellArg apkState}
            if [ "$(cat "$apk_state/built-from" 2>/dev/null)" != ${apkStamp} ]; then
              # `start` waits for a build that runs already
              verb=restart
              [ "$(cat "$apk_state/building" 2>/dev/null)" != ${apkStamp} ] || verb=start
              echo "neomoon-apk: building the phone app; its log: ${apkCache}/out/build.log" >&2
              run ${config.systemd.user.systemctlPath} --user $verb neomoon-apk.service \
                || { echo "error: the phone app was not built; see ${apkCache}/out/build.log" >&2; exit 1; }
            fi
          ''
        );
        warnings =
          lib.optional (apk.enable && pkgs.stdenv.hostPlatform.system != "x86_64-linux")
            "programs.neomoon.remote.apk: the APK's toolchain (devShells.android) is x86_64-linux only; neomoon-apk will fail here"
          ++
            lib.optional (apk.enable && !cfg.units)
              "programs.neomoon.remote.apk.enable is set but units = false: the APK unit neomoon-apk is not installed, so nothing builds the APK (build it by hand: container/emacs-next/remote/INSTALL.md)";

        # The link between the user's hosts (docs/remote-run.md, docs/host-commits.md). The file is in no container.
        xdg.configFile."neomoon/hosts.json" = lib.mkIf (cfg.hosts != { }) {
          text = builtins.toJSON (
            lib.mapAttrs (
              name: h: removeAttrs h [ "packages" ] // lib.optionalAttrs h.packages { packages = shops.${name}; }
            ) cfg.hosts
          );
        };
        systemd.user.services.neomoon-run = lib.mkIf (cfg.units && cfg.hosts != { }) {
          Unit = {
            Description = "Neomoon: the link to the user's other hosts";
            # a changed config is a changed unit, which the switch restarts
            X-Restart-Triggers = [ (builtins.hashString "sha256" (builtins.toJSON cfg.hosts)) ];
          };
          Service = {
            ExecStart = "${self.packages.${pkgs.stdenv.hostPlatform.system}.neomoon-run}/bin/neomoon-run";
            Restart = "always";
            RestartSec = 5;
          };
          Install.WantedBy = [ "default.target" ];
        };

        # The Nix packages of the user's hosts (docs/host-packages.md): harmonia gives this store to
        # neomoon-run alone, on a socket that starts it, and neomoon-run has each other host's at a port.
        # Builds as root need ./nixos.nix
        nix.settings = lib.mkIf cfg.units nixFrom.settings;
        systemd.user.sockets.neomoon-store = lib.mkIf (cfg.units && shops != { }) {
          Unit.Description = "Neomoon: this host's Nix store, for the user's other hosts";
          Socket = {
            ListenStream = "%t/neomoon-store/sock";
            SocketMode = "0600";
            DirectoryMode = "0700";
          };
          Install.WantedBy = [ "sockets.target" ];
        };
        systemd.user.services.neomoon-store = lib.mkIf (cfg.units && shops != { }) {
          Unit.Description = "Neomoon: this host's Nix store, for the user's other hosts";
          Service = {
            Type = "notify";
            Environment = [
              "SIGN_KEY_PATHS=%S/neomoon/run/store-key"
              "CONFIG_FILE=${pkgs.writeText "neomoon-store.toml" "priority = 30\n"}"
            ];
            ExecStart = "${pkgs.harmonia}/bin/harmonia-cache";
            Nice = 10;
            Restart = "on-failure";
            RestartSec = 5;
          };
        };

        # The host half of an allow (docs/ask-sign.md). askd listens in a runtime directory of its own,
        # which the launcher mounts read-only into the container that runs the permission hook
        # (run.nu, ask-mounts), next to its state; systemd/neomoon-ask.service and
        # systemd/neomoon-sign.service are the same two units for `neom host systemd add allow`.
        systemd.user.services.neomoon-ask = lib.mkIf (cfg.units && cfg.allow) {
          Unit.Description = "Neomoon's askd: the verifier of permission asks";
          Service = {
            Environment = [ "NEOMOON_ASK_STATE=%h/.local/state/neomoon/ask" ];
            ExecStart = "${allowPkg}/bin/neomoon-askd %t/neomoon-ask/ask.sock";
            Restart = "always";
            RestartSec = 2;
          };
          Install.WantedBy = [ "default.target" ];
        };
        # The popup. It refuses to start (exit 4) while a container could make input on the desktop,
        # and then stays down: the terminal prompt is what is left.
        systemd.user.services.neomoon-sign = lib.mkIf (cfg.units && cfg.allow) {
          Unit = {
            Description = "Neomoon's host signer: the popup that allows or denies a permission ask";
            PartOf = [ "graphical-session.target" ];
            After = [ "graphical-session.target" ];
          };
          Service = {
            Environment = [ "NEOMOON_ASK_STATE=%h/.local/state/neomoon/ask" ];
            ExecStart = "${allowPkg}/bin/neomoon-sign watch";
            Restart = "on-failure";
            RestartSec = 5;
            RestartPreventExitStatus = "2 3 4";
          };
          Install.WantedBy = [ "graphical-session.target" ];
        };
      }
      # The daily clean. On the host, so that it sees every process and with that what is in use
      (lib.mkIf cfg.cleanup.enable {
        systemd.user.services.neomoon-clean = {
          Unit.Description = "Neomoon: clean ~/claude (claude-disk-hygiene)";
          Service = {
            Type = "oneshot";
            ExecStart = "${pkgs.python3}/bin/python3 -I ${../bin/claude-disk-hygiene} clean --apply";
            Environment = [ "PATH=${lib.makeBinPath [ pkgs.git ]}" ];
            Nice = 19;
            CPUSchedulingPolicy = "idle";
            IOSchedulingClass = "idle";
          };
        };
        systemd.user.timers.neomoon-clean = {
          Unit.Description = "Neomoon: the daily clean of ~/claude";
          Timer = {
            OnCalendar = "daily";
            Persistent = true;
          };
          Install.WantedBy = [ "timers.target" ];
        };
        # Scratch by age, cleaned by systemd's own timer. `e` only cleans a folder that is there
        systemd.user.tmpfiles.rules = [ "e ${home}/claude/.build/in - - - 14d" ];
      })
    ]
  );
}
