#!/bin/sh
# bin/neom-release dry-run: it prints the plan and pushes nothing.
# Run alone: sh tests/release-test.sh
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d --suffix -neom-release-test); trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
git init -q -b main --bare "$tmp/origin.git"
for r in neomoon dotfiles; do
	git clone -q "$tmp/origin.git" "$tmp/$r" 2>/dev/null
	echo $r > "$tmp/$r/f"; git -C "$tmp/$r" add f; git -C "$tmp/$r" commit -q -m $r
done
git -C "$tmp/neomoon" push -q origin main
before=$(git -C "$tmp/origin.git" rev-parse main)
out=$(HOME="$tmp" NEOMOON_RELEASE_REPO="$tmp/neomoon" NEOMOON_RELEASE_DOTFILES="$tmp/dotfiles" nu "$here/bin/neom-release" dry-run 2>&1) || fail "dry-run: $out"
for w in publish bump 'CI run' publish-close; do echo "$out" | grep -q "$w" || fail "the plan lacks '$w': $out"; done
[ "$(git -C "$tmp/origin.git" rev-parse main)" = "$before" ] || fail "dry-run pushed"
echo "ok   neom-release dry-run: the plan, no push"

# Resume: a step already done is shown as skipped, a step still to do is not
step_line() { echo "$out" | grep -E "^$1\." || true; }
step_line 1 | grep -q 'skip' || fail "step 1 should skip: origin main has main's tree: $out"
echo "ok   neom-release dry-run: published Neomoon is skipped"
echo changed > "$tmp/neomoon/f"; git -C "$tmp/neomoon" commit -q -am changed
out=$(HOME="$tmp" NEOMOON_RELEASE_REPO="$tmp/neomoon" NEOMOON_RELEASE_DOTFILES="$tmp/dotfiles" nu "$here/bin/neom-release" dry-run 2>&1) || fail "dry-run 2: $out"
step_line 1 | grep -q 'skip' && fail "step 1 must run when main's tree is not on origin: $out"
step_line 2 | grep -q 'skip' && fail "step 2 must run without a matching pin: $out"
echo "ok   neom-release dry-run: unpublished Neomoon is not skipped"
# The org token file is picked up by default, and only its path is shown
mkdir -p "$tmp/.config/gh"; echo secret-token-value > "$tmp/.config/gh/dsktd.token"
out=$(HOME="$tmp" NEOMOON_RELEASE_REPO="$tmp/neomoon" NEOMOON_RELEASE_DOTFILES="$tmp/dotfiles" nu "$here/bin/neom-release" dry-run 2>&1) || fail "dry-run 3: $out"
echo "$out" | grep -q 'dsktd.token' || fail "the default org token file is not named: $out"
echo "$out" | grep -q 'secret-token-value' && fail "the token was printed"
echo "$out" | grep -q 'publish workflow' || fail "the plan lacks the publish workflow check: $out"
echo "ok   neom-release dry-run: default org token, publish workflow step"

