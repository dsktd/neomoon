# The phone's direct LAN path to the iroh node (docs/iroh-tunnel.md): with the host config key
# remote.iroh_port, that UDP port leads to the node from every interface (a relay of lib/ports.nu, or
# 2.0's sandbox) and the host service writes the host's LAN addresses where the node reads them.

use hostcfg.nu

# The configured port, or null: unset, not a port, or remote.iroh is false
export def port []: nothing -> any {
    let remote = hostcfg load | get -o remote | default {}
    let port = $remote | get -o iroh_port
    if ($remote | get -o iroh) == false or ($port | describe) != int { return null }
    if $port < 1 or $port > 65535 { null } else { $port }
}

# The port the node binds inside its container: the one beside `port`. The relay holds `port` itself on
# the host, and podman's pasta sends a container's datagram from the same port number there: with one
# number for both it finds the port taken and drops all the node sends.
export def inside [port: int]: nothing -> int { if $port == 65535 { $port - 1 } else { $port + 1 } }

# Interfaces that lead to containers or VMs on this host, not to a network. `br-<12 hex>` is docker's
# user network; other bridges may hold the LAN address itself, so they stay.
const LOCAL_NAMES = '^(docker|podman|cni|veth|virbr|vnet|vmnet|vboxnet|lxc|lxd|incus|waydroid|flannel|cali|kube)|^br-[0-9a-f]{12}$'

# The IPv4 addresses a client on a network of this host may reach it at, of `ip -j -d -4 addr show`:
# global-scope ones of interfaces that are up, never loopback, link-local or a LOCAL_NAMES or veth
# interface. A VPN's interface counts: a phone on the same VPN reaches the host by it.
export def select []: list -> list<string> {
    where {|i|
        let flags = $i.flags? | default []
        ("UP" in $flags) and ("LOWER_UP" in $flags) and ("LOOPBACK" not-in $flags) and ($i.ifname? | default "") !~ $LOCAL_NAMES and ($i.linkinfo?.info_kind? | default "") != veth
    }
    | each {|i| $i.addr_info? | default [] | where {|a| $a.family? == inet and $a.scope? == global and ($a.local? | default "") !~ '^(127\.|169\.254\.)' } | get -o local }
    | flatten
    | uniq
    | sort
}

def interfaces []: nothing -> list {
    let ip = which ip | get -o 0.path | default ([/usr/sbin/ip /sbin/ip] | where {|p| $p | path exists } | get -o 0 | default ip)
    let r = ^$ip -j -d -4 addr show | complete
    if $r.exit_code != 0 { error make {msg: $"ip addr: ($r.stderr | str trim)"} }
    $r.stdout | from json
}

# Bring the node's lan-addrs file up to date, one `ip:port` a line, or remove it when `port` is null.
# Returns the lines when the file was written, else null. Every container can write in that
# directory, so nothing there is opened through a path one of them may have planted: the new file
# is made beside it and renamed over it. Before the service is installed there is no directory.
export def sync [port: any]: nothing -> any {
    let dir = $env.HOME | path join claude .services neomoon-iroh
    if ($dir | path type) != dir { return null }
    let file = $dir | path join lan-addrs
    if $port == null {
        if ($file | path type) != null { rm -f $file }
        return null
    }
    let lines = interfaces | select | each {|a| $"($a):($port)" }
    let text = $lines | each {|l| $"($l)\n" } | str join ""
    if ($file | path type) == file and (open --raw $file) == $text { return null }
    let tmp = mktemp --tmpdir-path $dir "lan-addrs.XXXXXX"
    $text | save -f $tmp
    ^chmod 644 $tmp
    ^mv -f -T $tmp $file
    $lines
}
