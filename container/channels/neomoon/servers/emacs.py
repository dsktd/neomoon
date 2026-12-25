#!/usr/bin/env python3
"""Emacs MCP server (stdio): each entry of Neomoon's Emacs API as a typed tool.

Nothing is defined here: the tools are generated from the registry of
container/emacs-next/neomoon-core.el (`api schema`), and a call is forwarded as the entry and its
`key value` words, so no text a caller passes is evaluated as Lisp. Every call goes through
`neomoond rpc call`, which picks the daemon (NEOMOON_EMACS_TARGET, or a tool's neomacs_slot for any
slot), guards the slot the user is not in and owns the emacsclient fallback; its refusal is passed
on as it is. Raw eval is not a tool.

COCKPIT_OBJECTS (space separated) narrows the tools to those objects; default all.
"""

import importlib.util
import json
import os
import re
import subprocess
import sys

SERVICE = os.path.expanduser("~/claude/.services/emacs")
CACHE = os.path.join(SERVICE, "api-schema.json")
TIMEOUT = 20
HIDDEN = ("api list", "api schema")
JSON_TYPES = {"int": "integer", "bool": "boolean"}
SYMBOL = "^[a-z][a-z0-9-]*$"
ROLE = os.environ.get("NEOMOON_ROLE") or os.environ.get("CLAUDE_ROLE") or "manager"
INSTRUCTIONS = (
    "Typed calls into Neomoon's Emacs daemon, one tool per entry of its API registry "
    "(the same entries as `neomoond rpc call`). Prefer these over emacsclient --eval."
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


def services_dir():
    return os.path.expanduser("~/claude/.services")


class Daemon:
    """Neomoon's Emacs, reached through `neomoond rpc call`."""

    def call(self, words, slot=None):
        """(ok, body) of one registry call, to SLOT (a name or an older word) when given."""
        slot = slot or os.environ.get("NEOMOON_EMACS_SLOT")
        env = dict(os.environ, NEOMOON_EVAL_KIND="emacs-mcp")
        if slot:
            table = editor_slots.load(services_dir())
            entry = editor_slots.find(table, slot)
            if entry is None:
                return False, f"refused: no slot {slot}, one of: {', '.join(editor_slots.names(table))}; nothing sent"
            # The id, never the name: the target "dev" means editor/dev's slot
            env["NEOMOON_EMACS_TARGET"] = entry["id"]
        try:
            p = subprocess.run(
                ["neomoond", "rpc", "call"] + words,
                capture_output=True,
                timeout=TIMEOUT + 10,
                env=env,
                check=False,
            )
        except (OSError, subprocess.TimeoutExpired) as e:
            return False, f"timeout: neomoond rpc call: {e}"
        if p.returncode == 0:
            return True, p.stdout.decode(errors="replace").removesuffix("\n")
        return False, p.stderr.decode(errors="replace").strip()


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
        table = editor_slots.load(services_dir())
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


if __name__ == "__main__":
    Server(Registry(Daemon(), os.environ.get("COCKPIT_OBJECTS", "").split())).serve(
        sys.stdin, sys.stdout
    )
