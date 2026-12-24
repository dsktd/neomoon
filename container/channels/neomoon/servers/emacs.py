#!/usr/bin/env python3
"""Emacs MCP server (stdio): each entry of Neomoon's Emacs API as a typed tool.

Nothing is defined here: the tools are generated from the registry of
container/emacs-next/neomoon-core.el (`api schema`), and a call is forwarded as the entry and its
`key value` words, so no text a caller passes is evaluated as Lisp. A call goes to the
primary daemon (`neom editor use`, ~/claude/.services/editor/use), never another one
that happens to run, or to another Neomacs slot, by default the dev slot (agents by default; NEOMOON_EMACS_TARGET=live|dev
overrides, and a tool's neomacs_slot names any slot), through `neomoond rpc call` (the bus; its emacsclient fallback and the
fallback.jsonl note are there, nowhere else). Raw eval is not a tool.

COCKPIT_OBJECTS (space separated) narrows the tools to those objects; default all.
"""

import importlib.util
import json
import os
import re
import subprocess
import sys
import time

SERVICE = os.path.expanduser("~/claude/.services/emacs")
CACHE = os.path.join(SERVICE, "api-schema.json")
TIMEOUT = 20
HIDDEN = ("api list", "api schema")
JSON_TYPES = {"int": "integer", "bool": "boolean"}
SYMBOL = "^[a-z][a-z0-9-]*$"
ROLE = os.environ.get("NEOMOON_ROLE") or os.environ.get("CLAUDE_ROLE") or "manager"
INSTRUCTIONS = (
    "Typed calls into Neomoon's Emacs daemon, one tool per entry of its API registry "
    "(the same entries as the homun-emacs command). Prefer these over emacsclient --eval."
)


def slots_lib():
    """container/editor_slots.py: the launcher checkout's, else (the installed plugin) /opt/homun's."""
    here = os.path.dirname(os.path.realpath(__file__))
    for folder in (os.path.normpath(os.path.join(here, "..", "..", "..")), "/opt/homun"):
        path = os.path.join(folder, "editor_slots.py")
        if os.path.basename(folder) in ("container", "homun") and os.path.isfile(path):
            spec = importlib.util.spec_from_file_location("editor_slots", path)
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
            return module
    raise ImportError("no editor_slots.py beside the plugin or in /opt/homun")


editor_slots = slots_lib()


def default_services(services=None):
    return services or os.path.expanduser("~/claude/.services")


def linked(services, link):
    """The directory editor/LINK points at, or None."""
    path = os.path.join(services, "editor", link)
    return os.path.realpath(path) if os.path.islink(path) else None


def slot_target(word, services=None):
    """What NEOMOON_EMACS_TARGET says for the slot WORD: "live" for the active one, "dev" for the one
    editor/dev names, else its id (guarded like dev; never its name, "dev" means editor/dev's
    slot); None for no slot."""
    services = default_services(services)
    table = editor_slots.load(services)
    slot = editor_slots.find(table, word)
    if slot is None:
        return None
    for link, target in (("active", "live"), ("dev", "dev")):
        if editor_slots.by_service(table, linked(services, link) or "") == slot:
            return target
    return slot["id"]


def no_slot(word, services=None):
    table = editor_slots.load(default_services(services))
    return f"refused: no slot {word}, one of: {', '.join(editor_slots.names(table))}; nothing sent"


def staged(slot=None):
    """True when calls go to a slot that is not the active one (the rpc call resolves the same way: a
    SLOT, or the NEOMOON_EMACS_SLOT env, wins; else the NEOMOON_EMACS_TARGET env, else dev for an agent
    a session started, else live). The emacsclient fallback below reaches the active daemon only, so
    such a call never uses it."""
    slot = slot or os.environ.get("NEOMOON_EMACS_SLOT")
    if slot and slot_target(slot) is not None:
        return slot_target(slot) != "live"
    target = os.environ.get("NEOMOON_EMACS_TARGET")
    if target:
        return target != "live"
    return bool(os.environ.get("CLAUDE_CODE_CHILD_SESSION"))


