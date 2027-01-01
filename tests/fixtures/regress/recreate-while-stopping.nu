# fixes: a3545e7 container restart: wait for a container that another restart is stopping
# A second restart had stopped the container a moment before: podman still held its name (state
# `stopping`, not listed by `podman ps`), the remove failed unseen and `podman run` hit the taken
# name. And when that other restart creates the container first, it is there before it runs.
const PODMAN = '#!/bin/sh
echo "podman $*" >> "$FAKE_LOG"
left() { n=$(cat "$FAKE_STATE/$1" 2>/dev/null || echo 0); [ "$n" -gt 0 ] && echo $((n - 1)) > "$FAKE_STATE/$1"; }
case "$1 $*" in
    ps*claude-emacs-b*) [ ! -e "$FAKE_STATE/up" ] || echo claude-emacs-b ;;
    inspect*State.Status*claude-emacs-b*)
        if [ -e "$FAKE_STATE/up" ]; then echo "running id image"
        elif left stopping; then echo "stopping id image"
        elif left created; then [ "$(cat "$FAKE_STATE/created")" -gt 0 ] || touch "$FAKE_STATE/up"; echo "created id image"
        else exit 125; fi ;;
    inspect*) exit 125 ;;
    rm*claude-emacs-b*) [ "$(cat "$FAKE_STATE/stopping" 2>/dev/null || echo 0)" -eq 0 ] ;;
    run*claude-emacs-b*)
        for f in stopping created; do
            [ "$(cat "$FAKE_STATE/$f" 2>/dev/null || echo 0)" -eq 0 ] || { echo "the container name is already in use" >&2; exit 125; }
        done
        touch "$FAKE_STATE/up" ;;
esac
'

def restart [root: path, busy: string]: nothing -> record {
    # the tree of a past revision has the word of then
    let recreate = if (open --raw ($root | path join run.nu) | str contains "main internal recreate") { [internal recreate] } else { [container restart] }
    let dir = mktemp -d
    let bin = $dir | path join bin
    let state = $dir | path join state
    let home = $dir | path join home
    mkdir $bin $state ($dir | path join runtime) ($home | path join .config claude)
    mkdir ($home | path join .local share claude claude) ($home | path join claude .services)
    for n in [pgrep systemd-run systemctl git xdg-dbus-proxy claude-ns claude-update claude emacsclient] {
        ln -s ($root | path join tests fake) ($bin | path join $n)
    }
    $PODMAN | save ($bin | path join podman)
    chmod +x ($bin | path join podman)
    touch ($dir | path join runtime wayland-0)
    "{}" | save ($home | path join .config claude config.json)
    "3" | save ($state | path join $busy)
    let r = with-env {
        HOME: $home, XDG_CONFIG_HOME: ($home | path join .config), XDG_DATA_HOME: ($dir | path join data)
        XDG_CACHE_HOME: ($dir | path join cache), XDG_RUNTIME_DIR: ($dir | path join runtime)
        WAYLAND_DISPLAY: wayland-0, NEOMOON_CONTAINERENV: ($dir | path join no), NEOMOON_FLAKE: "1"
        CLAUDE_PROXY_ADMIN: "127.0.0.1:2919", DBUS_SESSION_BUS_ADDRESS: "unix:path=/nonexistent/bus"
        PATH: ($env.PATH | prepend $bin), FAKE_LOG: ($dir | path join calls.log), FAKE_STATE: $state
    } {
        ^timeout 60 nu ($root | path join run.nu) ...$recreate editor-b --force | complete
    }
    let up = $state | path join up | path exists
    rm -rf $dir
    $r | insert up $up
}

def main [root: path] {
    let root = $root | path expand
    for busy in [stopping created] {
        let r = restart $root $busy
        if $r.exit_code != 0 or not $r.up { error make {msg: $"a container in state ($busy) failed the restart: ($r.stdout)($r.stderr)"} }
    }
}
