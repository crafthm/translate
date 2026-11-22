#!/usr/bin/env python3
"""Experimental /v1/messages proxy: replace the last user prompt with English.

This is the M3 "true prompt replacement" prototype from docs/design.md §9. It
listens locally, rewrites the natural-language parts of the last user message
through scripts/translate.sh, and forwards the request upstream with the
caller's headers intact.

Limitations (deliberately out of prototype scope):
  * request bodies are buffered, not streamed
  * upstream responses are buffered and relayed as one body
  * only /v1/messages is handled
  * no TLS termination; bind to localhost
Do not use in production.

Environment:
  TRANSLATE_PROXY_LISTEN    host:port, default 127.0.0.1:8788
  TRANSLATE_PROXY_UPSTREAM  default https://api.anthropic.com
  TRANSLATE_PROXY_SCRIPT    default ../scripts/translate.sh
  TRANSLATE_PROXY_TIMEOUT   seconds per script call, default 25
  TRANSLATE_PROXY_DEBUG     1 for stderr diagnostics
"""

import json
import os
import subprocess
import sys
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
UPSTREAM = os.environ.get("TRANSLATE_PROXY_UPSTREAM", "https://api.anthropic.com").rstrip("/")
SCRIPT = os.environ.get(
    "TRANSLATE_PROXY_SCRIPT", str(HERE.parent / "scripts" / "translate.sh")
)
TIMEOUT = float(os.environ.get("TRANSLATE_PROXY_TIMEOUT", "25"))
DEBUG = os.environ.get("TRANSLATE_PROXY_DEBUG", "0") == "1"
SKIP_HEADERS = {
    "host", "content-length", "connection", "transfer-encoding",
    "upgrade", "keep-alive", "proxy-authenticate", "proxy-authorization", "te",
}


def log(message):
    if DEBUG:
        print(f"[translate-proxy] {message}", file=sys.stderr)


def run_script(args, text):
    try:
        proc = subprocess.run(
            [SCRIPT] + args,
            input=text.encode("utf-8"),
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            timeout=TIMEOUT,
            check=False,
        )
    except Exception as exc:  # missing script, timeout, permissions
        log(f"script failed: {exc}")
        return ""
    return proc.stdout.decode("utf-8", "replace")


def needs_translation(text):
    return "need=1" in run_script(["--detect"], text)


def translate(text):
    out = run_script([], text).strip()
    if not out or out.startswith("TRANSLATE_"):
        return None
    return out


def rewrite_block(block):
    if not isinstance(block, dict) or block.get("type") != "text":
        return False
    text = block.get("text")
    if not isinstance(text, str) or not text.strip():
        return False
    if not needs_translation(text):
        return False
    translated = translate(text)
    if not translated:
        log("translation failed; leaving the block unchanged")
        return False
    block["text"] = translated
    return True


def rewrite_body(body):
    """Return (new_body, changed)."""
    try:
        data = json.loads(body.decode("utf-8"))
    except Exception:
        return body, False
    messages = data.get("messages")
    if not isinstance(messages, list):
        return body, False

    for message in reversed(messages):
        if not isinstance(message, dict) or message.get("role") != "user":
            continue
        content = message.get("content")
        changed = False
        if isinstance(content, str):
            if content.strip() and needs_translation(content):
                translated = translate(content)
                if translated:
                    message["content"] = translated
                    changed = True
        elif isinstance(content, list):
            for block in content:
                changed = rewrite_block(block) or changed
        if changed:
            return json.dumps(data).encode("utf-8"), True
        return body, False
    return body, False


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"

    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path == "/healthz":
            self.send_response(200)
            self.send_header("content-type", "text/plain")
            self.send_header("content-length", "2")
            self.end_headers()
            self.wfile.write(b"ok")
        else:
            self.send_error(404)

    def do_POST(self):
        if self.path != "/v1/messages":
            self.send_error(404)
            return
        length = int(self.headers.get("content-length", "0") or 0)
        body = self.rfile.read(length)
        new_body, changed = rewrite_body(body)
        log(f"POST /v1/messages bytes={len(body)} rewritten={changed}")

        headers = {
            key: value
            for key, value in self.headers.items()
            if key.lower() not in SKIP_HEADERS
        }
        request = urllib.request.Request(
            UPSTREAM + self.path, data=new_body, headers=headers, method="POST"
        )
        try:
            with urllib.request.urlopen(request, timeout=TIMEOUT * 2) as response:
                payload = response.read()
                self.send_response(response.status)
                content_type = response.headers.get("content-type")
                if content_type:
                    self.send_header("content-type", content_type)
                content_encoding = response.headers.get("content-encoding")
                if content_encoding:
                    self.send_header("content-encoding", content_encoding)
                self.send_header("content-length", str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)
        except urllib.error.HTTPError as exc:
            payload = exc.read()
            self.send_response(exc.code)
            content_type = exc.headers.get("content-type") if exc.headers else None
            if content_type:
                self.send_header("content-type", content_type)
            self.send_header("content-length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
        except Exception as exc:
            log(f"upstream failed: {exc}")
            self.send_error(502, "upstream request failed")


def main():
    listen = os.environ.get("TRANSLATE_PROXY_LISTEN", "127.0.0.1:8788")
    host, _, port = listen.rpartition(":")
    if not host:
        host, port = "127.0.0.1", listen
    server = ThreadingHTTPServer((host or "127.0.0.1", int(port)), Handler)
    print(
        f"translate proxy listening on http://{host or '127.0.0.1'}:{port} -> {UPSTREAM}",
        file=sys.stderr,
    )
    server.serve_forever()


if __name__ == "__main__":
    main()