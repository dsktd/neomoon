# bin/neom-games.mjs against the arRPC of nixpkgs: `nix build .#checks.x86_64-linux.games`. The processes
# are greps on an empty pipe under a game's name, in the build sandbox, which has a /proc of its own.
pkgs:
let
  scan = "${pkgs.nodejs}/bin/node ${../bin/neom-games.mjs} ${pkgs.arrpc}/lib/node_modules/arrpc/src";
in
pkgs.runCommand "neomoon-games-check" { nativeBuildInputs = [ pkgs.jq ]; } ''
  mkfifo never
  as() { bash -c 'exec -a "$1" grep x never' _ "$1" & pid=$!; sleep 0.3; }
  want() { # <what> <running> <the lists>
    got=$(${scan} "$3")
    echo "$1: $got" | tee -a $out
    [ "$(jq -r .running <<<"$got")" = "$2" ] || { echo "$1: want $2"; exit 1; }
  }
  want "no game" false '{}'

  as 'Z:\home\me\Games\World of Warcraft\_retail_\Wow.exe'
  want "a Wine path" true '{}'
  want "denied" false '{"deny":["wow.exe"]}'
  want "deny wins over allow" false '{"allow":["Wow.exe"],"deny":["Wow.exe"]}'
  kill $pid; wait $pid || true
  want "after the game" false '{}'

  as mygame
  want "not on the list" false '{}'
  want "allowed" true '{"allow":["MyGame"]}'
  kill $pid
''
