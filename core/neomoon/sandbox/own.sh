#!/bin/sh
# sh own.sh [check]: in its sandbox and its folder, a service of the user's own (service.py, `own_service`). Its `run` was
# written for the container and knows no `check`.
[ "${1:-}" != check ] || exec test -x ./run
exec ./run
