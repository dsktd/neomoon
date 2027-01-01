# fixes: 3e3fb69 roll: a kept editor is recorded on the image it runs
# The user restarted everything just as a roll began: the editor already ran the new image, the roll
# kept it (its plan was the same) and left the record on the old one.
const PODMAN = '#!/bin/sh
for a in "$@"; do case "$a" in --name=*) n=${a#--name=} ;; --label=claude.plan=*) l=${a#--label=claude.plan=} ;; name=*) n=$(printf %s "${a#name=}" | tr -d "^$") ;; claude-*) n=$a ;; esac; done
f=$FAKE_STATE/c-${n:-none}
case "$1 $*" in
    image*inspect*--format*) echo new ;;
    ps*) [ ! -e "$f" ] || echo "$n" ;;
    inspect*State.Status*) [ -e "$f" ] || exit 125; echo "running id-$(stat -c %i-%Y "$f")-$(wc -l < "$FAKE_STATE/runs") $(cat "$f")" ;;
    inspect*Labels*) cat "$f.plan" ;;
    inspect*.Mounts*) cat "$FAKE_STATE/src" ;;
    inspect*) [ -e "$f" ] || exit 125; echo "$FAKE_PID" ;;
    healthcheck*) [ -e "$f" ] ;;
    stop*|rm*) rm -f "$f" ;;
    untag*) echo "$*" >> "$FAKE_STATE/untags" ;;
    run*) echo "$n" >> "$FAKE_STATE/runs"
        printf %s "$l" > "$f.plan"
        echo new > "$f" ;;
esac
'

