#!/bin/sh
# Smoke test of the Nix-built image (docs/development.md): run it on a host with Podman.
#   just build-nix && sh tests/nix-image/smoke.sh [claude-nix:latest]
# Each check starts a throwaway container (no volumes, so /nix is empty as on a first start) and
# runs a relocated bootstrap tool. It never touches a running container.
set -u
img=${1:-claude-nix:latest}
fail=0
check() {
	name=$1; shift
	if out=$(podman run --rm --entrypoint /opt/bootstrap/bin/bash "$img" -c "$*" 2>&1); then
		printf 'ok   %s: %s\n' "$name" "$(printf '%s' "$out" | head -n1)"
	else
		printf 'FAIL %s: %s\n' "$name" "$out"; fail=1
	fi
}
check nix 'nix --version'
check git-https 'git ls-remote https://github.com/NixOS/nixpkgs HEAD | grep -q HEAD && echo reachable'
check curl-https 'curl -fsS -o /dev/null -w "%{http_code}" https://cache.nixos.org/nix-cache-info'
check nu 'nu -c "1 + 1"'
check python3 'python3 -V'
check gh 'gh --version'
check runsv 'command -v runsv && command -v runsvdir'
check jq 'jq --version'
check commands 'for s in claude-digest tracker mmdr mermaid-text neomoond homund neomoon-gateway claude-services claude-busy neom-msg neom-push homun-msg homun-push claude-question claude-worker claude-registry microcad emacsclient claude-shot wayland-run scheduler-channel nu; do test -x /usr/local/bin/$s || { echo missing $s; exit 1; }; done; echo all present'
exit $fail
