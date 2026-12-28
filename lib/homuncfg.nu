use store.nu

# neomoon.toml: the host's own state that `neom` writes, ~/.config/neomoon/neomoon.toml ($NEOMOON_TOML
# overrides): `[[mount]]` (path, mode), `[[port]]` (host, container, proto, from, scope), `gpu` and `kvm`
# (bools). Values the host config declares (config.json) are separate.

# A host that has the file under its old name keeps it there: a checkout and the pinned launcher can
# run side by side, and the older of them knows only that name
export def file []: nothing -> path {
    if $env.NEOMOON_TOML? != null { return $env.NEOMOON_TOML }
    let dir = $env.HOME | path join .config neomoon
    [neomoon.toml homun.toml] | each {|n| $dir | path join $n } | where {|f| $f | path exists } | get -o 0
    | default ($dir | path join neomoon.toml)
}

# The document, empty while the file is missing
export def load []: nothing -> record {
    if (file | path exists) { open (file) } else { {} }
}

export def read [key: string, fallback: any]: nothing -> any {
    load | get -o $key | default $fallback
}

export def write [key: string, value: any] {
    # Through a variable: piped straight from `open`, an empty list would vanish from the output
    let doc = load
    $doc | upsert $key $value | to toml | store (file)
}