# The guard: a remote tree this history never had is refused, naming the differing paths
g=$tmp/g; mkdir -p "$g"
git init -q -b main --bare "$g/hremote.git"; git init -q -b main --bare "$g/dremote.git"
git clone -q "$g/hremote.git" "$g/neomoon" 2>/dev/null; git clone -q "$g/dremote.git" "$g/dots" 2>/dev/null
echo one > "$g/neomoon/f"; git -C "$g/neomoon" add f; git -C "$g/neomoon" commit -q -m one
git -C "$g/neomoon" push -q origin main
echo one > "$g/dots/f"; git -C "$g/dots" add f; git -C "$g/dots" commit -q -m one
git -C "$g/dots" branch -m nixnixnix; git -C "$g/dots" push -q origin nixnixnix
gcheck() { HOME="$tmp" NEOMOON_RELEASE_REPO="$g/neomoon" NEOMOON_RELEASE_DOTFILES="$g/dots" nu "$here/bin/neom-release" guard 2>&1; }
out=$(gcheck) || fail "guard refused a remote the history has: $out"
echo "ok   neom-release guard: a published tree this history has passes"
# somebody published work the history never had
git clone -q -b nixnixnix "$g/dremote.git" "$g/other" 2>/dev/null; echo extra > "$g/other/newfile"
git -C "$g/other" add newfile; git -C "$g/other" commit -q -m extra; git -C "$g/other" push -q origin nixnixnix
if out=$(gcheck); then fail "guard let a dotfiles remote through that history never had: $out"; fi
echo "$out" | grep -q 'newfile' || fail "the refusal does not name the differing path: $out"
echo "ok   neom-release guard: a dotfiles remote with unknown work is refused, paths named"
# the local branch takes the remote's work in: passes again
git -C "$g/dots" pull -q --ff-only origin nixnixnix
out=$(gcheck) || fail "guard refused after the branch took the remote's work: $out"
git clone -q "$g/hremote.git" "$g/hother" 2>/dev/null; echo more > "$g/hother/morefile"
git -C "$g/hother" add morefile; git -C "$g/hother" commit -q -m more; git -C "$g/hother" push -q origin main
if out=$(gcheck); then fail "guard let a Neomoon origin through that main never had: $out"; fi
echo "$out" | grep -q 'morefile' || fail "the Neomoon refusal does not name the path: $out"
echo "ok   neom-release guard: Neomoon origin with unknown work is refused"
out=$(HOME="$tmp" NEOMOON_RELEASE_REPO="$g/neomoon" NEOMOON_RELEASE_DOTFILES="$g/dots" nu "$here/bin/neom-release" dry-run 2>&1) || fail "dry-run: $out"
echo "$out" | grep -q 'guard' || fail "dry-run shows no guard verdict: $out"
echo "ok   neom-release dry-run: shows the guard verdict"

