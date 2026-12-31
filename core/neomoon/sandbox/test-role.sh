#!/bin/sh
# sh test-role.sh <folder> [plain]: make what the test role needs under <folder> and write its spec,
# <folder>/role.json. `plain` is for a container (no pasta, no systemd). Neomoon's own state goes to
# a folder beside these, such as <folder>/state. CLAUDE names the claude binary if not the newest
# installed one, PACKAGES more flake references for its PATH, SPEC another file for the spec. PROGRAM=1
# is for service.py, which puts a program in claude's place: no claude is looked for and no store made.
set -eu
here=$(cd "$(dirname "$0")" && pwd -P)
mkdir -p "$1"
w=$(cd "$1" && pwd -P)
mode=${2:-unit}

claude=${CLAUDE:-}
[ -z "${PROGRAM:-}" ] || claude=/dev/null
if [ -z "$claude" ]; then
	for c in "$HOME"/.local/share/claude/versions/*; do [ -f "$c" ] && claude=$c; done
fi
# a host without its own has the one of 1.0's containers. A copy, as they update and can write it; find
# follows no link they may have put there
if [ -z "$claude" ] && v=$(podman volume inspect --format '{{.Mountpoint}}' claude-code 2>/dev/null); then
	newest=$(find "$v/versions" -maxdepth 1 -type f | sort -V | tail -n1)
	if [ -n "$newest" ]; then
		claude=$w/claude
		cp "$newest" "$claude.new"
		chmod 755 "$claude.new"
		mv "$claude.new" "$claude"
	fi
fi
[ -n "$claude" ] || { echo "no claude binary: set CLAUDE" >&2; exit 2; }
claude=$(readlink -f "$claude")

mkdir -p "$w/home" "$w/etc/nix" "$w/roots"
# every store path named below has a GC root
get() {
	name=$1
	shift
	nix build --out-link "$w/roots/$name" --print-out-paths "$@"
}
tools=$(get tool nixpkgs#bash nixpkgs#coreutils nixpkgs#nix nixpkgs#curl.bin nixpkgs#cacert nixpkgs#glibc.out nixpkgs#gitMinimal nixpkgs#gnugrep nixpkgs#gnused nixpkgs#findutils ${PACKAGES:-} | xargs readlink -f) # some outputs are links, which the role could turn elsewhere
bubblewrap=$(get bwrap nixpkgs#bubblewrap)
bwrap=$bubblewrap/bin/bwrap
pasta=$(get pasta nixpkgs#passt | head -n1)/bin/pasta
libseccomp=$(get seccomp nixpkgs#libseccomp.lib)/lib/libseccomp.so.2
python=$(get python nixpkgs#python3 | head -n1)/bin/python3
path= cert= glibc= bash= coreutils=
for t in $tools; do
	path=$path${path:+:}$t/bin
	case $t in
	*-nss-cacert-*) cert=$t/etc/ssl/certs/ca-bundle.crt ;;
	*-glibc-*) [ -e "$t/lib/ld-linux-x86-64.so.2" ] && glibc=$t ;;
	*-bash-*) [ -e "$t/bin/sh" ] && bash=$t ;;
	*-coreutils-*) [ -e "$t/bin/cat" ] && coreutils=$t ;;
	esac
done
[ -n "$cert" ] && [ -n "$glibc" ] && [ -n "$bash" ] && [ -n "$coreutils" ] || { echo "a tool is missing: $tools" >&2; exit 2; }

# the sandbox's own store
# shellcheck disable=SC2086
[ -n "${PROGRAM:-}" ] || nix copy --no-check-sigs --to "local?root=$w/store" $tools "$bubblewrap"
# the host's own files over those claude and its cage run: the role can write its store, and claude runs outside the cage. The
# folder is a mount too, as one that is none could be moved away with all in it
# shellcheck disable=SC2086
own=$(nix path-info -r $tools "$bubblewrap" | sort -u | sed 's/.*/, "&"/' | tr -d '\n')

echo "role:x:1000:100::/home/role:/bin/sh" >"$w/etc/passwd"
echo "users:x:100:" >"$w/etc/group"
echo "127.0.0.1 localhost" >"$w/etc/hosts"
printf 'experimental-features = nix-command flakes\nbuild-users-group =\n' >"$w/etc/nix/nix.conf"
# pasta's resolver address, or the container's own file
if [ "$mode" = plain ]; then cat /etc/resolv.conf >"$w/etc/resolv.conf"; else echo "nameserver 169.254.1.1" >"$w/etc/resolv.conf"; fi
"$python" -I "$here/bpf.py" "$libseccomp" "$here/../../../seccomp.json" "$w/filter" "$mode"

echo "You are the test role. Your call sign is heron-417." >"$w/guide.md"

spec=${SPEC:-$w/role.json}
cat >"$spec" <<EOF
{
  "role": "test",
  "model": "haiku",
  "home": "$w/home",
  "ro": ["$w/etc:/etc", "$claude:/opt/claude"$own],
  "rw": ["$w/store/nix:/nix", "$w/store/nix/store:/nix/store"],
  "ports": [],
  "limits": {"memory": "4G", "tasks": 512, "cpus": "0-1"},
  "env": {"PATH": "$path", "SHELL": "$bash/bin/bash", "SSL_CERT_FILE": "$cert", "NIX_SSL_CERT_FILE": "$cert", "CURL_CA_BUNDLE": "$cert"},
  "links": {"/lib64/ld-linux-x86-64.so.2": "$glibc/lib/ld-linux-x86-64.so.2"},
  "claude": "/opt/claude",
  "tools": {"bwrap": "$bwrap", "pasta": "$pasta", "sh": "$bash/bin/sh", "cat": "$coreutils/bin/cat"},
  "filter": "$w/filter",
  "prompt": ["$w/guide.md"]
}
EOF
[ -n "${SPEC:-}" ] || echo "spec: $spec"
