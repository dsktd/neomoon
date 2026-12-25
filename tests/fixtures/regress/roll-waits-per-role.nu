# fixes: 20e3d48 update: a switch restarted every role over its work, then none while one worked
# A role that works keeps its container, the others are recreated, and a later sync takes the rest.
const PODMAN = '#!/bin/sh
for a in "$@"; do case "$a" in --name=*) n=${a#--name=} ;; name=*) n=$(printf %s "${a#name=}" | tr -d "^$") ;; claude-busy) ;; claude-*) n=$a ;; esac; done
f=$FAKE_STATE/c-${n:-none}
case "$1 $*" in
    image*inspect*claude:staged) [ -e "$FAKE_STATE/staged" ] && echo new ;;
    image*inspect*--format*) echo new ;;
    build*) touch "$FAKE_STATE/staged" ;;
    ps*) [ ! -e "$f" ] || echo "$n" ;;
    inspect*State.Status*) [ -e "$f" ] || exit 125; echo "running id-$(stat -c %i-%Y "$f")-$(wc -l < "$FAKE_STATE/runs") $(cat "$f")" ;;
    inspect*Labels*) exit 125 ;;
    inspect*State.Running}}*) [ -e "$f" ] && echo true || echo false ;;
    exec*"claude-busy turns") cat "$FAKE_STATE/busy-$n" 2>/dev/null && exit 1; exit 0 ;;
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
    for n in [pgrep pkill systemd-run systemctl git xdg-dbus-proxy claude-ns claude emacsclient] { ln -s ($root | path join tests fake) ($bin | path join $n) }
    $PODMAN | save ($bin | path join podman)
    # A sync refreshes the host tools after the build: not with the real nix, which took longer than the limit
    "#!/bin/sh\n" | save ($bin | path join nix)
    chmod +x ($bin | path join podman) ($bin | path join nix)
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
    # Run `update <args>` while the containers named in `busy` work
    let go = {|busy, ...args|
        "" | save -f $log
        for n in $names { rm -f ($state | path join $"busy-($n)") }
        for n in $busy { "command running for 12 min\n" | save -f ($state | path join $"busy-($n)") }
        let r = with-env $env_ { ^timeout 50 nu ($root | path join bin claude-update) ...$args | complete }
        {code: $r.exit_code, runs: (open --raw $log | lines), out: $"($r.stdout)($r.stderr)"}
    }
    let held = {|| try { open ($shared | path join held.json) | get roles.role } catch { [] } }
    let want = {|ok, what, r| if not $ok { rm -rf $dir; error make {msg: $"($what): code ($r.code), runs ($r.runs | str join ' '), held (do $held)\n($r.out)"} } }
    for n in $names { "old" | save -f ($state | path join $"c-($n)") }
    "rev0\n" | save -f ($shared | path join running-rev)
    "0" | save -f ($state | path join fail-claude-emacs-b)

    let a = do $go [claude-manager] sync
    do $want ($a.code == 0 and "claude-manager" not-in $a.runs and "claude-mechanic" in $a.runs and (do $held) == [manager]) "a working manager must wait while the others go ahead" $a
    let b = do $go [claude-manager] sync
    do $want ($b.code == 0 and ($b.runs | is-empty) and (do $held) == [manager]) "a second sync must touch nothing while it still works" $b
    let c = do $go [claude-mechanic] sync
    do $want ($c.code == 0 and $c.runs == [claude-manager] and (do $held | is-empty)) "a quiet manager must be recreated, alone" $c

    for n in $names { "old" | save -f ($state | path join $"c-($n)") }
    "rev0\n" | save -f ($shared | path join running-rev)
    let d = do $go [claude-manager claude-mechanic] sync force
    do $want ($d.code == 0 and "claude-manager" in $d.runs and "claude-mechanic" in $d.runs and (do $held | is-empty)) "force must wait for none" $d
    rm -rf $dir
}
