# The host config: one JSON file for the values that are specific to this machine.

# $NEOMOON_CONFIG, else ~/.config/claude/config.json; every key is optional and the
# marker files next to it still work. Keys: user, settop, tracker_file,
# treebundel_repo, cpuset, memory (the most a role's container may take, like 12g, or none; 60 % of the machine's without it), gpu, kvm, wayland_unfiltered (true: the containers get the compositor's own Wayland socket instead of a filtered one, lib/wayland.nu), allow (true: permission requests are meant to be allowed in the host's popup, docs/ask-sign.md; read by the doctor row neomoon.allow, which reads off without it), manager (false: the manager's container runs its services without a session, lib/roles.nu), roles (list of role keys), ports (list of {host container proto from scope}), mounts (list of {path mode}; permanent, `mount del` refuses them), host_services ({<name>: {unit, port}}: systemd user units of this host that a session starts and stops as the service <name>, container/host-service; the module also adds each port to `ports` as a relay from the host), role_services (names of services of the manager's container that a role on 2.0 may start, stop and restart, bin/neom-host), games ({node, arrpc, allow, deny}: the host service looks for running games, lib/games.nu; node is the program and arrpc the src directory of arRPC, both from the module), local_model ({endpoint, port, model, key_file}: the local model backend, read by container/cmd/neomoon-ask-local; the module also adds its port to `ports` as a relay from the host),
# neomoon ({config: <directory of the user's own Emacs configuration, loaded over Neomoon's plain one; a Doom directory makes it a Doom build>, neomacs: <Neomoon runs in Neomacs too (the shipped claude-neomacs service) unless false>}); the old key `cockpit` with the same fields is still read), edge ({domain: <public domain of the edge service, which serves file.share.<domain>, page.share.<domain> and test.<domain>; unset turns the edge off>}), remote ({gateway: <true enables the neomoon-gateway service at each start of the editor's container, false disables it, unset leaves its marker>, iroh: <the same for neomoon-iroh in the Manager's container>, iroh_port: <UDP port of the iroh node's direct LAN path (lib/lan.nu); unset opens nothing>, apk: {app_id, app_name} <the phone APK the host's user unit neomoon-apk builds; informational, the unit has its own copy>}).
# Mounted read-only at /run/claude-config.json so container tools read the same file.

export def file []: nothing -> path {
    $env.NEOMOON_CONFIG? | default ($env.HOME | path join .config claude config.json)
}

# Whether this runs inside a container (Podman's marker file; NEOMOON_CONTAINERENV overrides its path)
export def in-container []: nothing -> bool {
    $env.NEOMOON_CONTAINERENV? | default /run/.containerenv | path exists
}

export def load []: nothing -> record {
    let f = file
    if ($f | path exists) { open $f } else { {} }
}

export def value [key: string, fallback: any]: nothing -> any {
    load | get --optional $key | default $fallback
}
