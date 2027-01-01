# fixes: a6a38df container restart, roll: recreate the manager alone first, gated, before the mechanic
# With a mechanic, a restart of both brings the manager back before it stops the mechanic, so
# an agent is always up to repair a manager that does not come back (the fake manager here never
# passes the gate, so the mechanic must not be stopped before it is started).
def main [root: path] {
    let root = $root | path expand
    # the tree of a past revision has the word of then
    let restart = if (open --raw ($root | path join run.nu) | str contains "main internal recreate") { [restart manager mechanic] } else { [container restart --force] }
    let dir = mktemp -d
    let bin = $dir | path join bin
    let state = $dir | path join state
    let home = $dir | path join home
    mkdir $bin $state ($dir | path join runtime) ($home | path join .config claude)
    for n in [podman pgrep systemd-run systemctl git xdg-dbus-proxy claude-ns claude-update claude emacsclient] {
        ln -s ($root | path join tests fake) ($bin | path join $n)
    }
    touch ($dir | path join runtime wayland-0) ($state | path join running) ($state | path join exists) ($state | path join sick)
    {roles: [mechanic]} | to json | save ($home | path join .config claude config.json)
    "running healthy 0" | save ($state | path join c-claude-mechanic)
    let log = $dir | path join calls.log
    with-env {
        HOME: $home, XDG_CONFIG_HOME: ($home | path join .config), XDG_DATA_HOME: ($dir | path join data)
        XDG_CACHE_HOME: ($dir | path join cache), XDG_RUNTIME_DIR: ($dir | path join runtime)
        WAYLAND_DISPLAY: wayland-0, NEOMOON_CONTAINERENV: ($dir | path join no), NEOMOON_FLAKE: "1"
        CLAUDE_PROXY_ADMIN: "127.0.0.1:2919", DBUS_SESSION_BUS_ADDRESS: "unix:path=/nonexistent/bus"
        PATH: ($env.PATH | prepend $bin), FAKE_LOG: $log, FAKE_STATE: $state, FAKE_PID: ($nu.pid | into string)
        NEOMOON_GATE_SECONDS: "5", NEOMOON_GATE_POLL: "0"
    } {
        ^timeout 15 nu ($root | path join run.nu) ...$restart | complete | ignore
    }
    let calls = open --raw $log | lines | enumerate
    let up = $calls | where {|c| $c.item =~ '^podman (run|start) .*claude-manager' } | get -o 0.index
    let down = $calls | where {|c| $c.item =~ '^podman stop .*claude-mechanic' } | get -o 0.index
    # The restart named its containers for Neomoon's strip; it failed here, so the word is still there
    let word = try { open ($home | path join claude .services update restarting.json) | get roles } catch { [] }
    rm -rf $dir
    if manager not-in $word or mechanic not-in $word { error make {msg: $"restarting.json does not name what is recreated: ($word)"} }
    if $up == null { error make {msg: "the manager was not started"} }
    # The fake manager never passes the gate, so the fixed code leaves the mechanic running
    if $down != null and $down < $up { error make {msg: "the mechanic was stopped before the manager was back"} }
}
