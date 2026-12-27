# screen.json, the one declaration of the editor's slots and settings: the shipped one
# (container/screen.json) with programs.neomoon.screen over it. A switch writes it and every
# container mounts it read-only; a host without the module runs on the shipped file.
{ lib }:
let
  shipped = builtins.fromJSON (builtins.readFile ../container/screen.json);
  shippedSlots = lib.listToAttrs (map (s: lib.nameValuePair s.name s) shipped.slots);
  # beside every word of a shipped slot: the last ones are entries of .services/editor/
  reserved = lib.concatMap (s: [ s.name s.id s.bus ] ++ (s.aliases or [ ])) shipped.slots
    ++ [ "gnu" "all" "live" "editor" "emacs" "none" "active" "good" "log" "servers" "use" ];
  slotType = lib.types.submodule ({ name, ... }: {
    options = {
      code = lib.mkOption {
        type = lib.types.enum [ "good" "live" ];
        default = shippedSlots.${name}.code or "live";
        description = "live: takes every live reload. good: runs the known-good checkout and takes promotes.";
      };
      roles = lib.mkOption {
        type = lib.types.listOf (lib.types.strMatching "[a-z0-9][a-z0-9-]*");
        default = shippedSlots.${name}.roles or [ "manager" ];
        description = "Roles the slot follows, from its next start. Without the manager's session the role in its place stands for `manager`.";
      };
    };
  });
  render = cfg:
    let
      added = lib.filter (name: !(shippedSlots ? ${name})) (lib.attrNames cfg.slots);
      bad = lib.filter (name: builtins.match "[a-z]([a-z0-9-]{0,22}[a-z0-9])?" name == null || lib.elem name reserved) added;
      # a shipped slot the host says nothing about keeps its shipped code and roles
      slot = name:
        let
          base = shippedSlots.${name} or {
            inherit name;
            id = name;
            service = "claude-neomacs-${name}";
            bus = name;
            container = "claude-emacs-${name}";
          };
          own = cfg.slots.${name} or base;
        in
        base // { inherit (own) code roles; };
      unknown = lib.subtractLists shipped.overridable (lib.attrNames cfg.settings);
    in
    if bad != [ ] then
      throw "programs.neomoon.screen.slots: not a slot name, or a taken one: ${lib.concatStringsSep ", " bad}"
    else if unknown != [ ] then
      throw "programs.neomoon.screen.settings: not a look-and-feel setting: ${lib.concatStringsSep ", " unknown}"
    else builtins.toJSON {
      # the shipped slots first: the first is the default of `editor/use`
      slots = map slot (map (s: s.name) shipped.slots ++ added);
      apps_disabled = cfg.apps.disabled;
      inherit (cfg) settings overridable;
    };
in
{
  inherit render;
  options = {
    slots = lib.mkOption {
      type = lib.types.attrsOf slotType;
      default = { };
      example = lib.literalExpression ''{ stable.roles = [ "manager" "mechanic" ]; scratch = { }; }'';
      description = "The editor's slots, one daemon and container each (docs/emacs-next.md). stable and dev are always there; another name adds a slot (claude-neomacs-<name>, claude-emacs-<name>).";
    };
    apps.disabled = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Editor apps that are not loaded in any slot (the features of container/emacs-next/apps).";
    };
    settings = lib.mkOption {
      type = lib.types.attrsOf (lib.types.oneOf [ lib.types.bool lib.types.int lib.types.float lib.types.str (lib.types.listOf lib.types.str) ]);
      default = { };
      example = { reduced-motion = true; presence-flight-speed = 1.5; edit-line-numbers = "visual"; };
      description = "Defaults of the look-and-feel settings, by the variable's name without `neomoon-`. false is off.";
    };
    overridable = lib.mkOption {
      type = lib.types.listOf (lib.types.enum shipped.overridable);
      default = shipped.overridable;
      description = "The settings a slot's settings page can change at run time; the others stay at `settings`.";
    };
  };
}