def dev_refusal(services=None, bus=None, slot=None):
    """Why a call to a slot that is not the active one must not be sent, or None: the development slot
    (editor/dev), else SLOT. The same checks as the guard of the rpc router, here too because the
    router is pinned on the host and an older one sends a dev call to live: the slot and editor/active
    name different Neomacs directories and sockets, and its daemon's registry reports a slot other
    than the active one."""
    services = default_services(services)
    bus = bus or os.path.join(os.environ.get("NEOMOON_BUS_DIR") or os.path.join(services, "bus"), "editor", "rpc")
    table = editor_slots.load(services)
    label = "dev" if slot is None else slot
    for link in ("dev", "active") if slot is None else ("active",):
        if linked(services, link) is None:
            path = os.path.join(services, "editor", link)
            return f"refused: dev call blocked, no link {path} (neom editor use writes it); nothing sent"
    active = linked(services, "active")
    if slot is None:
        dev = linked(services, "dev")
    else:
        entry = editor_slots.find(table, slot)
        if entry is None:
            return no_slot(slot, services)
        dev = os.path.realpath(os.path.join(services, entry["service"]))
    theirs = editor_slots.by_service(table, dev)
    if dev == active or theirs is None:
        return f"refused: dev call blocked, editor/{label} is {dev}, active {active}; nothing sent"
    socket = os.path.join(dev, "socket")
    stopped = f"noserver: {label} slot not running ({{}}); start its service: claude-services start {os.path.basename(dev)} in the editor container"
    if not os.path.exists(socket):
        return stopped.format("no socket")
    if os.path.realpath(socket) == os.path.realpath(os.path.join(active, "socket")):
        return f"refused: dev call blocked, the {label} socket is the active one's; nothing sent"
    try:
        with open(os.path.join(bus, f"registry-{theirs['bus']}.json")) as f:
            reported = json.load(f).get("slot")
    except (OSError, ValueError):
        return stopped.format("not serving the bus")
    mine = editor_slots.by_service(table, active)
    active_slot = mine["id"] if mine else ""
    if reported != theirs["id"] or reported == active_slot:
        return f"refused: dev call blocked, the dev daemon reports slot {reported!r}, the active slot is {active_slot!r}; nothing sent"
    return None


