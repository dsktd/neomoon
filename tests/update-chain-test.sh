#!/bin/sh
# Auto-follow: the pin it moves (lib/pin.nu) and bin/neom-follow against a fake gh and a local
# origin. Nothing real is touched.
# Run alone: sh tests/update-chain-test.sh
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d --suffix -neom-chain-test); trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok   $*"; }
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid

home=$tmp/home; cfg=$home/.config/neomoon; st=$home/.local/state/neomoon
mkdir -p "$cfg" "$st" "$tmp/bin" "$tmp/gh"
git init -q -b main --bare "$tmp/origin.git"
git clone -q "$tmp/origin.git" "$tmp/w" 2>/dev/null
echo a > "$tmp/w/f"; git -C "$tmp/w" add f; git -C "$tmp/w" commit -q -m a; A=$(git -C "$tmp/w" rev-parse HEAD)
echo b > "$tmp/w/f"; git -C "$tmp/w" commit -qam b; B=$(git -C "$tmp/w" rev-parse HEAD)
git -C "$tmp/w" push -q origin main
run() { env HOME="$home" XDG_CONFIG_HOME="$home/.config" XDG_STATE_HOME="$home/.local/state" PATH="$tmp/bin:$PATH" FAKE_GH="$tmp/gh" "$@"; }
readpin() { run nu -c "use $here/lib/pin.nu; (pin read).rev"; }
printf '{"rev":"%s","url":"%s"}' "$A" "$tmp/origin.git" > "$cfg/pin"

# --- the pin: the follow record counts only while the marker exists and the switch's pin is its base ---
printf '{"rev":"%s","url":"%s","base":"%s"}' "$B" "$tmp/origin.git" "$A" > "$st/follow.json"
[ "$(readpin)" = "$A" ] || fail "a follow record without the autofollow marker moved the pin"
echo '{"dotfiles":"o/d","branch":"main"}' > "$cfg/autofollow"
[ "$(readpin)" = "$B" ] || fail "the follow record was ignored"
printf '{"rev":"%s","url":"%s"}' "$B" "$tmp/origin.git" > "$cfg/pin"; printf '{"rev":"%s","url":"%s","base":"%s"}' "$A" "$tmp/origin.git" "$A" > "$st/follow.json"
[ "$(readpin)" = "$B" ] || fail "a stale follow record (base is not the switch's pin) beat a newer switch"
printf '{"rev":"%s","url":"%s"}' "$A" "$tmp/origin.git" > "$cfg/pin"; rm "$st/follow.json"
ok "pin: follow record needs the Nix-written marker and its base"

# --- neom-follow with a fake gh ---
cat > "$tmp/bin/gh" <<'EOG'
#!/bin/sh
for a; do last=$a; done
f=$FAKE_GH/$(printf '%s' "$last" | tr '/?=&' '____')
[ -f "$f" ] || { echo "fake gh: no $f" >&2; exit 1; }
cat "$f"
EOG
chmod +x "$tmp/bin/gh"
D=1111111111111111111111111111111111111111
echo "{\"sha\":\"$D\"}" > "$tmp/gh/repos_o_d_commits_main"
# a dotfiles flake.lock whose root input <name> pins <rev>
lock() { echo "{\"root\":\"root\",\"nodes\":{\"root\":{\"inputs\":{\"$1\":\"$1_2\"}},\"$1_2\":{\"locked\":{\"rev\":\"$2\"}}}}" > "$tmp/gh/repos_o_d_contents_flake.lock_ref_$D"; }
lock homun "$B"
echo '{"workflow_runs":[{"conclusion":null,"status":"in_progress"}]}' > "$tmp/gh/repos_o_d_actions_runs_head_sha_$D"
follow() { run nu "$here/bin/neom-follow" 2>&1; }
out=$(follow); [ ! -e "$st/follow.json" ] || fail "followed before the CI run passed: $out"
echo '{"workflow_runs":[{"conclusion":"success","status":"completed"}]}' > "$tmp/gh/repos_o_d_actions_runs_head_sha_$D"
lock homun "$A"
out=$(follow); [ ! -e "$st/follow.json" ] || fail "followed a commit the dotfiles do not pin: $out"
lock neomoon "$B"
out=$(follow); [ "$(readpin)" = "$B" ] || fail "did not follow a passed build: $out"
rm "$cfg/autofollow"; rm "$st/follow.json"
out=$(follow) && fail "ran without the marker (auto-follow off): $out"
ok "neom-follow: waits for the CI run and the dotfiles pin, then moves the pin; off without the marker"
echo "all passed"
