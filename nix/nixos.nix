# The NixOS module of Neomoon: `inputs.neomoon.nixosModules.default`. Only what the home-manager module
# (./neomoon.nix) cannot do as the user: builds as root (nixos-rebuild, nixos-install) ask the user's other
# hosts for packages too (docs/host-packages.md).
{ config, lib, pkgs, ... }:
{
  options.programs.neomoon.hosts = lib.mkOption {
    default = { };
    example = { desktop = { id = "<neomoon-run id>"; packages = true; }; };
    description = "The user's other hosts, the same set as the home-manager module's programs.neomoon.hosts: the ports go by the names in it. Only `id` and `packages` count here.";
    type = lib.types.attrsOf (lib.types.submodule {
      freeformType = lib.types.attrsOf lib.types.anything;
      options = {
        id = lib.mkOption {
          type = lib.types.strMatching "[0-9a-f]{64}";
          description = "That host's public key.";
        };
        packages = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether every build on this machine, root's included, fetches from that host what it has built with Nix. The home-manager module runs the link (`hosts.<name>.packages` there).";
        };
      };
    });
  };

  config.nix.settings = (import ./shops.nix { inherit lib; inherit (pkgs) nix; } config.programs.neomoon.hosts).settings;
}
