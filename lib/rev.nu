# The launcher's own revision: what the image record, staleness, `neom --version`, `host show` and the
# status line compare. The Nix package (flake.nix, packages.default) runs from the store, where there
# is no git: its wrapper exports NEOMOON_REV (the flake's rev, or nar-<12 of its narHash> for a tree
# with no commit). A checkout asks git. "" when neither can say.

const ROOT = path self | path dirname | path dirname

export def main []: nothing -> string {
    let set = $env.NEOMOON_REV? | default "" | str trim
    if $set != "" { return $set }
    let r = ^git -C $ROOT rev-parse HEAD | complete
    if $r.exit_code == 0 { $r.stdout | str trim } else { "" }
}
