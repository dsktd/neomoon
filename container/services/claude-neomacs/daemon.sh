# shellcheck shell=sh
# What every start of a Neomacs slot has in common. Sourced by this folder's `run`, in the editor's container, and by
# 2.0's core/neomoon/sandbox/editor.sh. It lies beside `run`, which install-bundled copies: a container that was not made
# anew since then has an older /opt/neomoon. $slot is the slot's service folder, $NEOMACS_BIN the binary.
conf=${CLAUDE_EMACS_CONF:-/opt/neomoon/emacs}

# editor_env <packages> <mesa> <vulkan-loader>: the Emacs packages with their tools and grammars, and the GPU's drivers
editor_env() {
	# bin/emacs is a shell wrapper or a compiled one whose store paths are in bin/.emacs-wrapped
	NEOMOON_SITE_LISP=$(grep -aho '/nix/store/[a-z0-9]*-emacs-packages-deps/share/emacs/site-lisp' "$1/bin/emacs" "$1/bin/.emacs-wrapped" 2>/dev/null | head -1)
	[ -n "$NEOMOON_SITE_LISP" ] || {
		echo "claude-neomacs: no emacs-packages-deps site-lisp in $1/bin; a link there is built again once it is removed" >&2; return 1
	}
	icd=$(printf '%s:' "$2"/share/vulkan/icd.d/*.json)
	export NEOMOON_SITE_LISP NEOMOON_GRAMMARS="$1/lib" VK_ICD_FILENAMES="${icd%:}" LIBGL_DRIVERS_PATH="$2/lib/dri" \
		LD_LIBRARY_PATH="$3/lib:$2/lib" PATH="$1/bin:$PATH"
}

# Become the slot's daemon
editor_daemon() {
	# The tree is container/emacs-next beside conf, with its own init.el. The slot's roles are declared in
	# Nix (programs.neomoon.screen.slots, container/screen.json without the module), comma-separated in
	# NM_ROLES, none for no role. Without the manager's session (NEOMOON_SPEAKER, run.nu) the role in its
	# place stands for the manager.
	NM_ROLES=$(python3 -I "${conf%/*}/editor_slots.py" roles "$slot") || exit
	[ -z "${NEOMOON_SPEAKER:-}" ] || NM_ROLES=$(printf '%s' "$NM_ROLES" | tr ',' '\n' | sed "s/^manager\$/$NEOMOON_SPEAKER/" | awk '!seen[$0]++' | paste -sd, -)
	NEOMOON_SLOT=${NEOMOON_SLOT:-a}
	export NM_ROLES NEOMOON_SLOT
	conf=${conf%/*}/emacs-next
	# A slot with live code runs the main of the launcher's checkout, so what lands is one live reload away and
	# never waits for an image; a host without the checkout has the image's copy. A slot with good code runs
	# the known-good checkout: bin/neomoon-promote keeps editor/good, and here makes it whole, or goes back a commit
	# after two starts that never answered. Without that one it falls back to live, loudly
	main=$slot/../../_tools/neomoon/container/emacs-next good=$slot/../editor/good/container/emacs-next promoted=
	code=$(python3 -I "${conf%/*}/editor_slots.py" code "$slot")
	[ "$code" != good ] || promoted=1
	[ -f "$main/init.el" ] || promoted= # an install without the checkout: the running copy is the release
	[ -z "$promoted" ] || timeout 60 python3 -I "$slot/../../_tools/neomoon/bin/neomoon-promote" --first "$slot" >&2
	if [ "$promoted" ] && [ -f "$good/init.el" ]; then
		conf=$(cd "$good" && pwd)
	else
		[ -z "$promoted" ] || echo "claude-neomacs: stable slot but no good checkout at $good; running the live tree" >&2
		[ ! -f "$main/init.el" ] || conf=$(cd "$main" && pwd)
	fi
	export NEOMOON_CONF="$conf" \
		XDG_STATE_HOME="$slot/state" XDG_CACHE_HOME="$slot/state/cache" XDG_DATA_HOME="$slot/state/data" \
		XDG_CONFIG_HOME="$slot/state/config" XDG_RUNTIME_DIR="$slot/state/run" WAYLAND_DISPLAY=/run/claude-wayland.d/wayland-0
	mkdir -p "$XDG_RUNTIME_DIR" "$slot/state/emacs" && chmod 700 "$XDG_RUNTIME_DIR" "$slot" || exit
	# The daemon can hang at its start: the watch records it and starts it again
	tools=$(dirname "${CLAUDE_EMACS_CONF:-/opt/neomoon/emacs}")
	python3 -I "$tools/start-watch" $$ "$slot/socket" "$slot" &
	# What the operator asks of the editor, main's code into the slots with good code, the disk clean. Beside every slot:
	# they share their times and locks, and one of them may still run a start from before it had this
	export NEOMACS_BIN
	python3 -I "$tools/mechanic/editor" loop $$ &
	# Its own numbers, on a free port of the loopback (kept in the file for a look by hand), into the metrics store
	port=$(python3 -Ic 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
	if [ -n "$port" ]; then
		export NEOMACS_DIAGNOSTICS_PORT="$port"
		printf '%s\n' "$port" >"$slot/diagnostics-port"
		python3 -I "$tools/neomacs-metrics" $$ "$port" "$slot" &
	fi
	exec "$NEOMACS_BIN" -q --init-directory="$slot/state/emacs" -l "$conf/init.el" --fg-daemon="$slot/socket"
}