def main [root: path] {
    let root = $root | path expand
    let dir = mktemp -d
    let bin = $dir | path join bin
    let state = $dir | path join state
    let home = $dir | path join home
    let cfg = $home | path join .config claude
    let shared = $home | path join claude .services update
    let log = $state | path join runs
    mkdir $bin $state $cfg $shared ($dir | path join runtime) ($home | path join .local share claude claude) ($home | path join claude .services mechanic)
    mkdir ($home | path join .local share claude mechanic claude)
    for n in [pgrep pkill systemd-run systemctl git xdg-dbus-proxy claude-ns claude emacsclient] { ln -s ($root | path join tests fake) ($bin | path join $n) }
    $PODMAN | save ($bin | path join podman)
    chmod +x ($bin | path join podman)
    touch ($dir | path join runtime wayland-0)
    {roles: [mechanic]} | to json | save ($cfg | path join config.json)
    "rev1\n" | save ($shared | path join running-rev)
    let names = [claude-manager claude-emacs-b claude-emacs claude-mechanic]
    let env_ = {
        HOME: $home, XDG_CONFIG_HOME: ($home | path join .config), XDG_DATA_HOME: ($home | path join .local share)
        XDG_CACHE_HOME: ($dir | path join cache), XDG_STATE_HOME: ($dir | path join st), XDG_RUNTIME_DIR: ($dir | path join runtime)
        WAYLAND_DISPLAY: wayland-0, NEOMOON_CONTAINERENV: ($dir | path join no), NEOMOON_FLAKE: "1", NEOMOON_REV: rev1
        CLAUDE_PROXY_ADMIN: "127.0.0.1:2919", DBUS_SESSION_BUS_ADDRESS: "unix:path=/nonexistent/bus"
        PATH: ($env.PATH | prepend $bin), FAKE_LOG: ($dir | path join calls.log), FAKE_STATE: $state, FAKE_PID: ($nu.pid | into string)
        NEOMOON_GATE_SECONDS: "3", NEOMOON_GATE_POLL: "0", NEOMOON_ROLL_PAUSE: "0"
    }
    let update = {|mode|
        "" | save -f $log
        let r = with-env $env_ { ^timeout 50 nu ($root | path join bin claude-update) $mode force | complete }
        {code: $r.exit_code, runs: (open --raw $log | lines), out: $"($r.stdout)($r.stderr)"}
    }
    let go = {|| do $update recreate }
    # What a switch runs, here as one that goes on with a roll, with every container on the old image
    let switch = {||
        for n in $names { "old" | save -f ($state | path join $"c-($n)") }
        "rev1 1\n" | save -f ($cfg | path join sync-failed)
        do $update sync
    }
    let record = $cfg | path join images.json
    let editor = {|| open $record | get editor-a }
    let want = {|ok, what, r| if not $ok { let e = do $editor; rm -rf $dir; error make {msg: $"($what): code ($r.code), runs ($r.runs | str join ' '), record ($e | to json --raw)\n($r.out)"} } }
    let old = {current: {image: old, rev: rev0, time: 1, good: true}}

    $root | save ($state | path join src)
    for n in $names { "old" | save -f ($state | path join $"c-($n)") }
    let a = do $go
    do $want ($a.code == 0 and claude-emacs in $a.runs and (do $editor).current.image == new) "the first roll must recreate every role" $a

    open $record | upsert editor-a $old | to json | save -f $record
    let b = do $go
    let e = do $editor
    do $want ($b.code == 0 and claude-emacs not-in $b.runs and $e.current.image == new and $e.current.rev == rev1 and $e.current.good and $e.previous.image == old) "a kept editor on the new image must be recorded on it" $b

    open $record | upsert editor-a $old | to json | save -f $record
    "old" | save -f ($state | path join c-claude-emacs)
    let c = do $go
    do $want ($c.code == 0 and claude-emacs not-in $c.runs and (do $editor) == $old) "a kept editor on its old image must stay recorded on that" $c

    # From the Nix store each switch has another launcher directory. A promoted slot stays while only
    # the elisp it takes live differs, in use or not; the live slot is always recreated for it
    let tree = $dir | path join tree
    mkdir $tree ($home | path join claude .services editor good container emacs-next)
    for p in [container core bin managed-settings.json Containerfile seccomp.json] { cp -r ($root | path join $p) $tree }
    mkdir ($tree | path join tests)
    cp -r ($root | path join tests el) ($tree | path join tests)  # dev/neom-ert links there
    "\n;; older\n" | save -a ($tree | path join container emacs-next neomoon.el)
    $tree | save -f ($state | path join src)
    for used in [stable dev] {
        $used | save -f ($home | path join claude .services editor use)
        "old" | save -f ($state | path join c-claude-emacs)
        let d = do $go
        do $want ($d.code == 0 and claude-emacs not-in $d.runs and claude-emacs-b in $d.runs) $"with ($used) in use and only elisp changed, stable stays and dev is recreated" $d
    }
    "\n" | save -a ($tree | path join container emacs-container.sh)
    let e = do $go
    do $want ($e.code == 0 and claude-emacs in $e.runs) "a change the editor uses must recreate stable" $e
    do $want ("claude-manager" in $e.runs and claude-mechanic in $e.runs) "a recreate someone asked for must recreate every role" $e

    # A switch: the elisp, a plugin's version and the mechanic's own files are nothing to the manager
    rm -rf ($tree | path join container)
    cp -r ($root | path join container) $tree
    "\n;; older\n" | save -a ($tree | path join container emacs-next neomoon.el)
    let plugin = $tree | path join container channels neomoon .claude-plugin plugin.json
    open --raw $plugin | str replace -r '"version": *"[^"]*"' '"version": "0.0.1"' | save -f $plugin
    let f = do $switch
    do $want ($f.code == 0 and claude-manager not-in $f.runs and claude-mechanic not-in $f.runs and claude-emacs-b in $f.runs) "a switch must leave roles that use nothing of what changed" $f
    "\n" | save -a ($tree | path join container mechanic watch)
    let g = do $switch
    do $want ($g.code == 0 and claude-manager not-in $g.runs and claude-mechanic in $g.runs) "a change in the mechanic's directory must recreate the mechanic alone" $g
    "\n" | save -a ($tree | path join container start.sh)
    let h = do $switch
    do $want ($h.code == 0 and claude-manager in $h.runs and claude-mechanic in $h.runs) "a change every role uses must recreate them" $h
    {roles: [mechanic], memory: "4g"} | to json | save -f ($cfg | path join config.json)
    rm -rf ($tree | path join container)
    cp -r ($root | path join container) $tree
    let i = do $switch
    do $want ($i.code == 0 and claude-manager in $i.runs) "a changed plan must recreate the manager" $i
    # The host's own switch, not forced: a running stable editor waits for the user, and starts anew when asked
    "\n" | save -a ($tree | path join container emacs-container.sh)
    let waiting = {|| try { open ($shared | path join waiting.json) | get name } catch { [] } }
    for n in $names { "old" | save -f ($state | path join $"c-($n)") }
    "rev1 1\n" | save -f ($cfg | path join sync-failed)
    "" | save -f $log
    let s = with-env $env_ { ^timeout 50 nu ($root | path join bin claude-update) sync | complete }
    let s = {code: $s.exit_code, runs: (open --raw $log | lines), out: $"($s.stdout)($s.stderr)"}
    do $want ($s.code == 0 and claude-emacs not-in $s.runs and claude-emacs-b in $s.runs and (do $waiting) == [claude-emacs]) "a switch must leave a running stable editor and say that it waits" $s
    let t = do $go
    do $want ($t.code == 0 and claude-emacs in $t.runs and (do $waiting | is-empty)) "a recreate someone asked for must end the wait" $t
    # its container switched off: the roll goes on without it, and keeps no image for it
    mkdir ($home | path join .config neomoon roles)
    {session: {v2: true}, seat: {kind: none}} | to json | save ($home | path join .config neomoon roles mechanic.json)
    let h = do $go
    do $want ($h.code == 0 and claude-manager in $h.runs and claude-mechanic not-in $h.runs and mechanic not-in (open $record)) "a container that is switched off must be neither rolled nor recorded" $h
    # with the image alone podman would take the other roles' names off it too
    do $want ("untag claude:previous-mechanic claude:previous-mechanic" in (open --raw ($state | path join untags) | lines)) "only its own name may be taken off its previous image" $h
    rm -rf $dir
}