class Daemon:
    """The primary Neomoon daemon, reached through `neomoond rpc call` (which owns the fallback)."""

    def call(self, words, slot=None):
        """(ok, body) of one registry call, to SLOT (a or b) when given."""
        slot = slot or os.environ.get("NEOMOON_EMACS_SLOT")
        target = slot and slot_target(slot)
        if slot and target is None:
            return False, no_slot(slot)
        if staged(slot):
            why = dev_refusal(slot=None if target in (None, "dev") else target)
            if why:
                return False, why
        try:
            p = subprocess.run(
                ["neomoond", "rpc", "call"] + words,
                capture_output=True,
                timeout=TIMEOUT + 10,
                env=dict(os.environ, NEOMOON_EVAL_KIND="emacs-mcp",
                         **({"NEOMOON_EMACS_TARGET": target} if slot else {})),
                check=False,
            )
        except (OSError, subprocess.TimeoutExpired) as e:
            return False, f"timeout: neomoond rpc call: {e}"
        if p.returncode == 0:
            return True, p.stdout.decode(errors="replace").removesuffix("\n")
        why = p.stderr.decode(errors="replace").strip()
        if "not serving" in why and not staged(slot):
            # A neomoond older than its own fallback: do what the new one does
            self.note_fallback(why)
            return self.eval(words)
        return False, why

    @staticmethod
    def note_fallback(why):
        """One line in fallback.jsonl, beside the bus registry, which the doctor reads."""
        bus = os.environ.get("NEOMOON_BUS_DIR") or os.path.expanduser("~/claude/.services/bus")
        folder = os.path.join(bus, "editor", "rpc")
        try:
            os.makedirs(folder, exist_ok=True)
            with open(os.path.join(folder, "fallback.jsonl"), "a") as f:
                f.write(json.dumps({"ts": int(time.time()), "client": "emacs-mcp", "why": why[:200]}) + "\n")
        except OSError:
            pass

    def eval(self, words):
        """(ok, body) of the call as `(neomoon-rpc)` through emacsclient to the primary's socket."""
        services = os.path.expanduser("~/claude/.services")
        active = os.path.join(services, "editor", "active")
        if os.path.islink(active):
            # The active daemon's service directory (container/editor-socket keeps the link)
            socket = os.path.join(os.path.realpath(active), "socket")
        else:
            try:
                with open(os.path.join(services, "editor", "use")) as f:
                    gnu = f.read().strip() == "gnu"
            except OSError:
                gnu = False
            first = editor_slots.load(services)[0]["service"]
            socket = os.path.join(services, "emacs" if gnu else first, "socket")
        if not os.path.exists(socket):
            return False, f"noserver: the primary daemon serves neither the bus nor {socket}"
        wrapper = os.environ.get("NEOMOON_EVAL_WRAPPER") or "/opt/homun/homun-eval"
        cmd = ["python3", "-I", wrapper] if os.path.exists(wrapper) else ["emacsclient"]
        cmd += ["-s", socket, "--eval", "(neomoon-rpc)"]
        if any(w.startswith("-") for w in words):
            cmd.append("--")
        try:
            p = subprocess.run(
                cmd + words,
                capture_output=True,
                timeout=TIMEOUT,
                env=dict(os.environ, NEOMOON_EVAL_KIND="emacs-mcp"),
                check=False,
            )
        except (OSError, subprocess.TimeoutExpired) as e:
            return False, f"noserver: emacsclient failed: {e}"
        text = p.stdout.decode(errors="replace").strip()
        if p.returncode != 0 or not (len(text) >= 2 and text[0] == text[-1] == '"'):
            return False, "noserver: emacsclient failed: " + (p.stderr.decode(errors="replace").strip() or text)
        text = re.sub(
            r"\\(.)",
            lambda m: {"n": "\n", "t": "\t", "f": "\x0c", "e": "\x1b"}.get(m[1], m[1]),
            text[1:-1],
        )
        head, _, body = text.partition("\n")
        if head == "ok":
            return True, body
        return False, f"{head[4:] or head}: {body}"


class Tool:
    """One registry entry as an MCP tool."""

    def __init__(self, entry):
        self.entry = entry["name"]
        self.name = re.sub(r"[^a-z0-9]+", "_", self.entry)
        self.doc = entry["doc"]
        self.args = entry.get("args", [])
        self.caller = entry.get("caller", False)

    def described(self):
        required = [a["key"] for a in self.args if a.get("required")]
        schema = {
            "type": "object",
            "properties": {a["key"]: self.property(a) for a in self.args},
            "additionalProperties": False,
        }
        if required:
            schema["required"] = required
        table = editor_slots.load(default_services())
        ids = [s["id"] for s in table if s["id"] != s["name"]]
        schema["properties"]["neomacs_slot"] = {"type": "string", "enum": editor_slots.names(table) + ids,
                                        "description": "the Neomacs slot to ask (default: the usual one)"}
        return {"name": self.name, "description": self.doc, "inputSchema": schema}

    @staticmethod
    def property(arg):
        kind = arg["type"]
        if kind == "json":
            return {"description": "a JSON value (object or array)"}
        out = {"type": JSON_TYPES.get(kind, "string")}
        if kind == "enum":
            out["enum"] = arg["choices"]
        if kind == "symbol":
            out["pattern"] = SYMBOL
        if kind == "data":
            out["description"] = "Lisp data as text, e.g. (:value 1.0) or t"
        if "max" in arg:
            out["maximum"] = arg["max"]
        if "default" in arg:
            out["default"] = arg["default"]
        return out

    def words(self, given):
        """The call as words; raises ValueError on a value the wire cannot carry."""
        words = self.entry.split(" ")
        given = {k: v for k, v in given.items() if k != "neomacs_slot"}
        if "caller" in given:
            raise ValueError("caller: filled in by the server")
        for key, value in given.items():
            if value is None:
                continue
            if isinstance(value, (dict, list)):
                value = json.dumps(value)
            elif isinstance(value, bool):
                value = "yes" if value else "no"
            elif isinstance(value, float) and value.is_integer():
                value = int(value)
            if str(value) == "":
                raise ValueError(f"{key}: empty value")
            words += [key, str(value)]
        if self.caller:
            words += ["caller", ROLE]
        return words


