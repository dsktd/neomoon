# neomoon-v2-add <checkout> [<commit>] | <store path>: add a generation to 2.0's trial
# (docs/operating.md). A checkout is built as it is, or at <commit>. nix/v2-trial.nix sets
# NEOMOON_V2_GENERATIONS, the folder the starter watches, above this text.
usage() {
	echo "usage: neomoon-v2-add <checkout> [<commit>] | <store path>" >&2
	exit 2
}
if [ $# -lt 1 ] || [ $# -gt 2 ]; then usage; fi
gen=$NEOMOON_V2_GENERATIONS
case $1 in
/nix/store/*)
	[ $# = 1 ] || usage
	installable=$1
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

mkdir -p "$gen/roots" "$HOME/claude/.services/locks"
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
flock "$HOME/claude/.services/locks/build.lock" nice -n 19 \
	nix --extra-experimental-features 'nix-command flakes' build --out-link "$gen/roots/$n" "$installable"
store=$(readlink -f "$gen/roots/$n")
if [ ! -x "$store/bin/neomoon" ]; then
	rm "$gen/roots/$n"
	echo "no bin/neomoon in $store: not added" >&2
	exit 1
fi
ln -sfn "$store" "$gen/.new"
mv -T "$gen/.new" "$gen/$n"
echo "generation $n: $store"

# Remove old ones. Kept: the newest five, the newest that proved good and is not bad since (the
# starter's way back) and any that a process runs.
proved=
if [ -f "$gen/verdicts.json" ]; then
	for m in $(jq -r '((.good // []) - [.bad // {} | keys[] | tonumber]) | sort | reverse | .[]' "$gen/verdicts.json"); do
		if [ -e "$gen/$m" ]; then
			proved=$m
			break
		fi
	done
fi
i=0
for m in $(numbers "$gen"); do
	i=$((i + 1))
	if [ "$i" -le 5 ] || [ "$m" = "$proved" ]; then continue; fi
	# a word of some command line; -s, as a process may end while it is read
	if grep -qszxF -- "$gen/$m/bin/neomoon" /proc/[0-9]*/cmdline; then continue; fi
	rm -f -- "$gen/$m" "$gen/roots/$m"
	echo "generation $m removed"
done
# a root without its generation is what an add that was cut off leaves
for m in $(numbers "$gen/roots"); do
	if [ ! -e "$gen/$m" ]; then rm -f -- "$gen/roots/$m"; fi
done
