# The phone's direct LAN path to the iroh node (docs/iroh-tunnel.md): with the host config key
# remote.iroh_port, the launcher relays that UDP port from every interface.

use hostcfg.nu

# The configured port, or null: unset, not a port, or remote.iroh is false
export def port []: nothing -> any {
    let remote = hostcfg load | get -o remote | default {}
    let port = $remote | get -o iroh_port
    if ($remote | get -o iroh) == false or ($port | describe) != int { return null }
    if $port < 1 or $port > 65535 { null } else { $port }
}
