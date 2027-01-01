# neomoon-v2-add <checkout> [<commit>] | <store path>: add a generation to 2.0's trial
# (docs/operating.md). A checkout is built as it is, or at <commit>; a launcher in the store
# as the source it is. The flake's package `neomoon-v2-add`: a home-manager switch runs it with the package
# that came with the configuration (nix/v2-trial.nix), and `neom move` with the launcher.
usage() {
	echo "usage: neomoon-v2-add <checkout> [<commit>] | <store path>" >&2
	exit 2
}
if [ $# -lt 1 ] || [ $# -gt 2 ]; then usage; fi
gen=$HOME/.local/state/neomoon-v2/generations
turn=(neom-turn -- nice -n 19)
case $1 in
/nix/store/*)
	if [ -f "$1/flake.nix" ]; then
		installable="path:$1#neomoon-v2"
	else
		installable=$1
		turn=() # it is built already: no wait for a build that is not ours
	fi
	[ $# = 1 ] || usage
	;;
*)
	checkout=$(realpath -e -- "$1")
	if [ $# = 2 ]; then
		rev=$(git -C "$checkout" rev-parse --verify "$2^{commit}")
		installable="git+file://$checkout?rev=$rev#neomoon-v2"
	else
		installable="$checkout#neomoon-v2"
	fi
	;;
esac

mkdir -p "$gen/roots"
# one at a time: a number is taken once
exec 9>"$gen/.add.lock"
flock 9

# the numbers of the generations, newest first
numbers() {
	for entry in "$1"/*; do
		if [[ ${entry##*/} =~ ^[0-9]+$ ]]; then echo "${entry##*/}"; fi
	done | sort -rn
}
# a number that was judged is never used again, as the verdict would go with it
judged=0
if [ -f "$gen/verdicts.json" ]; then
	judged=$(jq '[(.bad // {} | keys[] | tonumber), (.good // [])[]] | max // 0' "$gen/verdicts.json")
fi
n=$({
	numbers "$gen"
	numbers "$gen/roots"
	echo "$judged"
} | sort -rn | head -n1)
n=$((n + 1))

# the link that nix makes is the garbage collector's root, so it stays where it is made
"${turn[@]}" \
	nix --extra-experimental-features 'nix-command flakes' build --out-link "$gen/roots/$n" "$installable"
store=$(readlink -f "$gen/roots/$n")
if [ ! -x "$store/bin/neomoon" ]; then
	rm "$gen/roots/$n"
	echo "no bin/neomoon in $store: not added" >&2
	exit 1
fi
# one that the newest generation already is, and was not refused, is not added again
newest=$(numbers "$gen" | head -n1)
if [ -n "$newest" ] && [ "$(readlink "$gen/$newest")" = "$store" ] &&
	{ [ ! -f "$gen/verdicts.json" ] || ! jq -e --arg n "$newest" '.bad // {} | has($n)' "$gen/verdicts.json" >/dev/null; }; then
	rm "$gen/roots/$n"
	echo "generation $newest is this one: $store"
	exit 0
fi
ln -sfn "$store" "$gen/.new"
mv -T "$gen/.new" "$gen/$n"
echo "generation $n: $store"

# Remove old ones. Kept: the newest five, the newest that proved good and is not bad since (the
# starter's way back), any that a process runs and any that a session or service of 2.0 mounts.
proved=
if [ -f "$gen/verdicts.json" ]; then
	for m in $(jq -r '((.good // []) - [.bad // {} | keys[] | tonumber]) | sort | reverse | .[]' "$gen/verdicts.json"); do
		if [ -e "$gen/$m" ]; then
			proved=$m
			break
		fi
	done
fi
# the specs of those that are to run, one that rests just now too: it starts from the same spec again
db=$HOME/.local/state/neomoon-v2/state/store.sqlite
wanted=
if [ -f "$db" ]; then wanted=$(sqlite3 -cmd '.timeout 5000' "$db" 'SELECT spec FROM wanted'); fi
mapfile -t specs <<<"$wanted"
i=0
for m in $(numbers "$gen"); do
	i=$((i + 1))
	if [ "$i" -le 5 ] || [ "$m" = "$proved" ]; then continue; fi
	# a word of some command line; -s, as a process may end while it is read
	if grep -qszxF -- "$gen/$m/bin/neomoon" /proc/[0-9]*/cmdline; then continue; fi
	if grep -qsF -- "$(readlink "$gen/$m")/" "${specs[@]}"; then continue; fi
	rm -f -- "$gen/$m" "$gen/roots/$m"
	echo "generation $m removed"
done
# a root without its generation is what an add that was cut off leaves
for m in $(numbers "$gen/roots"); do
	if [ ! -e "$gen/$m" ]; then rm -f -- "$gen/roots/$m"; fi
done
