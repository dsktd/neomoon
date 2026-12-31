# What 2.0's editor runs with, as one package: Neomacs, its Emacs packages, grammars and fonts, and the GPU's
# drivers. ./neomoon.nix links it into the home (docs/operating.md, "The editor's packages").
self:
{
  pkgs,
  # null: the pin that the editor's container builds too
  neomacs ? null,
}:
let
  inherit (pkgs) lib;
  inherit (pkgs.stdenv.hostPlatform) system;
  # by its own lock, which is that of the container's editors
  packages =
    (builtins.getFlake "path:${builtins.unsafeDiscardStringContext self.outPath}?dir=container/emacs&narHash=${self.narHash}")
    .packages.${system}.default;
  pin = lib.head (
    builtins.match ".*NEOMACS_FLAKE=([^#\n]+)#neomacs\n.*" (
      builtins.readFile ../container/services/claude-neomacs/env
    )
  );
in
pkgs.linkFarm "neomoon-editor" {
  neomacs = if neomacs != null then neomacs else (builtins.getFlake pin).packages.${system}.neomacs;
  inherit packages;
  # of the host's nixpkgs, as Neomacs is
  mesa = pkgs.mesa;
  vulkan-loader = lib.getLib pkgs.vulkan-loader;
  "fonts.conf" = pkgs.writeText "neomoon-editor-fonts.conf" ''
    <?xml version="1.0"?>
    <!DOCTYPE fontconfig SYSTEM "fonts.dtd">
    <fontconfig>
      <dir>${packages}/share/fonts</dir>
      <cachedir prefix="xdg">fontconfig</cachedir>
      <alias><family>monospace</family><prefer><family>JetBrains Mono</family><family>DejaVu Sans Mono</family></prefer></alias>
      <alias><family>sans-serif</family><prefer><family>DejaVu Sans</family></prefer></alias>
      <alias><family>serif</family><prefer><family>DejaVu Serif</family></prefer></alias>
      <alias><family>emoji</family><prefer><family>Noto Color Emoji</family></prefer></alias>
    </fontconfig>
  '';
}
