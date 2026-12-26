# dumbpipe for the public edge, the version nixpkgs has with one fix of upstream's (0.40): a connection attempt
# that cannot be accepted (a stray or malformed packet, which anyone can send) ended the listener, and with it
# every open connection of the public sites. Go back to the plain package once nixpkgs has 0.40.
{ rev }:
let
  pkgs = (builtins.getFlake "github:NixOS/nixpkgs/${rev}").legacyPackages.${builtins.currentSystem};
in
pkgs.dumbpipe.overrideAttrs (old: {
  postPatch = (old.postPatch or "") + ''
    sed -i '/let Ok(connecting) = incoming.accept() else {/{n;s/break;/continue;/}' src/main.rs
    test "$(grep -A1 'let Ok(connecting) = incoming.accept() else {' src/main.rs | grep -c 'continue;')" = 2
  '';
  doCheck = false;
})
