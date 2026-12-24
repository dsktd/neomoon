"""A language server for the tests: answers initialize, records what else comes, and answers nothing more.

lsp-stub.py <log>          answers initialize
lsp-stub.py <log> silent   answers nothing at all
"""
import json
import sys

log, silent = sys.argv[1], "silent" in sys.argv
while True:
    size = 0
    while line := sys.stdin.buffer.readline().strip():
        if line.lower().startswith(b"content-length:"):
            size = int(line.split(b":")[1])
    if not size:
        break
    msg = json.loads(sys.stdin.buffer.read(size))
    with open(log, "a") as out:
        out.write(msg.get("method", "reply") + "\n")
    if msg.get("method") == "initialize" and not silent:
        body = json.dumps({"jsonrpc": "2.0", "id": msg["id"], "result": {"capabilities": {
            "textDocumentSync": 1, "completionProvider": {"triggerCharacters": ["."]}, "hoverProvider": True,
            "documentOnTypeFormattingProvider": {"firstTriggerCharacter": "="}}}}).encode()
        sys.stdout.buffer.write(b"Content-Length: %d\r\n\r\n%s" % (len(body), body))
        sys.stdout.buffer.flush()
