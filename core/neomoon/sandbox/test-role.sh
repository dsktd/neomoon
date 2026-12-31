#!/bin/sh
# sh test-role.sh <folder> [plain]: make what the test role needs under <folder> and write its spec,
# <folder>/role.json. `plain` is for a container (no pasta, no systemd). Neomoon's own state goes to
# a folder beside these, such as <folder>/state. CLAUDE names the claude binary if not the newest
# installed one, PACKAGES more tools for its PATH, SPEC another file for the spec. PROGRAM=1
# is for service.py, which puts a program in claude's place: no claude is looked for (PROGRAM=claude does look: that program
# starts it), and no store made unless STORE is set.
#
# The tools are those of the generation that this file is in (flake.nix, neomoon-v2-tools), and stay as long as it does.
set -eu
here=$(cd "$(dirname "$0")" && pwd -P)
mkdir -p "$1"
w=$(cd "$1" && pwd -P)
mode=${2:-unit}

claude=${CLAUDE:-}
[ "${PROGRAM:-}" != 1 ] || claude=/dev/null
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

mkdir -p "$w/home" "$w/etc/nix"
tool() { readlink -e "$here/../../../tools/$1" || { echo "no tool $1 beside $here: run the copy in a generation" >&2; exit 2; }; }
bash=$(tool bash)
coreutils=$(tool coreutils)
glibc=$(tool glibc)
cert=$(tool cacert)/etc/ssl/certs/ca-bundle.crt
bubblewrap=$(tool bubblewrap)
bwrap=$bubblewrap/bin/bwrap
pasta=$(tool passt)/bin/pasta
libseccomp=$(tool libseccomp)/lib/libseccomp.so.2
python=$(tool python3)/bin/python3
tools= path=
for name in bash coreutils nix curl cacert glibc gitMinimal gnugrep gnused findutils ${PACKAGES:-}; do
	t=$(tool "$name") # what the name leads to: the role could turn a link elsewhere
	tools="$tools $t"
	path=$path${path:+:}$t/bin
done

# the sandbox's own store
# shellcheck disable=SC2086
[ -n "${PROGRAM:-}" ] && [ -z "${STORE:-}" ] || nix copy --no-check-sigs --to "local?root=$w/store" $tools "$bubblewrap"
# the host's own files over those claude and its cage run: the role can write its store, and claude runs outside the cage. The
# folder is a mount too, as one that is none could be moved away with all in it
# shellcheck disable=SC2086
own=$(nix path-info -r $tools "$bubblewrap" | sort -u | sed 's/.*/, "&"/' | tr -d '\n')

echo "role:x:1000:100::/home/role:/bin/sh" >"$w/etc/passwd"
echo "users:x:100:" >"$w/etc/group"
echo "127.0.0.1 localhost" >"$w/etc/hosts"
# the host's time zone: a copy of the file, which the link there leads to; there is no zoneinfo inside for a TZ name
[ ! -e /etc/localtime ] || cat /etc/localtime >"$w/etc/localtime"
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
