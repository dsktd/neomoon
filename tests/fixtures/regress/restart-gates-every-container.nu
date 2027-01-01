# A restart checks every container it recreates, an editor's too: a good one wakes nobody, a failed one
# is written down and handed to the mechanic once, and a mechanic that fails goes back to its last image.
# So does a role while no mechanic's session is up; one in 2.0 is up without its container.
const PODMAN = '#!/bin/sh
for a in "$@"; do case "$a" in --name=*) n=${a#--name=} ;; name=*) n=$(printf %s "${a#name=}" | tr -d "^$") ;; claude-*) n=$a ;; esac; done
f=$FAKE_STATE/c-${n:-none}
case "$1 $*" in
    image*exists*) exit 0 ;;
    image*inspect*--format*) echo new ;;
    ps*) [ ! -e "$f" ] || echo "$n" ;;
    inspect*State.Status*) [ -e "$f" ] || exit 125; echo "running id-$(stat -c %i "$f") $(cat "$f")" ;;
    inspect*Labels*) exit 125 ;;
    inspect*) [ -e "$f" ] || exit 125; echo "$FAKE_PID" ;;
    healthcheck*) [ -e "$f" ] && { [ ! -e "$FAKE_STATE/sick-$n" ] || [ "$(cat "$f")" = old ]; } ;;
    stop*|rm*) rm -f "$f" ;;
    run*) echo "$n ${NEOMOON_IMAGE:-new}" >> "$FAKE_STATE/runs"; echo "${NEOMOON_IMAGE:-new}" > "$f" ;;
esac
'

def main [root: path] {
    let root = $root | path expand
    # the tree of a past revision has the word of then
    let recreate = if (open --raw ($root | path join run.nu) | str contains "main internal recreate") { [internal recreate] } else { [container restart] }
    let dir = mktemp -d
    let bin = $dir | path join bin
    let state = $dir | path join state
    let home = $dir | path join home
    let cfg = $home | path join .config claude
    let shared = $home | path join claude .services update
    mkdir $bin $state $cfg $shared ($dir | path join runtime) ($home | path join .local share claude mechanic claude) ($home | path join .local share claude claude) ($home | path join claude .services mechanic)
    for n in [pgrep pkill systemd-run systemctl git xdg-dbus-proxy claude-ns claude emacsclient neomoond] { ln -s ($root | path join tests fake) ($bin | path join $n) }
    $PODMAN | save ($bin | path join podman)
    chmod +x ($bin | path join podman)
    touch ($dir | path join runtime wayland-0)
    {roles: [mechanic]} | to json | save ($cfg | path join config.json)
    let env_ = {
        HOME: $home, XDG_CONFIG_HOME: ($home | path join .config), XDG_DATA_HOME: ($home | path join .local share)
        XDG_CACHE_HOME: ($dir | path join cache), XDG_STATE_HOME: ($dir | path join st), XDG_RUNTIME_DIR: ($dir | path join runtime)
        WAYLAND_DISPLAY: wayland-0, NEOMOON_CONTAINERENV: ($dir | path join no), NEOMOON_FLAKE: "1", NEOMOON_REV: rev1, NEOMOOND: neomoond
        CLAUDE_PROXY_ADMIN: "127.0.0.1:2919", DBUS_SESSION_BUS_ADDRESS: "unix:path=/nonexistent/bus"
        PATH: ($env.PATH | prepend $bin), FAKE_LOG: ($dir | path join calls.log), FAKE_STATE: $state, FAKE_PID: ($nu.pid | into string)
        NEOMOON_GATE_SECONDS: "1", NEOMOON_GATE_POLL: "0"
    }
    let beat = $home | path join claude .services mechanic heartbeat
    touch $beat
    # Restart `role` while the containers in `sick` are unhealthy on every image but the old one, and `off` is none
    let go = {|role, sick, off|
        "" | save -f ($state | path join runs)
        for n in [claude-manager claude-emacs-b claude-emacs claude-mechanic] {
            "old" | save -f ($state | path join $"c-($n)")
            rm -f ($state | path join $"sick-($n)")
        }
        rm -f ($state | path join $"c-($off)")
        for n in $sick { touch ($state | path join $"sick-($n)") }
        let r = with-env $env_ { ^timeout 40 nu ($root | path join run.nu) ...$recreate $role --force | complete }
        {code: $r.exit_code, runs: (open --raw ($state | path join runs) | lines), out: $"($r.stdout)($r.stderr)"}
    }
    let asked = {|| try { open --raw $env_.FAKE_LOG | lines | where $it starts-with "neomoond msg send mechanic repair role-failed: " | length } catch { 0 } }
    let want = {|ok, what, r| if not $ok { rm -rf $dir; error make {msg: $"($what): code ($r.code), runs ($r.runs | str join ', '), asked (do $asked)\n($r.out)"} } }

    let a = do $go editor-b [] ""
    do $want ($a.code == 0 and $a.runs == ["claude-emacs-b new"] and (do $asked) == 0) "a good restart must wake nobody" $a

    let b = do $go editor-b [claude-emacs-b] ""
    do $want ($b.code == 1 and (do $asked) == 1 and ($shared | path join failed-editor-b.log | path exists)) "an editor that fails must reach the mechanic" $b

    let c = do $go manager [claude-manager] ""
    do $want ($c.code == 1 and $c.runs == ["claude-manager new"] and (do $asked) == 2) "a manager restarted alone must be checked" $c

    let d = do $go mechanic [claude-mechanic] ""
    do $want ($d.code == 1 and $d.runs == ["claude-mechanic new" "claude-mechanic old"] and (do $asked) == 2) "a mechanic that fails must go back to its last image" $d

    let e = do $go manager [claude-manager] claude-mechanic
    do $want ($e.runs == ["claude-manager new" "claude-manager old"] and (do $asked) == 2) "no container and no 2.0: nobody to ask" $e

    mkdir ($home | path join .local state neomoon-v2 moved)
    touch ($home | path join .local state neomoon-v2 moved mechanic)
    let f = do $go editor-b [claude-emacs-b] claude-mechanic
    do $want ($f.runs == ["claude-emacs-b new"] and (do $asked) == 3) "a mechanic in 2.0 must be asked, its container off" $f

    ^touch -t 202001010000 $beat
    let g = do $go editor-b [claude-emacs-b] ""
    do $want ($g.runs == ["claude-emacs-b new" "claude-emacs-b old"] and (do $asked) == 3) "a session that is down is not asked" $g

    touch $beat
    rm ($bin | path join neomoond)
    "#!/bin/sh\necho 'neom-msg: could not deliver to mechanic' >&2\n" | save ($bin | path join neomoond)
    chmod +x ($bin | path join neomoond)
    let h = do $go manager [claude-manager] ""
    do $want ($h.runs == ["claude-manager new" "claude-manager old"] and ($h.out | str contains "could not be asked")) "a mechanic that the message does not reach" $h
    rm -rf $dir
}
