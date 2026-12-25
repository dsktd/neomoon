#!/usr/bin/env nu
# The iroh node's LAN addresses (`nu tests/lan-test.nu`): lib/lan.nu's choice of addresses from
# `ip -j` output, the port it takes from the host config and the file it keeps.

use std/assert

const REPO = path self | path expand | path dirname | path dirname
const LIB = $REPO | path join lib lan.nu
use $LIB

def iface [name: string, addrs: list, --kind: string = "", --flags: list = [UP LOWER_UP]]: nothing -> record {
    {ifname: $name, flags: $flags, addr_info: ($addrs | each {|a| {family: inet, local: $a, scope: global} })}
    | if $kind == "" { $in } else { insert linkinfo {info_kind: $kind} }
}

def main [] {
    let links = [
        (iface lo [127.0.0.1] --flags [LOOPBACK UP LOWER_UP])
        (iface eth0 [192.0.2.10])
        (iface wlan0 [198.51.100.7 192.0.2.10])
        (iface br0 [192.0.2.20] --kind bridge)
        (iface br-lan [192.0.2.21] --kind bridge)
        (iface wg0 [203.0.113.5] --kind wireguard)
        (iface docker0 [172.17.0.1] --kind bridge)
        (iface br-0123456789ab [172.18.0.1] --kind bridge)
        (iface podman0 [10.88.0.1] --kind bridge)
        (iface virbr0 [192.168.122.1] --kind bridge)
        (iface vethab12 [10.0.0.1] --kind veth)
        (iface enp9s0 [10.1.1.1] --kind veth)
        (iface eth1 [192.0.2.30] --flags [UP])
        (iface eth2 [169.254.3.4])
        {ifname: eth3, flags: [UP LOWER_UP], addr_info: [{family: inet6, local: "2001:db8::1", scope: global} {family: inet, local: 192.0.2.40, scope: link}]}
        {}
    ]
    assert equal ($links | lan select) [192.0.2.10 192.0.2.20 192.0.2.21 198.51.100.7 203.0.113.5]
    print "ok   global addresses of real interfaces that are up, no loopback, link-local, bridge of containers or veth"

    let home = mktemp -d --suffix -lan-test
    let config = $home | path join config.json
    let bin = $home | path join bin
    mkdir $bin
    "#!/bin/sh\ncat \"$HOME/ip.json\"\n" | save ($bin | path join ip)
    ^chmod +x ($bin | path join ip)
    [(iface eth0 [192.0.2.10])] | to json | save ($home | path join ip.json)
    let dir = $home | path join claude .services neomoon-iroh
    let file = $dir | path join lan-addrs

    with-env {HOME: $home, NEOMOON_CONFIG: $config, PATH: ($env.PATH | prepend $bin)} {
        for c in [
            [{} null] [{remote: {iroh: true}} null] [{remote: {iroh_port: 47614}} 47614]
            [{remote: {iroh: false, iroh_port: 47614}} null] [{remote: {iroh_port: 0}} null] [{remote: {iroh_port: "1"}} null]
        ] {
            $c.0 | to json | save -f $config
            assert equal (lan port) $c.1 ($c.0 | to json)
        }
        print "ok   the port comes from remote.iroh_port, not when remote.iroh is false"
        assert equal [(lan inside 47614) (lan inside 65535)] [47615 65534]
        print "ok   the node's own port is never the one the host's relay holds"

        assert equal (lan sync 47614) null
        assert not ($dir | path exists) "made the service's directory"
        mkdir $dir
        assert equal (lan sync 47614) ["192.0.2.10:47614"]
        assert equal (open --raw $file) "192.0.2.10:47614\n"
        assert equal (lan sync 47614) null "unchanged addresses were written again"
        [(iface wlan0 [198.51.100.7])] | to json | save -f ($home | path join ip.json)
        assert equal (lan sync 47614) ["198.51.100.7:47614"]
        print "ok   the file follows the addresses and is only written when they change"

        # A container may plant a link there: it is replaced, its target left alone
        let target = $home | path join target
        "keep\n" | save $target
        rm $file
        ^ln -s $target $file
        lan sync 47614 | ignore
        assert equal (open --raw $target) "keep\n"
        assert equal ($file | path type) file
        assert equal (ls -a $dir | length) 1 "a temporary file was left"
        lan sync null | ignore
        assert not ($file | path exists) "the file stayed without a port"
        print "ok   a planted link is replaced, never written through; no port removes the file"
    }
    rm -rf $home
}
