#!/bin/sh
# The ERT suite of container/emacs-next (tests/el-next, or only the test files named as arguments),
# headless, with the Emacs of tests/el/emacs.nix (also the one the gate byte-compiles with); no
# daemon, a temp HOME. SEL is the ERT selector (default t). Focused run, also bin/neom-ert:
#   SEL='"regexp"' tests/el/run.sh tests/el-next/neomoon-core-test.el [more-test.el...]
set -eu
root=$(cd "$(dirname "$(readlink -f "$0")")/../.." && pwd)
# Some tests read repo files by relative path: the same result from any directory
cd "$root"
emacs=$(nix build --impure --no-link --print-out-paths -f "$root/tests/el/emacs.nix")/bin/emacs
[ $# -gt 0 ] || set -- "$root"/tests/el-next/*-test.el
loads=""
for f in "$@"; do
    loads="$loads -l $(realpath "$f")"
done
# No test reaches a live spool: ~/claude/.services is a scratch dir under a temp HOME
HOME=$(mktemp -d /var/tmp/neomoon-test-home-XXXXXX)
export HOME
# nor this host's own choice of who stands for the manager
unset NEOMOON_SPEAKER
# nor the settings this host has installed: the shipped ones
export NEOMOON_SCREEN_JSON="$root/container/screen.json"
trap 'rm -rf "$HOME"' EXIT
tree=$root/container/emacs-next
# shellcheck disable=SC2086
"$emacs" -Q --batch -L "$tree" -L "$tree/apps" -L "$tree/phone" -L "$tree/remote" -L "$root/tests/el-next" $loads \
    --eval "(progn (require 'neomoon-test-util) (neomoon-test-wire-index) (ert-run-tests-batch-and-exit ${SEL:-t}))"
