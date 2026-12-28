#!/usr/bin/env python3
''''exec python3 "$0" "$@" # sh runs this line; Python sees a string '''
"""Shim over `neomoond approve`, the PermissionRequest hook. Without a neomoond it says so and exits
127, which Claude Code takes as a hook that did not decide: its own prompt stays. A Python file on
purpose: callers run it as `sh <this file>` or `python3 <this file>`; stdin passes through."""

import os
import shutil
import sys

neomoond = shutil.which(os.environ.get("NEOMOOND") or "neomoond")
if not neomoond:
    print("permission-hook: no neomoond on PATH", file=sys.stderr)
    sys.exit(127)
os.execv(neomoond, [neomoond, "approve", *sys.argv[1:]])
