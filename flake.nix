{
  description = "Claude Code isolated in a podman container, driven from the host";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  # Rust's prebuilt toolchains, for the APK's aarch64-linux-android target (devShells.android)
  inputs.rust-overlay = {
    url = "github:oxalica/rust-overlay";
    inputs.nixpkgs.follows = "nixpkgs";
  };

  # Builds a Rust program's packages from crates.io apart from its own code
  inputs.crane.url = "github:ipetkov/crane";

  # The board's program (nix/board.nix), pinned to a commit: nix/board.patch is made for it
  inputs.backlog = {
    url = "github:MrLesk/Backlog.md/cd360817b3eb9723381f042d07e3610e43bac855";
    inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs = { self, nixpkgs, rust-overlay, crane, backlog }:
    let
      forAllSystems = f: nixpkgs.lib.genAttrs [ "x86_64-linux" "aarch64-linux" ]
        (system: f nixpkgs.legacyPackages.${system});

      claude-ns = pkgs: pkgs.stdenv.mkDerivation {
        pname = "claude-ns";
        version = "0.1.0";
        src = ./ns;
        nativeBuildInputs = [ pkgs.zig.hook ];
        meta.mainProgram = "claude-ns";
      };

      deps = pkgs: with pkgs; [ python3 nushell wl-clipboard xdg-dbus-proxy just git gh (claude-ns pkgs) (neomoond pkgs) (neomoon-term pkgs) (neomoon-wayland pkgs) (neomoon-sign pkgs) ];

      # The compiled tools of container/, as the Containerfile builds them: Rust as static
      # musl binaries, Go with cgo off, so they run from /usr/local/bin without the store
      digest = pkgs: pkgs.pkgsStatic.rustPlatform.buildRustPackage {
        pname = "claude-digest";
        version = "0.1.0";
        src = ./container/digest;
        cargoLock.lockFile = ./container/digest/Cargo.lock;
        # The tests pipe a fake tracker's output through jq, which the sandbox lacks
        nativeCheckInputs = [ pkgs.buildPackages.jq ];
      };
      tracker = pkgs: pkgs.pkgsStatic.rustPlatform.buildRustPackage {
        pname = "tracker";
        version = "0.1.0";
        src = ./container/tracker;
        cargoLock.lockFile = ./container/tracker/Cargo.lock;
      };
      # A Rust program in two derivations: the packages of its Cargo.lock, compiled again only when that or a
      # Cargo.toml changes, and the program itself. `dir` is the crate in `src`, when that holds more, and
      # `lib` is crane with another compiler than nixpkgs'
      rust = pkgs: { crate, dir ? null, lib ? crane.mkLib pkgs, ... }@args:
        let
          common = {
            version = "0.1.0";
            strictDeps = true;
            cargoToml = crate + "/Cargo.toml";
            cargoLock = crate + "/Cargo.lock";
          } // pkgs.lib.optionalAttrs (dir != null) { sourceRoot = "source/${dir}"; } // removeAttrs args [ "crate" "dir" "lib" ];
        in
        lib.buildPackage (common // {
          cargoArtifacts = lib.buildDepsOnly (removeAttrs common [ "preCheck" "postInstall" "env" "nativeCheckInputs" "cargoTestExtraArgs" ]);
        });
      neomoond = pkgs: rust pkgs.pkgsStatic {
        pname = "neomoond";
        crate = ./core/neomoond;
        dir = "core/neomoond";
        # The unit tests read tests/contract/*.json beside the crate (../../tests/contract), and
        # src/slots.rs compiles the shipped slot table in
        src = pkgs.lib.fileset.toSource {
          root = ./.;
          fileset = pkgs.lib.fileset.unions [ ./core/neomoond ./tests/contract ./container/screen.json ];
        };
        # The integration tests read more of the repo checkout (tests/golden, container/channels);
        # they run as checks.neomoond-parity on the whole repo.
        cargoTestExtraArgs = "--lib --bins";
        # The build directory is too deep for a unix socket path (SUN_LEN)
        preCheck = "export TMPDIR=/tmp";
        # the old name stays as a link (rename step 13 drops it): running containers call homund
        postInstall = "ln -s neomoond $out/bin/homund";
      };
      scheduler-channel = pkgs: pkgs.buildGoModule {
        pname = "scheduler-channel";
        version = "0.1.0";
        src = ./container/channels/scheduler-go;
        vendorHash = null;
        env.CGO_ENABLED = 0;
        ldflags = [ "-s" ];
      };
      neomoon-gateway = pkgs: pkgs.buildGoModule {
        pname = "neomoon-gateway";
        version = "0.1.0";
        # The tests read the client's Elisp, the contract recordings and a session fixture
        # beside the module (../emacs, ../../tests/contract, ...)
        src = pkgs.lib.fileset.toSource {
          root = ./.;
          fileset = pkgs.lib.fileset.unions [
            ./container/neomoon-gateway
            ./container/emacs
            ./container/emacs-next
            ./tests/contract
            (pkgs.lib.fileset.fileFilter (f: f.name == "plain.state.json") ./core)
          ];
        };
        sourceRoot = "source/container/neomoon-gateway";
        nativeCheckInputs = [ pkgs.jq pkgs.util-linux ];
        vendorHash = null;
        env.CGO_ENABLED = 0;
        ldflags = [ "-s" ];
        # what the service compares with the source that runs (its `run`): store files have no mtime
        postInstall = ''
          install -d $out/share/neomoon
          find . -name '*.go' -o -name go.mod -o -name go.sum | LC_ALL=C sort | xargs sha256sum | sha256sum >$out/share/neomoon/neomoon-gateway.built-from
        '';
      };
      # The host terminal (docs/host-term.md): on the host through deps and the home-manager module
      neomoon-term = pkgs: pkgs.buildGoModule {
        pname = "neomoon-term";
        version = "0.1.0";
        src = ./core/neomoon-term;
        vendorHash = "sha256-18bm2s2mOxCVtm9EVzHEkfhgFhIcS84MDQ3Tc9ClQ1I=";
        env.CGO_ENABLED = 0;
        ldflags = [ "-s" ];
        # The tests need a pty and nu; they run with `go test` from the checkout
        doCheck = false;
      };
      # The containers' filtered Wayland socket (wp_security_context_v1), run on the host by the
      # user unit neomoon-wayland (run.nu, wayland-relink)
      neomoon-wayland = pkgs: rust pkgs.pkgsStatic {
        pname = "neomoon-wayland";
        crate = ./core/neomoon-wayland;
        src = ./core/neomoon-wayland;
      };
      # The host signer (docs/ask-sign.md): on the host through deps and the home-manager module,
      # never in the image
      neomoon-sign = pkgs: rust pkgs {
        pname = "neomoon-sign";
        crate = ./core/neomoon-sign;
        dir = "core/neomoon-sign";
        # It uses the ask store of the session daemon's crate beside it, so the source is both crates (and
        # the slot table that crate compiles in)
        src = pkgs.lib.fileset.toSource {
          root = ./.;
          fileset = pkgs.lib.fileset.unions [ ./core/neomoond ./core/neomoon-sign ./container/screen.json ];
        };
        # The popup's font: a store path in the binary, so the package keeps the font alive
        env.NEOMOON_SIGN_FONT_DEFAULT = "${pkgs.dejavu_fonts}/share/fonts/truetype/DejaVuSansMono.ttf";
      };
      # Reading commands between the user's hosts (docs/remote-run.md): a user unit on the host
      neomoon-run = pkgs: rust pkgs {
        pname = "neomoon-run";
        crate = ./core/neomoon-run;
        src = ./core/neomoon-run;
      };
      # Backlog.md, which starts no other program: its files are written by every role. The patch writes down which role changed a card, and takes out the commands that
      # a card or the config can name, and the wrapper a PATH to find one in. Bun reads bunfig.toml, which can name code, and
      # .env in the folder it starts in, but for the two switches
      board = pkgs: backlog.packages.${pkgs.stdenv.hostPlatform.system}.default.overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ [ ./nix/board.patch ];
        postInstall = (old.postInstall or "") + ''
          substituteInPlace $out/bin/backlog \
            --replace-fail "$out/lib/backlog/cli.js" "--no-env-file --config=/dev/null $out/lib/backlog/cli.js"
          wrapProgram $out/bin/backlog --set PATH /var/empty --set GROMA_BIN none --unset EDITOR --unset VISUAL --unset BROWSER
        '';
        # upstream's, on an emulated old processor and with a second Bun
        doInstallCheck = false;
      });
      # What every build of the host runs under: one at a time, in the order of the queue
      neom-turn = pkgs: pkgs.writeShellScriptBin "neom-turn" ''exec ${pkgs.python3}/bin/python3 -I ${./container/shims/neom-turn} "$@"'';
      # 2.0's program, and the starter that runs it (nix/v2-trial.nix)
      neomoon-v2-program = pkgs: rust pkgs {
        pname = "neomoon-v2";
        crate = ./core/neomoon;
        # without the scripts that a generation has beside it: a change of them is no other program
        src = with pkgs.lib.fileset; toSource { root = ./core/neomoon; fileset = difference ./core/neomoon ./core/neomoon/sandbox; };
        # its tests run from the checkout; adding a generation must not wait for them
        doCheck = false;
      };
      # The tools of 2.0's sandboxes, each under the name that core/neomoon/sandbox/test-role.sh knows
      neomoon-v2-tools = pkgs: pkgs.linkFarm "neomoon-v2-tools" (builtins.mapAttrs (_: pkgs.lib.getBin) {
        inherit (pkgs) bash coreutils nix curl cacert gitMinimal gnugrep gnused findutils gawk util-linux diffutils procps which
          bubblewrap passt python3;
      } // {
        glibc = pkgs.glibc.out;
        libseccomp = pkgs.libseccomp.lib;
        runtime = runtime pkgs;
      });
      # One generation of 2.0: the program and what its sessions are made of, which are the scripts that make their
      # sandboxes, with the tools, the guides, the plugin and the hooks in container/, and what the service take-in lands with
      neomoon-v2 = pkgs: pkgs.runCommand "neomoon-v2" { } ''
        mkdir -p $out/bin $out/share
        ln -s ${neomoon-v2-program pkgs}/bin/neomoon $out/bin/neomoon
        cp -r ${with pkgs.lib.fileset; toSource {
          root = ./.;
          fileset = unions [ ./container ./core/neomoon/sandbox ./managed-settings.json ./seccomp.json ./roles/roles.toml
            ./bin/neom-land ./bin/neom-gate ./bin/neom-lease ./bin/claude-mechanic-request ];
        }} $out/share/neomoon
        chmod u+w $out/share/neomoon
        ln -s ${neomoon-v2-tools pkgs} $out/share/neomoon/tools
      '';
      # The iroh tunnel's client (docs/iroh-tunnel.md): for a laptop's Neomacs, where `neom remote open` builds it
      # and puts it on PATH for nm-boot.el, and for the APK, whose cross build is `cross` (devShells.android)
      neomoon-iroh = pkgs: cross: rust pkgs ({
        pname = "neomoon-iroh";
        crate = ./container/services/neomoon-iroh;
        src = ./container/services/neomoon-iroh;
        # as the gateway's: the service compares it with the source that runs
        postInstall = ''
          install -d $out/share/neomoon
          cat Cargo.toml Cargo.lock src/*.rs | sha256sum >$out/share/neomoon/neomoon-iroh.built-from
        '';
      } // cross);
      # mmdr and mermaid-text (container/emacs-next/apps/neomoon-fences.el): Mermaid to SVG and to
      # box-drawing text, no browser; crates.io binaries, since nixpkgs has neither
      mermaidTool = pkgs: pname: version: hash: cargoHash: pkgs.pkgsStatic.rustPlatform.buildRustPackage {
        inherit pname version cargoHash;
        src = pkgs.fetchCrate { inherit pname version hash; };
        doCheck = false;
      };
      mmdr = pkgs: mermaidTool pkgs "mermaid-rs-renderer" "0.3.1" "sha256-lCJtZ3oBj9xe8PRqoDw07VKYQuBmfM2da+CJmLGSAOo=" "sha256-L++Z5Zjv5tJANvdL/sbm9V+OZjYP/6IjrhYfjQ8/Vf4=";
      mermaid-text = pkgs: mermaidTool pkgs "mermaid-text" "0.58.0" "sha256-HI54HzdYM/BzHgzTwdblM1NgFXdZPXdi//9EZqSZ9QA=" "sha256-8xuWmsip99bqBJotl/uoSi5/Jsq3AM48XtScCLkV6Ow=";
      # The compiled tools of container/ that the image and `runtime` both carry
      programs = pkgs: gateway: [ (digest pkgs) (tracker pkgs) (neomoond pkgs) (scheduler-channel pkgs) gateway (mmdr pkgs) (mermaid-text pkgs) ];
      # What a role's container runs, built once on the host and copied from its store (run.nu,
      # NEOMOON_RUNTIME; container/runtime.sh). `tracker` writes through the board's program. The gateway from its own source alone, without the tests
      # that read other directories: else every change of the editor's Elisp is another runtime
      runtime = pkgs: pkgs.buildEnv {
        name = "neomoon-runtime";
        paths = import ./container/tools/paths.nix pkgs ++ [ pkgs.python3 pkgs.caddy (neomoon-iroh pkgs { }) (board pkgs) ]
          ++ programs pkgs ((neomoon-gateway pkgs).overrideAttrs { src = ./container/neomoon-gateway; sourceRoot = null; doCheck = false; });
      };
      # What a container needs before (or without) the Nix profile: the entrypoint's shell
      # and tools, nix itself for the first `nix profile install`, and the compiled tools.
      # At runtime the claude-nix volume covers /nix, so none of this may live there: the
      # whole closure is copied to /opt/store and every /nix/store/ reference rewritten to
      # /opt/store/ (same length, so ELF interpreters, rpaths and compiled-in data paths
      # stay valid). The bare "/nix/store" constant (nix's default store directory) has no
      # trailing slash and is left alone, so nix still uses the volume. This keeps every
      # package the cached dynamic build from nixpkgs; static nix and nushell would be
      # long uncached builds.
      bootstrapEnv = pkgs: pkgs.buildEnv {
        name = "claude-bootstrap";
        # container/tools' list is what runs until the profile has it, git in its small build;
        # the rest is what Debian brings by itself (hostname: managed-settings.json)
        paths = import ./container/tools/paths.nix (pkgs // { git = pkgs.gitMinimal; })
          ++ (with pkgs; [ bashInteractive coreutils util-linuxMinimal gnugrep gnused gawk findutils diffutils which gnutar gzip hostname getent glibc.bin cacert tzdata.out nix python3 ])
          ++ programs pkgs (neomoon-gateway pkgs);
      };
      relocated = path: "/opt/store/${baseNameOf (toString path)}";
      bootstrap = pkgs: pkgs.runCommand "claude-bootstrap-root" {
        closure = pkgs.closureInfo { rootPaths = [ (bootstrapEnv pkgs) ]; };
      } ''
        mkdir -p $out/opt/store
        for p in $(cat $closure/store-paths); do cp -a $p $out/opt/store/; done
        chmod -R u+w $out/opt/store
        grep -rlZF /nix/store/ $out/opt/store | xargs -0 -r sed -i 's|/nix/store/|/opt/store/|g'
        find $out/opt/store -type l | while read -r l; do
          t=$(readlink "$l")
          case $t in /nix/store/*) ln -sfn "/opt/store/''${t#/nix/store/}" "$l" ;; esac
        done
        ln -s ${relocated (bootstrapEnv pkgs)} $out/opt/bootstrap
      '';

      # The rest of the root filesystem the Containerfile sets up
      imageRoot = pkgs: pkgs.runCommand "claude-image-root" { } ''
        mkdir -p $out/bin $out/usr/bin $out/usr/local/bin $out/usr/share $out/etc/nix $out/etc/profile.d $out/etc/ssl/certs $out/etc/claude-code \
          $out/opt $out/lib $out/lib64 $out/root $out/tmp $out/var/tmp $out/var/empty $out/nix $out/proc $out/sys $out/dev $out/run $out/home
        ln -s /opt/bootstrap/bin/bash $out/bin/sh
        ln -s /opt/bootstrap/bin/bash $out/bin/bash
        ln -s /opt/bootstrap/bin/false $out/bin/false
        ln -s /opt/bootstrap/bin/env $out/usr/bin/env
        ln -s /opt/bootstrap/bin/nu $out/usr/local/bin/nu
        for t in claude-digest tracker neomoond homund scheduler-channel neomoon-gateway mmdr mermaid-text; do ln -s /opt/bootstrap/bin/$t $out/usr/local/bin/$t; done
        ln -s /opt/bootstrap/share/zoneinfo $out/usr/share/zoneinfo
        # UTC until run.nu mounts the host's over it
        ln -s /usr/share/zoneinfo/Etc/UTC $out/etc/localtime
        # login shells read what entrypoint.sh writes to profile.d
        echo 'for f in /etc/profile.d/*.sh; do [ -r "$f" ] && . "$f"; done' > $out/etc/profile
        ln -s /opt/bootstrap/etc/ssl/certs/ca-bundle.crt $out/etc/ssl/certs/ca-certificates.crt
        # Claude Code's own binary (curl | bash in entrypoint.sh) is linked against glibc at the usual place
        ld=$(basename ${pkgs.stdenv.cc.bintools.dynamicLinker})
        ln -s ${relocated pkgs.glibc}/lib/$ld $out/lib64/$ld
        ln -s ${relocated pkgs.glibc}/lib/$ld $out/lib/$ld
        # root with nu as login shell; the nixbld users nix builds as (Containerfile)
        {
          echo 'root:x:0:0:root:/root:/usr/local/bin/nu'
          echo 'nobody:x:65534:65534:nobody:/var/empty:/bin/false'
          for i in 1 2 3 4 5 6 7 8; do echo "nixbld$i:x:$((30000 + i)):30000:Nix build user $i:/var/empty:/bin/false"; done
        } > $out/etc/passwd
        printf '%s\n' 'root:x:0:' 'nogroup:x:65534:' 'nixbld:x:30000:nixbld1,nixbld2,nixbld3,nixbld4,nixbld5,nixbld6,nixbld7,nixbld8' > $out/etc/group
        printf '%s\n' /bin/sh /bin/bash /usr/local/bin/nu > $out/etc/shells
        printf '%s\n' 'passwd: files' 'group: files' 'hosts: files dns' > $out/etc/nsswitch.conf
        printf '%s\n' 'build-users-group = nixbld' 'experimental-features = nix-command flakes' 'sandbox = false' 'extra-substituters = https://eval-exec.cachix.org' 'extra-trusted-public-keys = eval-exec.cachix.org-1:xvopUI7X7+Vt1gaSsWJ0PQFPP66vs8v5iIaz6boxf64=' > $out/etc/nix/nix.conf
        printf '.claude/\n' > $out/etc/gitignore
        printf '%s\n' '[core]' '	excludesFile = /etc/gitignore' '[credential "https://github.com"]' '	helper = !gh auth git-credential' > $out/etc/gitconfig
        cp ${./managed-settings.json} $out/etc/claude-code/managed-settings.json
        cp -r ${./container} $out/opt/neomoon
        ln -s neomoon $out/opt/homun
        ln -s neomoon $out/opt/claude-wrapper
        # The commands of the Containerfile
        cd $out/usr/local/bin
        shim() { printf '#!/bin/sh\n%s\n' "$2" > $1; chmod 0755 $1; }
        shim claude-services 'exec sh /opt/neomoon/services.sh "$@"'
        shim claude-busy 'command -v python3 >/dev/null || { echo "claude-busy: no python3" >&2; exit 0; }; exec python3 /opt/neomoon/claude-busy "$@"'
        for n in msg push; do for p in neom homun; do shim $p-$n "exec sh /opt/neomoon/neom-$n \"\$@\""; done; done
        shim claude-question 'exec python3 /opt/neomoon/claude-question "$@"'
        for n in claude-registry; do shim $n "exec python3 \"\$HOME/claude/_tools/neomoon/bin/$n\" \"\$@\""; done
        for n in claude-shot wayland-run; do shim $n "exec sh /opt/neomoon/$n \"\$@\""; done
        shim emacsclient 'exec sh /opt/neomoon/emacsclient-shim "$@"'
        ln -s /opt/neomoon/microcad microcad
      '';

      # The image: experimental, see docs/development.md. `nix run .#image | podman load`
      # (just build-nix). Nothing under /nix: the volume is the store (includeStorePaths = false).
      image = pkgs: pkgs.dockerTools.streamLayeredImage {
        name = "claude-nix";
        tag = "latest";
        includeStorePaths = false;
        extraCommands = ''
          cp -r ${bootstrap pkgs}/. .
          chmod -R u+w .
          cp -r ${imageRoot pkgs}/. .
          chmod -R u+w .
        '';
        fakeRootCommands = "chmod 1777 tmp var/tmp";
        config = {
          Entrypoint = [ "sh" "/opt/neomoon/entrypoint.sh" ];
          Cmd = [ "sh" "/opt/neomoon/start.sh" ];
          Env = [
            "PATH=/opt/neomoon/shims:/nix/var/nix/profiles/runtime/bin:/nix/var/nix/profiles/default/bin:/usr/local/bin:/opt/bootstrap/bin:/usr/bin:/bin:/nix/var/nix/profiles/emacs/bin"
            "SHELL=/usr/local/bin/nu"
            "SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt"
            "NIX_SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt"
          ];
        };
      };
    in
    {
      # The home-manager module: programs.neomoon.* (host service, config, pin), autoFollow included
      homeManagerModules.default = import ./nix/neomoon.nix self;
      # The NixOS module: root's builds fetch from the user's other hosts too (docs/host-packages.md)
      nixosModules.default = import ./nix/nixos.nix;

      apps = forAllSystems (pkgs: {
        release = { type = "app"; program = "${self.packages.${pkgs.stdenv.hostPlatform.system}.release}/bin/neom-release"; };
      });

      checks = forAllSystems (pkgs: {
        games = import ./nix/games-check.nix pkgs;
        # `home.from <flake>` starts the machine from that commit's module and package (dev/batch)
        home =
          let
            check = older: import ./nix/home-check.nix pkgs ({ module = self.homeManagerModules.default; package = neomoon-v2 pkgs; } // older);
          in
          check { } // {
            from = flake: check {
              older = { module = flake.homeManagerModules.default; package = flake.packages.${pkgs.stdenv.hostPlatform.system}.neomoon-v2; };
            };
          };
        v2-trial = import ./nix/v2-trial-check.nix pkgs { module = import ./nix/v2-trial.nix self; package = neomoon-v2 pkgs; };
        board = import ./nix/board-check.nix pkgs { module = import ./nix/board.nix self; board = board pkgs; };
        # From a card that Backlog.md wrote to the line on a role's bus, with the programs of this tree
        card-wakes = pkgs.runCommand "neomoon-card-wakes" {
          CARD_WAKES_TOOLS = pkgs.lib.makeBinPath [ (board pkgs) (tracker pkgs) (neomoond pkgs) ];
          src = with pkgs.lib.fileset; toSource {
            root = ./.;
            fileset = unions [ ./tests/py ./container/services/budget-governor ./container/session_agents.py ./container/neom-msg ./container/board.yml ];
          };
        } ''
          ${pkgs.python3}/bin/python3 $src/tests/py/test_card_wakes.py 2>&1 | tee $out
        '';
        # The tests of 2.0's crate, which its package leaves out. control.rs's "a full disk loses no line"
        # stays #[ignore]d: it fills a small file system mounted at /mnt, which the sandbox cannot give it
        neomoon-v2-tests = (crane.mkLib pkgs).cargoTest {
          # the package's name, source and the crates.io packages its build keeps; nothing builds on this check
          inherit (neomoon-v2-program pkgs) pname version src cargoArtifacts;
          doInstallCargoArtifacts = false;
          strictDeps = true;
          cargoTestExtraArgs = "--no-fail-fast";
          # The build directory is too deep for a unix socket path (SUN_LEN)
          preCheck = "export TMPDIR=/tmp";
        };
        neomoond-parity = (neomoond pkgs).overrideAttrs (old: {
          pname = "neomoond-parity";
          src = self;
          sourceRoot = "source/core/neomoond";
          cargoTestExtraArgs = "";
          nativeCheckInputs = [ pkgs.python3 pkgs.nushell pkgs.git ];
        });
      });

      packages = forAllSystems (pkgs: {
        claude-ns = claude-ns pkgs;
        digest = digest pkgs;
        tracker = tracker pkgs;
        neomoond = neomoond pkgs;
        scheduler-channel = scheduler-channel pkgs;
        neomoon-gateway = neomoon-gateway pkgs;
        neomoon-term = neomoon-term pkgs;
        neomoon-wayland = neomoon-wayland pkgs;
        neomoon-sign = neomoon-sign pkgs;
        neomoon-run = neomoon-run pkgs;
        neomoon-iroh = neomoon-iroh pkgs { };
        neomoon-v2 = neomoon-v2 pkgs;
        neomoon-v2-program = neomoon-v2-program pkgs;
        neom-turn = neom-turn pkgs;
        board = board pkgs;
        # Adds a generation of 2.0 (nix/v2-add.sh); nix is the host's
        neomoon-v2-add = pkgs.writeShellApplication {
          name = "neomoon-v2-add";
          runtimeInputs = with pkgs; [ coreutils util-linux gnugrep gitMinimal jq sqlite (neom-turn pkgs) ];
          text = builtins.readFile ./nix/v2-add.sh;
        };
        image = image pkgs;
        runtime = runtime pkgs;

        # Everything run.nu needs on PATH; run.nu itself runs through this when something is missing
        deps = pkgs.buildEnv { name = "neomoon-deps"; paths = deps pkgs; };

        # Auto-follow's check (bin/neom-follow), tools pinned by Nix; run by neom-follow.service of homeManagerModules.default
        neom-follow = pkgs.writeShellApplication {
          name = "neom-follow";
          runtimeInputs = with pkgs; [ nushell git gh cacert ];
          text = ''
            export GIT_SSL_CAINFO=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt
            exec nu ${self}/bin/neom-follow "$@"
          '';
        };

        # `neom release` (bin/neom-release): the maintainer's publish, bump, CI wait and inbox close
        release = pkgs.writeShellApplication {
          name = "neom-release";
          runtimeInputs = with pkgs; [ nushell git gh just python3 nix (neomoond pkgs) ];
          text = ''
            export GIT_SSL_CAINFO=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt
            exec nu ${self}/bin/neom-release "$@"
          '';
        };

        # `neom`, and `homun` (its old name) as a second command of the same package
        default = let
          # The store has no git: the launcher's rev (lib/rev.nu) comes from here. A tree with no
          # commit (dirty, or a path: input) has the first 12 of its narHash, stable per content.
          rev = self.rev or ("nar-" + builtins.replaceStrings [ "/" "+" ] [ "_" "-" ] (builtins.substring 7 12 self.narHash));
          neom = pkgs.writeShellApplication {
            name = "neom";
            runtimeInputs = deps pkgs;
            text = ''
              export NEOMOON_FLAKE=1 NEOMOON_REV=${rev} NEOMOON_RUNTIME_STORE=${runtime pkgs}
              exec nu ${self}/run.nu "$@"
            '';
          };
        in pkgs.symlinkJoin {
          name = "neom";
          paths = [ neom ];
          postBuild = "ln -s neom $out/bin/homun; ln -s neom $out/bin/neomoon";
          meta.mainProgram = "neom";
        };
      });

      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShell { packages = deps pkgs ++ [ pkgs.zig ]; };
      } // nixpkgs.lib.optionalAttrs (pkgs.stdenv.hostPlatform.system == "x86_64-linux") {
        # The Neomoon APK's toolchain (container/android/build.sh): the NDK ships x86_64 hosts only
        android = let
          apkPkgs = import nixpkgs {
            system = "x86_64-linux";
            config.allowUnfree = true;
            config.android_sdk.accept_license = true;
            overlays = [ rust-overlay.overlays.default ];
          };
          sdk = apkPkgs.androidenv.composeAndroidPackages {
            platformVersions = [ "37.2" ];
            buildToolsVersions = [ "37.0.0" ];
            includeNDK = true;
            includeEmulator = false;
            includeSystemImages = false;
          };
          API = "37"; # minSdk
          LLVM = "${sdk.ndk-bundle}/libexec/android-sdk/ndk-bundle/toolchains/llvm/prebuilt/linux-x86_64/bin";
          clang = "${LLVM}/aarch64-linux-android${API}-clang";
        in apkPkgs.mkShell {
          inherit API LLVM;
          packages = with apkPkgs; [ jdk17 zip unzip gnumake autoconf automake texinfo pkg-config ncurses gcc file git ];
          ANDROID_HOME = "${sdk.androidsdk}/libexec/android-sdk";
          # The iroh client for the phone
          IROH = neomoon-iroh apkPkgs {
            lib = (crane.mkLib apkPkgs).overrideToolchain
              (apkPkgs.rust-bin.stable.latest.minimal.override { targets = [ "aarch64-linux-android" ]; });
            CARGO_BUILD_TARGET = "aarch64-linux-android";
            CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER = clang;
            CC_aarch64_linux_android = clang;
            AR_aarch64_linux_android = "${LLVM}/llvm-ar";
            # an Android program: its tests do not run here, and the host's strip and patchelf are not for it
            doCheck = false;
            dontFixup = true;
          };
          # GNU Emacs as released on its emacs-31 branch, pristine: the build rebrands a copy
          EMACS_SRC = apkPkgs.fetchFromGitHub {
            owner = "emacsmirror";
            repo = "emacs";
            rev = "4d338b3cbc6bd4c842c3095addd02873373eac58";
            hash = "sha256-3XtoajK7r8vo7BUkLySKVCeDpHteYjVSyWq4mWbvqwM=";
          };
          # The speech engine of NeomoonEar.java: its Java classes, and its library for Android
          SHERPA_JAR = apkPkgs.fetchurl {
            url = "https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.4/sherpa-onnx-jvm-2.0.4.jar";
            sha256 = "fcafcfc2f038d3b6837f6169fb1a1ff58fa67d75dc1461b0045a9f40669df899";
          };
          SHERPA_AAR = apkPkgs.fetchurl {
            url = "https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.4/sherpa-onnx-static-link-onnxruntime-2.0.4.aar";
            sha256 = "0a8a733aeec4da28f0a22375606ee1c7d8b9c7125babd707a9a0d4e3a3975087";
          };
          # The fonts the APK carries besides container/emacs/fonts, those the gateway serves (its run)
          FONTS = apkPkgs.runCommand "neomoon-apk-fonts" { } ''
            install -D -m 644 -t $out \
              ${apkPkgs.jetbrains-mono}/share/fonts/truetype/JetBrainsMono-{Regular,Bold}.ttf \
              ${apkPkgs.nerd-fonts.symbols-only}/share/fonts/truetype/NerdFonts/Symbols/SymbolsNerdFontMono-Regular.ttf \
              ${apkPkgs.noto-fonts}/share/fonts/noto/NotoSansSymbols.ttf
          '';
        };
      });
    };
}
