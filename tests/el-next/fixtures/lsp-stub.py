"""A language server for the tests: answers initialize, records what else comes, and answers nothing more.

lsp-stub.py <log>          answers initialize
lsp-stub.py <log> silent   answers nothing at all
lsp-stub.py <log> deaf     answers initialize, then reads nothing more
lsp-stub.py <log> format   answers initialize, and a format request with "# formatted" put on top
"""
import json
import sys
import time

log, silent, formats = sys.argv[1], "silent" in sys.argv, "format" in sys.argv


def answer(msg, result):
    body = json.dumps({"jsonrpc": "2.0", "id": msg["id"], "result": result}).encode()
    sys.stdout.buffer.write(b"Content-Length: %d\r\n\r\n%s" % (len(body), body))
    sys.stdout.buffer.flush()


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
        answer(msg, {"capabilities": {
            "textDocumentSync": 1, "completionProvider": {"triggerCharacters": ["."]}, "hoverProvider": True,
            "documentFormattingProvider": formats, "documentOnTypeFormattingProvider": {"firstTriggerCharacter": "="}}})
        if "deaf" in sys.argv:
            time.sleep(60)
    if msg.get("method") == "textDocument/formatting" and formats:
        top = {"line": 0, "character": 0}
        answer(msg, [{"range": {"start": top, "end": top}, "newText": "# formatted\n"}])
