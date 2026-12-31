#!/bin/sh
# sh editor.sh [check]: in its sandbox, the daemon of an editor slot that 2.0 runs (service.py, `editor`), from the packages
# that the home generation carries (nix/editor.nix): nothing is fetched or built here. $NEOMOON_EDITOR is their folder in
# the store, $NEOMOON_SLOT_DIR the slot's service folder. `check` says whether Neomacs and its libraries load.
set -u
slot=$NEOMOON_SLOT_DIR
NEOMACS_BIN=$NEOMOON_EDITOR/neomacs/bin/neomacs
# shellcheck source=../../../container/services/claude-neomacs/daemon.sh
. /opt/neomoon/services/claude-neomacs/daemon.sh
editor_env "$NEOMOON_EDITOR/packages" "$NEOMOON_EDITOR/mesa" "$NEOMOON_EDITOR/vulkan-loader" || exit
[ "${1:-}" != check ] || exec "$NEOMACS_BIN" --version >/dev/null
# shellcheck source=../../../container/roles-merge.sh
. /opt/neomoon/roles-merge.sh
export FONTCONFIG_FILE="$NEOMOON_EDITOR/fonts.conf"
# by this file a live reload knows a slot that was ever started. One that is there names the container's Neomacs
[ -e "$slot/bin" ] || echo "$NEOMACS_BIN" >"$slot/bin"
editor_daemon
