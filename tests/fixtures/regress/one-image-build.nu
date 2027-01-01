# fixes: 78fbb5b image: one build at a time on the host
# The host service restarted while a start it had left behind was building: the second start waits
# for that build and uses its image.
def main [root: path] {
    let root = $root | path expand
    # the tree of a past revision has the word of then
    let start = if (open --raw ($root | path join run.nu) | str contains "main internal recreate") { [start] } else { [container start] }
    let dir = mktemp -d
    let bin = $dir | path join bin
    let home = $dir | path join home
    let log = $dir | path join calls.log
    mkdir $bin ($dir | path join runtime) ($home | path join .config claude)
    for n in [pgrep systemd-run systemctl git xdg-dbus-proxy] { ln -s ($root | path join tests fake) ($bin | path join $n) }
    # `just build` takes a moment and leaves the image; no container ever runs
    "#!/bin/sh\necho \"just $*\" >>\"$FAKE_LOG\"\nsleep 3\ntouch \"$FAKE_STATE/image\"\n" | save ($bin | path join just)
    "#!/bin/sh\ncase \"$1 $2\" in 'image exists') [ -e \"$FAKE_STATE/image\" ] ;; inspect*) exit 125 ;; esac\n" | save ($bin | path join podman)
    chmod +x ($bin | path join just) ($bin | path join podman)
    with-env {
        HOME: $home, XDG_CONFIG_HOME: ($home | path join .config), XDG_DATA_HOME: ($dir | path join data)
        XDG_CACHE_HOME: ($dir | path join cache), XDG_RUNTIME_DIR: ($dir | path join runtime)
        NEOMOON_CONTAINERENV: ($dir | path join no), NEOMOON_FLAKE: "1", DBUS_SESSION_BUS_ADDRESS: "unix:path=/nonexistent/bus"
        PATH: ($env.PATH | prepend $bin), FAKE_LOG: $log, FAKE_STATE: $dir
    } {
        [1 2] | par-each { ^timeout 30 nu ($root | path join run.nu) ...$start manager | complete } | ignore
    }
    let builds = try { open --raw $log | lines | where $it =~ '^just .*build' | length } catch { 0 }
    rm -rf $dir
    if $builds != 1 { error make {msg: $"($builds) image builds, not one"} }
}
