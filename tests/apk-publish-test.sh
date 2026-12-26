#!/bin/sh
# nix/apk-publish.py, which the host unit neomoon-apk publishes the APK with into ~/claude (writable
# by every container): it makes the directory, replaces a symlink planted at a file's name instead of
# writing through it, and refuses a directory on the way that is a symlink.
# Usage: sh tests/apk-publish-test.sh
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
pub() { python3 -I "$here/nix/apk-publish.py" "$t/root" "$@"; }
mkdir -p "$t/root" "$t/out" "$t/host"
printf 'APK' >"$t/out/neomoon.apk"
printf '42\n' >"$t/out/neomoon.apk.version"
printf 'secret\n' >"$t/host/file"

pub .services/neomoon-gateway/apk "$t/out/neomoon.apk" "$t/out/neomoon.apk.version" "$t/out/missing.log" || fail "publish failed"
[ "$(cat "$t/root/.services/neomoon-gateway/apk/neomoon.apk")" = APK ] || fail "the APK was not published"
[ "$(cat "$t/root/.services/neomoon-gateway/apk/neomoon.apk.version")" = 42 ] || fail "the version was not published"
[ -e "$t/root/.services/neomoon-gateway/apk/missing.log" ] && fail "a missing source was published"
ls -A "$t/root/.services/neomoon-gateway/apk" | grep -q '^\.' && fail "a temp file was left behind"
echo "ok   publishes into a directory it makes, no temp file left"

ln -sf "$t/host/file" "$t/root/.services/neomoon-gateway/apk/neomoon.apk"
pub .services/neomoon-gateway/apk "$t/out/neomoon.apk" || fail "publish over a symlink failed"
[ "$(cat "$t/host/file")" = secret ] || fail "the publish wrote through a planted symlink"
[ -L "$t/root/.services/neomoon-gateway/apk/neomoon.apk" ] && fail "the planted symlink is still there"
echo "ok   a symlink planted at a file's name is replaced, its target untouched"

rm -rf "$t/root/.services/neomoon-gateway/apk"
ln -s "$t/host" "$t/root/.services/neomoon-gateway/apk"
pub .services/neomoon-gateway/apk "$t/out/neomoon.apk" 2>/dev/null && fail "a symlinked directory was accepted"
[ -e "$t/host/neomoon.apk" ] && fail "the publish wrote into a symlinked directory"
rm "$t/root/.services/neomoon-gateway/apk"
mv "$t/root/.services/neomoon-gateway" "$t/gw" && ln -s "$t/host" "$t/root/.services/neomoon-gateway"
pub .services/neomoon-gateway/apk "$t/out/neomoon.apk" 2>/dev/null && fail "a symlinked parent was accepted"
[ -e "$t/host/apk" ] && fail "the publish made a directory through a symlinked parent"
echo "ok   a symlink in place of the directory or a parent is refused"
