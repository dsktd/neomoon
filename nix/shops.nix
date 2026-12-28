# The hosts whose Nix store is read here (docs/host-packages.md), from programs.neomoon.hosts: the port of
# 127.0.0.1 each is at, and what Nix is told of them. For the home-manager module and the NixOS one alike.
{ lib, nix }:
hosts:
let
  shops = lib.filterAttrs (_: h: h.packages) hosts;
  ports = lib.listToAttrs (lib.imap0 (i: name: lib.nameValuePair name (5180 + i)) (lib.attrNames shops));
in
{
  inherit ports;
  settings = lib.mkIf (shops != { }) {
    # before cache.nixos.org (40): what a host nearby has is fetched from there. A name under .localhost is
    # this machine to curl, so that Nix says which host it copies from. One try: where neomoon-run does not
    # run (yet), nothing listens there, and each further try is a warning (an older Nix warns of the setting)
    extra-substituters = lib.mapAttrsToList (name: port: "http://${name}.localhost:${toString port}?priority=30"
      + lib.optionalString (lib.versionAtLeast nix.version "2.35.6") "&retry-attempts=1") ports;
    # a host that is off has nothing (neomoon-run says so): ask again soon after, not in an hour
    narinfo-cache-negative-ttl = 60;
    # a host's id in base64 is the key it signs with
    extra-trusted-public-keys = lib.mapAttrsToList (_: h:
      "neomoon-${lib.substring 0 8 h.id}:${builtins.convertHash { hash = h.id; hashAlgo = "sha256"; toHashFormat = "base64"; }}") shops;
    # a host that is off is no error: build it here
    fallback = true;
  };
}