# Publishing adds commits and never rewrites. Here the remote starts as a squash: other ids, the same tree
p=$tmp/p; mkdir -p "$p"; git init -q -b main --bare "$p/remote.git"; git clone -q "$p/remote.git" "$p/repo" 2>/dev/null
pc() { echo "$1" > "$p/repo/f"; git -C "$p/repo" add -A; git -C "$p/repo" commit -q -m "$1" -m "body of $1"; }
pc private; pc one
squash=$(git -C "$p/repo" commit-tree 'HEAD^{tree}' -m squash); git -C "$p/repo" push -q origin "$squash:refs/heads/main"
pc two; git -C "$p/repo" commit -q --amend --no-edit --author 'other <o@example.invalid>' --date '2026-01-02T03:04:05+02:00'; pc three
publish() { HOME="$tmp" nu -c "source '$here/bin/neom-release'; push '$p/repo' origin (next-publish '$p/repo' (remote-head '$p/repo' origin main) main) main" 2>&1; }
subjects() { git -C "$p/remote.git" log --format=%s main | tr '\n' ' '; }
out=$(publish) || fail "publish onto a squash: $out"
[ "$(subjects)" = "three two squash " ] || fail "published history: $(subjects)"
said() { git -C "$1" log -1 --format='%an %ae %aI %cn %ce %cI %B' main~1; }
said "$p/repo" | grep -q '^other o@example.invalid 2026-01-02T03:04:05+02:00 ' || fail "the test's own commit: $(said "$p/repo")"
[ "$(said "$p/remote.git")" = "$(said "$p/repo")" ] || fail "a commit lost its author, date or body"
[ "$(git -C "$p/remote.git" rev-parse 'main^{tree}')" = "$(git -C "$p/repo" rev-parse 'main^{tree}')" ] || fail "the published tree is not main's"
was=$(git -C "$p/remote.git" rev-parse main); pc four
out=$(publish) || fail "the next publish: $out"
[ "$(git -C "$p/remote.git" rev-parse main~1)" = "$was" ] || fail "the next publish rewrote what was published"
# a main that contains the published commit goes out as it is
git -C "$p/repo" fetch -q origin main; git -C "$p/repo" reset -q --hard FETCH_HEAD; pc five
out=$(publish) || fail "publish a main on top: $out"
[ "$(git -C "$p/remote.git" rev-parse main)" = "$(git -C "$p/repo" rev-parse main)" ] || fail "main was copied for nothing"
echo "ok   neom-release: new commits go on top, the private history stays private"
# another host's private history comes in with a join: the published commits and what came after them go out, no more
j=$tmp/j; mkdir -p "$j"; git init -q -b main --bare "$j/remote.git"; git clone -q "$j/remote.git" "$j/repo" 2>/dev/null
jg() { git -C "$j/repo" "$@"; }
jc() { echo "$2" > "$j/repo/$1"; jg add -A; jg commit -q -m "$2"; }
jc f private; jc f one; jg branch theirs
jg checkout -q --orphan pub; jg commit -q -m published; jg push -q origin HEAD:refs/heads/main; jg branch -f main; jg checkout -q main
jc mine ours; jg checkout -q theirs; jc yours theirs; jg checkout -q main
jg merge -q --allow-unrelated-histories -m join theirs
jpublish() { HOME="$tmp" nu -c "source '$here/bin/neom-release'; push '$j/repo' origin (next-publish '$j/repo' (remote-head '$j/repo' origin main) main) main" 2>&1; }
out=$(jpublish) || fail "publish a join: $out"
[ "$(git -C "$j/remote.git" log --format=%s main | sort | tr '\n' ' ')" = "join ours published theirs " ] || fail "a join published: $(git -C "$j/remote.git" log --format=%s main | tr '\n' ' ')"
[ "$(git -C "$j/remote.git" rev-parse 'main^{tree}')" = "$(jg rev-parse 'main^{tree}')" ] || fail "the published join has another tree"
[ "$(git -C "$j/remote.git" log -1 --format=%P main | wc -w)" = 2 ] || fail "the join is no longer one"
jc mine later; out=$(jpublish) || fail "publish after a join: $out"
[ "$(git -C "$j/remote.git" rev-list --count main)" = 5 ] || fail "after a join: $(git -C "$j/remote.git" log --format=%s main | tr '\n' ' ')"
echo "ok   neom-release: a join with another host publishes none of its private history"
# an ignored file that a later commit removes would still be in the published history
echo local.nix > "$p/repo/.gitignore"; echo secret > "$p/repo/local.nix"; git -C "$p/repo" add -f local.nix; pc leak
git -C "$p/repo" rm -q --cached local.nix; pc removed
out=$(HOME="$tmp" nu -c "source '$here/bin/neom-release'; leaks '$p/repo' origin main main Neomoon | get text" 2>&1) || fail "leaks: $out"
echo "$out" | grep -q 'REFUSED.*local.nix' || fail "a leak in between is not seen: $out"
echo "ok   neom-release guard: an ignored file in a commit that goes out refuses"

# Leak: a tracked file that .gitignore lists refuses the release (guard exits nonzero), nothing pushed
echo local.nix > "$tmp/dotfiles/.gitignore"; echo secret > "$tmp/dotfiles/local.nix"
git -C "$tmp/dotfiles" add .gitignore; git -C "$tmp/dotfiles" add -f local.nix; git -C "$tmp/dotfiles" commit -q -m leak
git -C "$tmp/dotfiles" branch -f nixnixnix HEAD
out=$(HOME="$tmp" NEOMOON_RELEASE_REPO="$tmp/neomoon" NEOMOON_RELEASE_DOTFILES="$tmp/dotfiles" nu "$here/bin/neom-release" guard 2>&1) && fail "guard passed with an ignored file: $out"
echo "$out" | grep -q 'REFUSED, nixnixnix contains ignored local files: local.nix' || fail "no leak verdict: $out"
echo "ok   neom-release guard: an ignored file in the tree refuses"
out=$(HOME="$tmp" NEOMOON_RELEASE_REPO="$tmp/neomoon" NEOMOON_RELEASE_DOTFILES="$tmp/dotfiles" nu "$here/bin/neom-release" 2>&1) && fail "released with the dotfiles on another branch: $out"
echo "$out" | grep -q 'dotfiles is not on nixnixnix' || fail "the wrong branch is not named: $out"
echo "ok   neom-release: a checkout on another branch refuses"