class Registry:
    """The daemon's entries as tools; the last good list is kept for when it is down."""

    def __init__(self, daemon, objects):
        self.daemon = daemon
        self.objects = objects
        self.tools = {}

    def load(self):
        ok, body = self.daemon.call(["api", "schema"])
        try:
            if ok:
                entries = json.loads(body)
                self.keep(body)
            else:
                with open(CACHE) as f:
                    entries = json.load(f)
        except (OSError, ValueError):
            entries = []
        tools = [Tool(e) for e in entries if e["name"] not in HIDDEN]
        if self.objects:
            tools = [t for t in tools if t.entry.split(" ")[0] in self.objects]
        self.tools = {t.name: t for t in tools}
        return tools

    @staticmethod
    def keep(body):
        try:
            with open(CACHE + ".tmp", "w") as f:
                f.write(body)
            os.replace(CACHE + ".tmp", CACHE)
        except OSError:
            pass

    def call(self, name, given):
        """(ok, text) of the tool NAME called with the arguments GIVEN."""
        tool = self.tools.get(name) or {t.name: t for t in self.load()}.get(name)
        if tool is None:
            return False, f"no tool {name}"
        try:
            return self.daemon.call(tool.words(given), given.get("neomacs_slot"))
        except ValueError as e:
            return False, f"invalid: {e}"


class Server:
    """JSON-RPC over stdio, one message per line: initialize, ping, tools/list, tools/call."""

    def __init__(self, registry):
        self.registry = registry

    def result(self, method, params):
        if method == "initialize":
            return {
                "protocolVersion": params.get("protocolVersion", "2024-11-05"),
                "capabilities": {"tools": {}},
                "serverInfo": {"name": "emacs", "version": "1"},
                "instructions": INSTRUCTIONS,
            }
        if method == "ping":
            return {}
        if method == "tools/list":
            return {"tools": [t.described() for t in self.registry.load()]}
        if method == "tools/call":
            ok, text = self.registry.call(
                params.get("name"), params.get("arguments") or {}
            )
            return {"content": [{"type": "text", "text": text}], "isError": not ok}
        return None

    def reply(self, message):
        """The answer to one message, or None for a notification."""
        if "id" not in message:
            return None
        answer = {"jsonrpc": "2.0", "id": message["id"]}
        result = self.result(message.get("method"), message.get("params") or {})
        if result is None:
            answer["error"] = {
                "code": -32601,
                "message": f"no method {message.get('method')}",
            }
        else:
            answer["result"] = result
        return answer

    def serve(self, lines, out):
        for line in lines:
            try:
                message = json.loads(line)
            except ValueError:
                continue
            answer = self.reply(message) if isinstance(message, dict) else None
            if answer is not None:
                out.write(json.dumps(answer) + "\n")
                out.flush()


if __name__ == "__main__" and sys.argv[1:2] == ["dev-check"]:
    # For bin/neom-emacs: exit 1 with the reason when a dev call, or one to the slot named, must not be sent
    refusal = dev_refusal(slot=sys.argv[2] if len(sys.argv) > 2 else None)
    if refusal:
        sys.exit(refusal)
elif __name__ == "__main__":
    Server(Registry(Daemon(), os.environ.get("COCKPIT_OBJECTS", "").split())).serve(
        sys.stdin, sys.stdout
    )
