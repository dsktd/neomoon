#!/bin/sh
# sh service.sh <folder> <run>: in its sandbox, a service of the manager's container that 2.0 runs (service.py makes the
# sandbox). <folder> is the service's in ~/claude/.services, <run> its program, which with the word `check` only says
# whether it could do its work.
#
# One side runs it. The folder's `only` file says which: `2.0`, or none for the manager's container, whose claude-services
# goes by the same file. The lock on `turn` is held for as long as this runs, and by service.py while it hands over, so what
# is started here meanwhile waits for its turn. `ready` says that it could start.
# Any role can put a link in the folder, to a file that the sandbox can write. So no write goes through one: `set -C` has `>`
# make a file only where there is none, not even a link (O_EXCL); `turn`, whose lock others share, is only ever read; and
# `log`, which goes on as the same file, is written only once what was opened is seen to be it.
set -uC
cd "$1" || exit 1
run=$2
# what a run that was killed left behind
[ "$(cat pid 2>/dev/null)" != 2.0 ] || rm -f pid
sh "$run" check || exit 1
rm -f ready
: >ready || exit 1
[ -e turn ] || : >turn
exec 9<turn || exit 1
flock 9
only=$(cat only 2>/dev/null || echo "the manager's container")
[ "$only" = 2.0 ] || {
	echo "not started: its \`only\` file names $only" >&2; exit 1
}
# a number is a process of the container's copy
case $(cat pid 2>/dev/null) in '' | 2.0) ;; *)
	echo "not started: the container's copy runs" >&2; exit 1
	;;
esac

# From here on as claude-services does it, for those who read these files: the doctor, the error watch, `claude-services
# logs`. No number in `pid`: a stop in the container would signal that process there.
rm -f pid
echo 2.0 >pid || exit 1
[ ! -L log ] || rm -f log
exec 8>>log || exit 1
[ "$(readlink "/proc/$$/fd/8")" = "$(pwd -P)/log" ] || {
	echo "not started: \`log\` is a link" >&2; rm -f pid; exit 1
}
# cut in place: errwatch has a mount of this file
[ "$(wc -c <log)" -gt 8388608 ] && : >|"/proc/$$/fd/8"
exec >&8 2>&1 8>&-
echo "claude-services: starting $(date -Is)"
set -a
# shellcheck disable=SC1091
[ -f env ] && . ./env
set +a
sh "$run" 9>&-
code=$?
echo "claude-services: exit $code $(date -Is)"
rm -f pid
exit $code
