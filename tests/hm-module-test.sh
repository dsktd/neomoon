#!/bin/sh
# homeManagerModules.default: the flake's home-manager module evaluated against a minimal stub of
# home-manager's options, with sample option values. Nothing is built or switched.
# Run alone: sh tests/hm-module-test.sh
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok   $*"; }

ev() {
	nix eval --impure --json --expr "
	let
	  flake = builtins.getFlake \"path:$here\";
	  pkgs = flake.inputs.nixpkgs.legacyPackages.x86_64-linux;
	  lib = pkgs.lib;
	  stub = { lib, ... }: {
	    options = {
	      home.username = lib.mkOption { type = lib.types.str; default = \"sample\"; };
	      home.homeDirectory = lib.mkOption { type = lib.types.str; default = \"/home/sample\"; };
	      home.packages = lib.mkOption { type = lib.types.listOf lib.types.package; default = [ ]; };
	      home.file = lib.mkOption { type = lib.types.attrsOf lib.types.attrs; default = { }; };
	      home.activation = lib.mkOption { type = lib.types.attrsOf lib.types.anything; default = { }; };
	      xdg.configFile = lib.mkOption { type = lib.types.attrsOf lib.types.attrs; default = { }; };
	      systemd.user.services = lib.mkOption { type = lib.types.attrsOf lib.types.attrs; default = { }; };
	      systemd.user.paths = lib.mkOption { type = lib.types.attrsOf lib.types.attrs; default = { }; };
	      systemd.user.sockets = lib.mkOption { type = lib.types.attrsOf lib.types.attrs; default = { }; };
	      nix.settings = lib.mkOption { type = lib.types.attrsOf lib.types.anything; default = { }; };
	      systemd.user.timers = lib.mkOption { type = lib.types.attrsOf lib.types.attrs; default = { }; };
	      systemd.user.tmpfiles.rules = lib.mkOption { type = lib.types.listOf lib.types.str; default = [ ]; };
	      systemd.user.systemctlPath = lib.mkOption { type = lib.types.str; default = \"/bin/systemctl\"; };
	      lib = lib.mkOption { type = lib.types.attrs; default = { }; };
	      programs.nushell.extraConfig = lib.mkOption { type = lib.types.lines; default = \"\"; };
	      warnings = lib.mkOption { type = lib.types.listOf lib.types.str; default = [ ]; };
	      assertions = lib.mkOption { type = lib.types.listOf lib.types.anything; default = [ ]; };
	    };
	    config.lib.file.mkOutOfStoreSymlink = p: { outOfStore = p; };
	  };
	  hmLib = lib // { hm.dag.entryAfter = after: data: { inherit after data; }; hm.dag.entryBetween = before: after: data: { inherit before after data; }; };
	  eval = lib.evalModules {
	    specialArgs = { inherit pkgs; lib = hmLib; };
	    modules = [ stub flake.homeManagerModules.default { programs.${3:-neomoon} = { enable = true; $1 }; } ];
	  };
	in $2" 2>&1
}

out=$(ev 'cpuset = "1-2"; memory = "12g"; roles = [ "mechanic" ]; ports = [ { host = 80; container = 80; } ]; autoFollow.dotfiles = "o/d";' \
	'{ cfg = builtins.fromJSON eval.config.xdg.configFile."claude/config.json".text;
	   pin = builtins.fromJSON eval.config.xdg.configFile."neomoon/pin".text;
	   af = builtins.fromJSON eval.config.xdg.configFile."neomoon/autofollow".text;
	   host = eval.config.systemd.user.services.neomoon-host.Service.ExecStart;
	   env = eval.config.systemd.user.services.neomoon-host.Service.Environment;
	   conflicts = map (u: u.Unit.Conflicts) [ eval.config.systemd.user.services.neomoon-host
	     eval.config.systemd.user.services.neom-follow eval.config.systemd.user.timers.neom-follow ];
	   units = builtins.attrNames eval.config.systemd.user.services ++ builtins.attrNames eval.config.systemd.user.timers;
	   timer = eval.config.systemd.user.timers.neom-follow.Timer.OnUnitActiveSec; }') || fail "module does not evaluate: $out"
echo "$out" | grep -q '"cpuset":"1-2"' || fail "host config lacks cpuset: $out"
echo "$out" | grep -q '"memory":"12g"' || fail "host config lacks memory: $out"
echo "$out" | grep -q '"roles":\["mechanic"\]' || fail "host config lacks roles: $out"
echo "$out" | grep -q '"user":"sample"' || fail "host config lacks the default user: $out"
echo "$out" | grep -q '"dotfiles":"o/d"' || fail "autofollow marker lacks dotfiles: $out"
echo "$out" | grep -q '"timer":"1h"' || fail "auto-follow timer missing: $out"
echo "$out" | grep -q 'neomoon-host-run"' || fail "host service ExecStart: $out"
ok "default module evaluates with sample options"
# Reading commands between hosts (docs/remote-run.md): the unit and its config only with a host named
run=$(ev 'hosts.desktop = { id = lib.concatStrings (lib.genList (_: "ab") 32); read = true; };' \
	'{ hosts = builtins.fromJSON eval.config.xdg.configFile."neomoon/hosts.json".text;
	   run = eval.config.systemd.user.services.neomoon-run.Service.ExecStart; }') || fail "hosts do not evaluate: $run"
echo "$run" | grep -q '"desktop":{"commits":false,"devices":false,"id":"abab[ab]*","messages":false,"read":true,"sessions":false,"words":false}' || fail "hosts.json: $run"
echo "$run" | grep -q 'bin/neomoon-run"' || fail "neomoon-run unit: $run"
run=$(ev '' '{ run = eval.config.systemd.user.services ? neomoon-run; file = eval.config.xdg.configFile ? "neomoon/hosts.json"; }') || fail "$run"
echo "$run" | grep -q '"run":true' && fail "neomoon-run without a host: $run"
ok "neomoon-run is there only with a host named"
# Packages of the other hosts (docs/host-packages.md): root's Nix, by the NixOS module, is told the same as the user's
run=$(ev 'hosts = { b = { id = lib.concatStrings (lib.genList (_: "ab") 32); packages = true; }; a = { id = lib.concatStrings (lib.genList (_: "cd") 32); read = true; }; };' \
	'let nixos = lib.evalModules { specialArgs = { inherit pkgs; }; modules = [ flake.nixosModules.default
	       { options.nix.settings = lib.mkOption { type = lib.types.attrsOf lib.types.anything; default = { }; };
	         config.programs.neomoon = { inherit (eval.config.programs.neomoon) hosts; }; } ]; };
	   in { user = eval.config.nix.settings; same = nixos.config.nix.settings == eval.config.nix.settings; }') || fail "packages: $run"
echo "$run" | grep -q '"extra-substituters":\["http://b.localhost:5180?priority=30[^"]*"\]' || fail "the other host is no substituter: $run"
echo "$run" | grep -q '"extra-trusted-public-keys":\["neomoon-abababab:q6urq6[^"]*="\]' || fail "the other host's key is not trusted: $run"
echo "$run" | grep -q '"same":true' || fail "the NixOS module sets something else than the home-manager one: $run"
ok "hosts with packages are substituters, for the user and with the NixOS module for root"
# podman's first call after a boot needs the setuid newuidmap, not the plain one of the system's profile
echo "$out" | grep -q '"PATH=[^"]*:/run/wrappers/bin:[^"]*/run/current-system/sw/bin:' || fail "host service PATH: the setuid wrappers do not come first: $out"
ok "the host service finds the setuid wrappers before the system's profile"
echo "$out" | grep -q '"conflicts":\[\["homun-host.service"\],\["homun-follow.service"\],\["homun-follow.timer"\]\]' \
	|| fail "the units do not conflict with their old names: $out"
echo "$out" | grep -q '"units":\["neom-follow","neomoon-clean","neomoon-host","neomoon-pueue","neomoon-v2-trial","neom-follow","neomoon-clean"\]' || fail "units other than neomoon-host, neom-follow, the daily clean and 2.0's: $out"
echo "$out" | grep -q '"allow"' && fail "the host config says allow without the option: $out"
ok "neomoon-host and neom-follow conflict with the units' old names"

out=$(ev '' '{ svc = eval.config.systemd.user.services.neomoon-clean.Service;
	   timer = eval.config.systemd.user.timers.neomoon-clean;
	   scratch = eval.config.systemd.user.tmpfiles.rules; }') || fail "the daily clean: $out"
echo "$out" | grep -q '"ExecStart":"/nix/store/[^"]*/bin/python3 -I /nix/store/[^"]*-claude-disk-hygiene clean --apply"' || fail "the daily clean runs something else: $out"
echo "$out" | grep -q '"Nice":19' || fail "the daily clean is not niced: $out"
echo "$out" | grep -q '"IOSchedulingClass":"idle"' || fail "the daily clean has no idle IO: $out"
echo "$out" | grep -q '"OnCalendar":"daily","Persistent":true' || fail "the daily clean is not daily and persistent: $out"
echo "$out" | grep -q '"WantedBy":\["timers.target"\]' || fail "the daily clean's timer is not started: $out"
echo "$out" | grep -q '"scratch":\["e /home/sample/claude/.build/in - - - 14d"\]' || fail "scratch is not aged out: $out"
out=$(ev 'cleanup.enable = false;' 'builtins.attrNames eval.config.systemd.user.services ++ builtins.attrNames eval.config.systemd.user.timers') || fail "cleanup off: $out"
echo "$out" | grep -q neomoon-clean && fail "cleanup.enable = false still declares the clean: $out"
out=$(ev 'cleanup.enable = false;' 'eval.config.systemd.user.tmpfiles.rules') || fail "cleanup off: $out"
echo "$out" | grep -q build && fail "cleanup.enable = false still ages scratch out: $out"
ok "the daily clean is a persistent, niced user timer, on by default and off with cleanup.enable"

out=$(ev 'fromStore = true; autoFollow.dotfiles = "o/d";' \
	'{ svc = eval.config.systemd.user.services.neomoon-host.Service;
	   files = builtins.attrNames eval.config.xdg.configFile;
	   bins = builtins.attrNames eval.config.home.file;
	   pkgs = map (p: p.name) eval.config.home.packages;
	   units = builtins.attrNames eval.config.systemd.user.services ++ builtins.attrNames eval.config.systemd.user.timers; }') || fail "fromStore: $out"
echo "$out" | grep -q '"ExecStart":"/nix/store/[^"]*-neom/bin/neom host run"' || fail "fromStore: the host service does not run the store neom: $out"
echo "$out" | grep -q ExecStartPre && fail "fromStore: the host service still prepares a clone: $out"
echo "$out" | grep -q '"neomoon/pin"' && fail "fromStore: a pin is written: $out"
echo "$out" | grep -q 'autofollow' && fail "fromStore: auto-follow is on: $out"
echo "$out" | grep -q 'neom-follow' && fail "fromStore: the follow timer exists: $out"
echo "$out" | grep -q '"bins":\[\]' || fail "fromStore: the clone launchers are still linked: $out"
echo "$out" | grep -q '"pkgs":\[[^]]*"neom"' || fail "fromStore: neom is not installed: $out"
ok "fromStore runs the store package as neom and as the host service: no clone, pin, auto-follow or launcher link"

out=$(ev 'allow = true;' '{ ask = eval.config.systemd.user.services.neomoon-ask.Service.ExecStart;
	   sign = eval.config.systemd.user.services.neomoon-sign.Service;
	   on = eval.config.systemd.user.services.neomoon-sign.Install.WantedBy;
	   cfg = builtins.fromJSON eval.config.xdg.configFile."claude/config.json".text; }') || fail "the units of an allow: $out"
echo "$out" | grep -q '"allow":true' || fail "allow = true does not reach the host config: $out"
echo "$out" | grep -q '"ask":"/nix/store/[^"]*/bin/neomoon-askd %t/neomoon-ask/ask.sock"' || fail "askd does not listen in its own runtime directory: $out"
echo "$out" | grep -q '/bin/neomoon-sign watch"' || fail "the signer does not watch: $out"
echo "$out" | grep -q '"RestartPreventExitStatus":"2 3 4"' || fail "a signer that refused would be started again: $out"
echo "$out" | grep -q '"on":\["graphical-session.target"\]' || fail "the signer is not part of the graphical session: $out"
ok "allow = true installs askd and the signer as user units and sets the host config key; the default leaves them out"

out=$(ev 'claudeSettings.mechanic.permissions.allow = [ "Read" ]; roleSettings.mechanic.name = "M";' \
	'{ s = eval.config.xdg.configFile."neomoon/claude/mechanic/settings.json".text; r = eval.config.xdg.configFile."neomoon/roles/mechanic.json".text; }') || fail "claudeSettings: $out"
[ "$(echo "$out" | tail -n 1 | jq -r '.s, .r' | tr '\n' ' ')" = '{"permissions":{"allow":["Read"]}} {"name":"M"} ' ] || fail "claudeSettings: $out"
ok "claudeSettings writes a role's settings file beside its role file"

out=$(ev 'localModel.enable = true;' 'map (a: a.message) (lib.filter (a: !a.assertion) eval.config.assertions)') || fail "localModel: $out"
echo "$out" | grep -q 'localModel.*programs.neomoon.hostServices' || fail "the removed localModel does not say what to use: $out"
ok "the removed localModel option says to use hostServices"

out=$(ev '' 'builtins.fromJSON eval.config.xdg.configFile."claude/config.json".text') || fail "default config: $out"
echo "$out" | grep -q '"games"' && fail "games written while off: $out"

out=$(ev 'games = { enable = true; deny = [ "a.exe" ]; };' 'builtins.fromJSON (builtins.unsafeDiscardStringContext eval.config.xdg.configFile."claude/config.json".text)') || fail "games: $out"
echo "$out" | grep -q '"games":{"allow":\[\],"arrpc":"/nix/store/[^"]*/src","deny":\["a.exe"\],"node":"/nix/store/[^"]*/bin/node"}' || fail "host config lacks games: $out"
ok "games.enable writes the games key with the programs the look needs; off leaves it out"

out=$(ev 'hostServices.tool = { unit = "tool.target"; port = 9001; }; hostServices.quiet.unit = "quiet.service";' 'builtins.fromJSON eval.config.xdg.configFile."claude/config.json".text') || fail "hostServices: $out"
echo "$out" | grep -q '"host_services":{"quiet":{"unit":"quiet.service"},"tool":{"port":9001,"unit":"tool.target"}}' || fail "host config lacks host_services: $out"
echo "$out" | grep -q '"ports":\[{"container":9001,"from":"host","host":9001[^]{]*}\]' || fail "a host service's port is not a relay from the host: $out"
ok "hostServices writes the units and a relay from the host for each port"

out=$(ev 'board.enable = true;' '{ cfg = builtins.fromJSON eval.config.xdg.configFile."claude/config.json".text;
	   listen = eval.config.systemd.user.sockets.neomoon-board.Socket.ListenStream; }') || fail "board: $out"
echo "$out" | grep -q '"host_services":{"board":{"port":6421,"unit":"neomoon-board.service"}}' || fail "the board is no host service: $out"
echo "$out" | grep -q '"listen":\["127.0.0.1:6421","/home/sample/claude/.services/proxy/fwd/all/board.sock"\]' || fail "the board is open to more than this host: $out"
ok "board.enable serves the board on the loopback and gives the roles its port; off by default"

out=$(ev 'pages.enable = true;' 'eval.config.systemd.user.sockets.neomoon-pages.Socket.ListenStream') || fail "pages: $out"
echo "$out" | grep -q '\["127.0.0.1:6422","/home/sample/claude/.services/proxy/fwd/all/pages.sock"\]' || fail "the pages are open to more than this host: $out"
ok "pages.enable serves the designs on the loopback and to paired devices alone"

out=$(ev 'autoFollow.enable = false;' 'builtins.attrNames eval.config.xdg.configFile') || fail "autoFollow off: $out"
echo "$out" | grep -q autofollow && fail "autoFollow.enable = false still writes the marker: $out"
ok "autoFollow.enable = false drops the marker"

out=$(ev 'config = "/x/doom"; neomacs = true;' 'builtins.fromJSON eval.config.xdg.configFile."claude/config.json".text') || fail "neomoon options: $out"
echo "$out" | grep -q '"neomoon":{"config":"/x/doom","neomacs":true}' || fail "host config lacks the neomoon key: $out"
ok "config and neomacs become the neomoon key"

out=$(ev 'neomacs = false;' 'builtins.fromJSON eval.config.xdg.configFile."claude/config.json".text') || fail "neomacs false: $out"
echo "$out" | grep -q '"neomoon":{"neomacs":false}' || fail "neomacs = false does not reach the host config: $out"
ok "neomacs = false reaches the host config"
cfgjson='eval.config.xdg.configFile."claude/config.json".text'
ev 'manager = false;' "$cfgjson" | grep -qF '\"manager\":false' || fail "manager = false is not in the host config: $(ev 'manager = false;' "$cfgjson")"
! ev '' "$cfgjson" | grep -qF '\"manager\"' || fail "the host config names the manager by default"
ok "manager = false reaches the host config; by default nothing is written"

out=$(ev 'neomacsPackage = pkgs.hello; neomacsCache = { url = "https://c.example"; publicKey = "c-1:K"; };' 'builtins.fromJSON eval.config.xdg.configFile."claude/config.json".text') || fail "neomacsPackage: $out"
echo "$out" | grep -q '"neomacs_cache":{"key":"c-1:K","url":"https://c.example"}' || fail "neomacsCache does not reach the host config: $out"
echo "$out" | grep -q '"neomacs_store":"/nix/store/[a-z0-9]*-hello-' || fail "neomacsPackage does not reach the host config as a store path: $out"
ok "neomacsPackage and neomacsCache reach the host config"

# The packages of 2.0's editor (nix/editor.nix): a switch builds the Neomacs in them, unlike the path in the host config
out=$(ev 'neomacsPackage = pkgs.hello;' 'let set = eval.config.xdg.configFile."neomoon/editor".source; in
	builtins.hasAttr (builtins.unsafeDiscardStringContext pkgs.hello.drvPath) (builtins.getContext set.buildCommand)') || fail "neomoon/editor: $out"
[ "$(echo "$out" | tail -n 1)" = true ] || fail "the editor's packages do not depend on neomacsPackage: $out"
for off in 'neomacs = false;' 'v2Trial.enable = false;'; do
	out=$(ev "$off" 'eval.config.xdg.configFile ? "neomoon/editor"') || fail "$off $out"
	[ "$(echo "$out" | tail -n 1)" = false ] || fail "$off still links the editor's packages: $out"
done
ok "neomoon/editor depends on neomacsPackage, and is there only with neomacs and v2Trial on"

out=$(ev 'cockpit.config = "/y/doom";' 'builtins.fromJSON eval.config.xdg.configFile."claude/config.json".text' homun) || fail "old cockpit option: $out"
echo "$out" | grep -q '"neomoon":{"config":"/y/doom","neomacs":true}' || fail "the old cockpit.config option no longer reaches the host config: $out"
ok "the old programs.homun.cockpit.config option still works"

out=$(ev 'cpuset = "3-4"; mounts = [ { path = "/srv/x"; } ]; roleSettings.manager.name = "A"; autoFollow.dotfiles = "o/d";' \
	'{ cfg = builtins.fromJSON eval.config.xdg.configFile."claude/config.json".text;
	   role = eval.config.xdg.configFile."neomoon/roles/manager.json".text;
	   af = eval.config.programs.neomoon.autoFollow.dotfiles;
	   warnings = eval.config.warnings; }' homun) || fail "old programs.homun options: $out"
echo "$out" | grep -q '"cpuset":"3-4"' || fail "old cpuset does not reach the host config: $out"
echo "$out" | grep -q '/srv/x' || fail "old mounts do not reach the host config: $out"
echo "$out" | grep -q '\\"name\\":\\"A\\"' || fail "old roleSettings not written: $out"
echo "$out" | grep -q '"af":"o/d"' || fail "old autoFollow.dotfiles not renamed: $out"
echo "$out" | grep -q "programs.homun.cpuset' defined in .* has been renamed to .programs.neomoon.cpuset" || fail "no deprecation warning for programs.homun.cpuset: $out"
ok "the old programs.homun.* options still work, each with a deprecation warning"

for spec in 'homun|neomoon.config = "/z/doom"; neomoon.neomacs = true;' 'homun|cockpit.config = "/z/doom"; cockpit.neomacs = true;' 'neomoon|neomoon.config = "/z/doom"; neomoon.neomacs = true;'; do
	prog=${spec%%|*}; opts=${spec#*|}
	out=$(ev "$opts" '{ cfg = builtins.fromJSON eval.config.xdg.configFile."claude/config.json".text; warnings = eval.config.warnings; }' "$prog") || fail "$prog $opts: $out"
	echo "$out" | grep -q '"neomoon":{"config":"/z/doom","neomacs":true}' || fail "$prog $opts does not reach the host config: $out"
	[ "$(echo "$out" | grep -o "renamed to .programs.neomoon.\(config\|neomacs\)'" | wc -l)" = 2 ] || fail "$prog $opts: expected one warning per option: $out"
done
ok "the doubled and old homun and cockpit paths reach config and neomacs, one warning each"

screen='builtins.fromJSON eval.config.xdg.configFile."neomoon/screen.json".text'
out=$(ev 'screen.slots.stable.roles = [ "manager" "mechanic" ]; screen.slots.scratch = { }; screen.settings.reduced-motion = true;' "$screen") || fail "screen: $out"
echo "$out" | grep -q '"code":"good","container":"claude-emacs","id":"a","name":"stable","roles":\["manager","mechanic"\]' || fail "stable loses its code or its roles: $out"
echo "$out" | grep -q '"code":"live","container":"claude-emacs-scratch","id":"scratch","name":"scratch","roles":\["manager"\],"service":"claude-neomacs-scratch"' || fail "an added slot is not derived from its name: $out"
echo "$out" | grep -q '"settings":{"reduced-motion":true}' || fail "settings do not reach screen.json: $out"
for bad in 'slots."../x" = { };' 'slots.b = { };' 'slots.Up = { };' 'slots.dev.code = "promoted";' 'settings.op-ack-wait = 1;' 'overridable = [ "roles" ];'; do
	out=$(ev "screen.$bad" "$screen") && fail "screen.$bad is accepted: $out"
done
ok "screen.slots, settings and overridable render screen.json; bad ones are refused"

out=$(ev 'remote.gateway.enable = true; remote.iroh.enable = true;' 'builtins.fromJSON eval.config.xdg.configFile."claude/config.json".text') || fail "remote: $out"
echo "$out" | grep -q '"remote":{"gateway":true,"iroh":true}' || fail "remote.gateway and remote.iroh do not reach the host config: $out"
out=$(ev 'remote.iroh.enable = true;' 'builtins.fromJSON eval.config.xdg.configFile."claude/config.json".text') || fail "remote.iroh: $out"
echo "$out" | grep -q '"remote":{"iroh":true}' || fail "remote.iroh alone: $out"
out=$(ev 'remote.iroh = { enable = true; port = 47614; };' 'builtins.fromJSON eval.config.xdg.configFile."claude/config.json".text') || fail "remote.iroh.port: $out"
echo "$out" | grep -q '"remote":{"iroh":true,"iroh_port":47614}' || fail "remote.iroh.port does not reach the host config: $out"
out=$(ev 'remote.iroh.port = 70000;' 'builtins.fromJSON eval.config.xdg.configFile."claude/config.json".text') && fail "a remote.iroh.port out of range is accepted: $out"
out=$(ev '' 'builtins.fromJSON eval.config.xdg.configFile."claude/config.json".text') || fail "default remote: $out"
echo "$out" | grep -q '"remote"' && fail "the default writes a remote key, which would override hand-set markers: $out"
ok "remote.gateway.enable, remote.iroh.enable and remote.iroh.port become the remote key; the defaults write nothing"

out=$(ev 'remote.apk.enable = true;' '{ cfg = builtins.fromJSON eval.config.xdg.configFile."claude/config.json".text;
	   svc = eval.config.systemd.user.services.neomoon-apk;
	   script = builtins.readFile eval.config.systemd.user.services.neomoon-apk.Service.ExecStart;
	   act = eval.config.home.activation.neomoonApk.data; }') || fail "remote.apk: $out"
echo "$out" | grep -q '"remote":{"apk":{"app_id":"net.dsktd.neomoon","app_name":"Neomoon"}}' || fail "remote.apk does not reach the host config: $out"
echo "$out" | grep -q '"Type":"oneshot"' || fail "neomoon-apk is not a oneshot: $out"
echo "$out" | grep -q '"Install"' && fail "neomoon-apk starts at boot: $out"
echo "$out" | grep -q "'path:/nix/store/[a-z0-9]*-source#android' -c bash /nix/store/[a-z0-9]*-source/container/android/build.sh" || fail "neomoon-apk does not run build.sh in the store source's dev shell: $out"
echo "$out" | grep -q "NEOMOON_APK_OUT=\\\\\"\$out\\\\\"" || fail "neomoon-apk sets no NEOMOON_APK_OUT: $out"
echo "$out" | grep -q "cache=/home/sample/.cache/neomoon-apk" || fail "neomoon-apk does not build into its host-only directory: $out"
echo "$out" | grep -q "apk-publish.py /home/sample/claude .services/neomoon-gateway/apk" || fail "neomoon-apk does not publish into the gateway's apk/ through apk-publish.py: $out"
echo "$out" | grep -q 'claude/.services[^ ]*/build.log\|>"/home/sample/claude' && fail "neomoon-apk writes into ~/claude by itself: $out"
echo "$out" | grep -q 'state=/home/sample/.local/state/neomoon/apk' || fail "the stamps are not in the host's state directory: $out"
echo "$out" | grep -q "ks=/home/sample/.local/state/neomoon/apk/net.dsktd.neomoon.keystore" || fail "the default keystore is not per app id in the state directory: $out"
echo "$out" | grep -q 'code=[0-9][0-9]*' || fail "neomoon-apk takes no version code from the flake: $out"
echo "$out" | grep -q 'code=$((last + 1))' || fail "the version code does not rise above the last build of the app id: $out"
echo "$out" | grep -q 'PATH=/nix/store/[a-z0-9]*-nix-[^"]*/bin:' || fail "neomoon-apk has no nix on PATH: $out"
echo "$out" | grep -q 'build.log' || fail "neomoon-apk writes no log: $out"
echo "$out" | grep -q 'apk_state=/home/sample/.local/state/neomoon/apk' || fail "activation does not read the stamp from the state directory: $out"
echo "$out" | grep -q 'apk_state/built-from\\" 2>/dev/null)\\" != [0-9a-f]\{64\}' || fail "activation does not compare the stamp: $out"
echo "$out" | grep -q 'user $verb neomoon-apk.service' || fail "activation does not wait for the unit: $out"
stamp=$(echo "$out" | grep -o '!= [0-9a-f]\{64\}' | head -1)
ok "remote.apk.enable: the oneshot neomoon-apk builds the store source into the gateway's apk/, started by a changed stamp"

out=$(ev 'remote.apk = { enable = true; appId = "net.example.neomoon.laptop"; appName = "Neomoon (laptop)"; keystoreFile = "/k/ks"; };' \
	'{ script = builtins.readFile eval.config.systemd.user.services.neomoon-apk.Service.ExecStart;
	   act = eval.config.home.activation.neomoonApk.data;
	   cfg = builtins.fromJSON eval.config.xdg.configFile."claude/config.json".text; }') || fail "remote.apk options: $out"
echo "$out" | grep -q "APP_ID=net.example.neomoon.laptop APP_NAME='Neomoon (laptop)'" || fail "appId and appName do not reach build.sh: $out"
echo "$out" | grep -q 'ks=/k/ks' || fail "keystoreFile is not used: $out"
echo "$out" | grep -q '"app_id":"net.example.neomoon.laptop"' || fail "appId does not reach the host config: $out"
echo "$out" | grep -q -- "$stamp" && fail "the stamp does not change with appId, appName and keystore: $out"
ok "appId, appName and keystoreFile reach build.sh and the host config, and change the stamp"

out=$(ev 'remote.apk = { enable = true; appId = "bad id"; };' 'eval.config.systemd.user.services.neomoon-apk.Service.ExecStart') && fail "an appId that is no package name is accepted: $out"
out=$(ev 'remote.apk = { enable = true; appName = "a&b"; };' 'eval.config.systemd.user.services.neomoon-apk.Service.ExecStart') && fail "an appName with & is accepted: $out"
out=$(ev 'remote.apk = { enable = true; appName = "a\nb"; };' 'eval.config.systemd.user.services.neomoon-apk.Service.ExecStart') && fail "an appName with a newline is accepted: $out"
out=$(ev 'remote.apk.enable = true; units = false;' '{ units = builtins.attrNames eval.config.systemd.user.services; act = builtins.attrNames eval.config.home.activation; warnings = eval.config.warnings; }') || fail "apk without units: $out"
echo "$out" | grep -q 'units = false: the APK unit neomoon-apk is not installed' || fail "apk.enable with units = false gives no warning: $out"
echo "$out" | grep -q '"units":\[[^]]*neomoon-apk' && fail "units = false still declares neomoon-apk: $out"
echo "$out" | grep -q '"act":\[[^]]*neomoonApk' && fail "units = false still starts neomoon-apk: $out"
out=$(ev '' '{ units = builtins.attrNames eval.config.systemd.user.services; act = builtins.attrNames eval.config.home.activation; }') || fail "default apk: $out"
echo "$out" | grep -q -i 'neomoon-\?apk' && fail "the default declares the APK unit: $out"
out=$(ev 'remote.apk = { enable = true; keystoreFile = "/k/a'"'"'b"; };' 'eval.config.systemd.user.services.neomoon-apk.Service.ExecStart') && fail "a keystoreFile with a quote is accepted: $out"
out=$(ev 'remote.apk = { enable = true; keystoreFile = "/k/a b"; };' 'eval.config.systemd.user.services.neomoon-apk.Service.ExecStart') || fail "a keystoreFile with a space is refused: $out"
ok "remote.apk: bad ids and labels refused; no unit without units or by default"
