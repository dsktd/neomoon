# fixes: 07b91de roll: a roll that fails goes over the roles once more, and a sync goes on with it
# A container's name was still taken for a moment, the roll stopped there, and `neom host sync` then
# said "the image is current" while the roles after it ran the old image.
const PODMAN = '#!/bin/sh
for a in "$@"; do case "$a" in --name=*) n=${a#--name=} ;; name=*) n=$(printf %s "${a#name=}" | tr -d "^$") ;; claude-*) n=$a ;; esac; done
f=$FAKE_STATE/c-${n:-none}
case "$1 $*" in
    image*inspect*--format*) echo new ;;
    ps*) [ ! -e "$f" ] || echo "$n" ;;
    inspect*State.Status*) [ -e "$f" ] || exit 125; echo "running id-$(stat -c %i-%Y "$f")-$(wc -l < "$FAKE_STATE/runs") $(cat "$f")" ;;
    inspect*Labels*) exit 125 ;;
    inspect*) [ -e "$f" ] || exit 125; echo "$FAKE_PID" ;;
    healthcheck*) [ -e "$f" ] ;;
    stop*|rm*) rm -f "$f" ;;
    run*) echo "$n" >> "$FAKE_STATE/runs"
        left=$(cat "$FAKE_STATE/fail-$n" 2>/dev/null || echo 0)
        [ "$left" -eq 0 ] || { echo $((left - 1)) > "$FAKE_STATE/fail-$n"; echo "the container name is already in use" >&2; exit 125; }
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
    for n in [pgrep pkill systemd-run systemctl git xdg-dbus-proxy claude-ns claude emacsclient neomoond] { ln -s ($root | path join tests fake) ($bin | path join $n) }
    $PODMAN | save ($bin | path join podman)
    chmod +x ($bin | path join podman)
    touch ($dir | path join runtime wayland-0)
    {roles: [mechanic]} | to json | save ($cfg | path join config.json)
    touch ($home | path join claude .services mechanic heartbeat)
    "rev1\n" | save ($shared | path join running-rev)
    let names = [claude-manager claude-emacs-b claude-emacs claude-mechanic]
    let env_ = {
        HOME: $home, XDG_CONFIG_HOME: ($home | path join .config), XDG_DATA_HOME: ($home | path join .local share)
        XDG_CACHE_HOME: ($dir | path join cache), XDG_STATE_HOME: ($dir | path join st), XDG_RUNTIME_DIR: ($dir | path join runtime)
        WAYLAND_DISPLAY: wayland-0, NEOMOON_CONTAINERENV: ($dir | path join no), NEOMOON_FLAKE: "1", NEOMOON_REV: rev1, NEOMOOND: neomoond
        CLAUDE_PROXY_ADMIN: "127.0.0.1:2919", DBUS_SESSION_BUS_ADDRESS: "unix:path=/nonexistent/bus"
        PATH: ($env.PATH | prepend $bin), FAKE_LOG: ($dir | path join calls.log), FAKE_STATE: $state, FAKE_PID: ($nu.pid | into string)
        NEOMOON_GATE_SECONDS: "3", NEOMOON_GATE_POLL: "0", NEOMOON_ROLL_PAUSE: "0"
    }
    # Run `update <verb>` with editor-b's container failing to start `fails` times
    let go = {|verb, fails|
        "" | save -f $log
        $"($fails)" | save -f ($state | path join fail-claude-emacs-b)
        let r = with-env $env_ { ^timeout 50 nu ($root | path join bin claude-update) $verb force | complete }
        {code: $r.exit_code, runs: (open --raw $log | lines), out: $"($r.stdout)($r.stderr)"}
    }
    let requests = {|| try { open --raw $env_.FAKE_LOG | lines | where $it starts-with "neomoond msg send mechanic repair role-failed: " | length } catch { 0 } }
    let reset = {|| for n in $names { "old" | save -f ($state | path join $"c-($n)") } }
    let want = {|ok, what, r| if not $ok { rm -rf $dir; error make {msg: $"($what): code ($r.code), runs ($r.runs | str join ' '), requests (do $requests)\n($r.out)"} } }

    do $reset
    let a = do $go recreate 1
    do $want ($a.code == 0 and $a.runs == [claude-manager claude-emacs-b claude-emacs-b claude-emacs claude-mechanic] and (do $requests) == 0) "one failure must be retried, the manager left alone" $a

    do $reset
    let b = do $go recreate 9
    do $want ($b.code == 1 and $b.runs == [claude-manager claude-emacs-b claude-emacs-b] and (do $requests) == 1) "a second failure must stop the roll and wake the mechanic once" $b

    let c = do $go sync 0
    do $want ($c.code == 0 and $c.runs == [claude-emacs-b claude-emacs claude-mechanic] and not ($cfg | path join sync-failed | path exists)) "a sync must go on with the roll that stopped" $c
    let d = do $go sync 0
    do $want ($d.code == 0 and ($d.runs | is-empty)) "a sync after a whole roll must do nothing" $d
    rm -rf $dir
}
