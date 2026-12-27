"""neom_events: the Python helper that puts an event on the Neomoon event log.

    from neom_events import emit
    emit("worker", "worker.start", "run1", {"cap": 2.0})   # src, kind, key, data

It runs the shell helper (neom-emit.sh, next to this file; NEOMOON_EMIT_SH overrides) in a child that
hands the event to `neomoond events emit` in the background, so the caller waits for nothing. Any
failure is the shell helper's to log once (NEOMOON_EMIT_LOG); here it only means no event: emit
never raises and returns nothing.
"""

import json
import os
import subprocess
from pathlib import Path

SCRIPT = '. "$0"; neom_emit_json "$1"'


def emit(src, kind, key, data=None):
    helper = os.environ.get("NEOMOON_EMIT_SH") or str(
        Path(__file__).resolve().with_name("neom-emit.sh")
    )
    event = json.dumps(
        {"src": src, "kind": kind, "key": str(key), "data": data},
        separators=(",", ":"),
    )
    try:
        subprocess.run(
            ["sh", "-c", SCRIPT, helper, event],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=5,
            check=False,
        )
    except (OSError, subprocess.SubprocessError, ValueError):
        pass
