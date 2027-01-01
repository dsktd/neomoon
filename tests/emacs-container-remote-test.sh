#!/usr/bin/env sh
# The gateway's enablement in container/emacs-container.sh against a stub claude-services: host config
# remote.gateway reaches it as NEOMOON_GATEWAY (run.nu); 1 removes the `disabled` marker and starts the
# gateway, 0 puts the marker back, unset leaves the marker as it was (hosts that enabled it by hand,
# or with `neom device add`), and a marker that a pairing removes starts it. Usage: sh tests/emacs-container-remote-test.sh
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
mkdir -p "$t/bin"
cat >"$t/bin/claude-services" <<EOF
#!/bin/sh
echo "\$*" >>"$t/calls"
true
EOF
chmod +x "$t/bin/claude-services"

# run the container's start with GATEWAY (empty: unset) and the marker there or not (`pair`: it goes meanwhile), then stop it
run() {
	rm -rf "$t/home" "$t/calls" && touch "$t/calls"
	mkdir -p "$t/home/claude/.services/emacs" "$t/home/claude/.services/claude-neomacs" "$t/home/claude/.services/neomoon-gateway"
	touch "$t/home/claude/.services/emacs/disabled" "$t/home/claude/.services/claude-neomacs/disabled"
	[ "$2" = marker ] && touch "$t/home/claude/.services/neomoon-gateway/disabled"
	if [ -n "$1" ]; then
		PATH="$t/bin:$PATH" HOME="$t/home" NEOMOON_NEOMACS=0 NEOMOON_GATEWAY=$1 sh "$here/container/emacs-container.sh" >/dev/null 2>&1 &
	else
		PATH="$t/bin:$PATH" HOME="$t/home" NEOMOON_NEOMACS=0 sh "$here/container/emacs-container.sh" >/dev/null 2>&1 &
	fi
	pid=$!
	sleep 1
	[ "${3:-}" != pair ] || { rm "$t/home/claude/.services/neomoon-gateway/disabled"; sleep 3; }
	kill -TERM "$pid"
	wait "$pid" || true
}
marker() { [ -e "$t/home/claude/.services/neomoon-gateway/disabled" ]; }
started() { grep -qx 'start neomoon-gateway' "$t/calls"; }

run 1 marker
marker && fail "remote.gateway true kept the disabled marker"
started || fail "remote.gateway true did not start the gateway: $(cat "$t/calls")"
grep -qx 'install-bundled' "$t/calls" || fail "remote.gateway true did not install a gateway directory without run (state only): $(cat "$t/calls")"
echo "ok   remote.gateway true removes the marker and starts the gateway"

run 0 nomarker
marker || fail "remote.gateway false left the gateway enabled"
started && fail "remote.gateway false started the gateway"
echo "ok   remote.gateway false disables the gateway"

run "" marker
marker || fail "no remote.gateway removed the marker"
started && fail "no remote.gateway started a disabled gateway"
run "" nomarker
marker && fail "no remote.gateway disabled a gateway enabled by hand"
started || fail "no remote.gateway did not start a gateway enabled by hand"
echo "ok   without remote.gateway the marker decides, as before"

run "" marker pair
[ "$(grep -cx 'start neomoon-gateway' "$t/calls")" = 1 ] || fail "a pairing did not start the gateway, once: $(cat "$t/calls")"
echo "ok   a marker that goes while the container runs starts the gateway, once"
