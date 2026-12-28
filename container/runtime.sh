# Sourced by entrypoint.sh, before anything needs a tool. NEOMOON_RUNTIME (run.nu) names the
# flake's `runtime` package in the host's store: it is copied into this container's store and made
# the profile the image's PATH has. `runtime` is its bin then, and empty when there is none or it
# could not be taken: the programs are then the image's and those installed here, and a profile that
# another container left is off PATH. Never fatal.
runtime=
runtime_profile=${NEOMOON_RUNTIME_PROFILE:-/nix/var/nix/profiles/runtime}
if [ -n "${NEOMOON_RUNTIME:-}" ]; then
	if nix-store --realise "$NEOMOON_RUNTIME" >/dev/null && (
		flock 9 && nix-env --profile "$runtime_profile" --set "$NEOMOON_RUNTIME"
	) 9>"${NEOMOON_NIX_LOCK:-/nix/var/claude-nix-profile.lock}"; then
		runtime=$runtime_profile/bin
	else
		echo "entrypoint: $NEOMOON_RUNTIME could not be taken from the host's store; using the image tools" >&2
	fi
fi
PATH=:$PATH:
while :; do
	case $PATH in
	*":$runtime_profile/bin:"*) PATH=${PATH%%":$runtime_profile/bin:"*}:${PATH#*":$runtime_profile/bin:"} ;;
	*) break ;;
	esac
done
PATH=${PATH#:}
PATH=${PATH%:}
export PATH="/opt/neomoon/shims:$HOME/.local/bin:${runtime:+$runtime:}$PATH"
