#!/usr/bin/env python3
"""Local rewriting proxy: only the English translation reaches the model.

This is the "path C" implementation from docs/design.md: instead of asking the
client to translate before sending (which Codex cannot do), the proxy sits
between the client and the provider and rewrites the user text in the request
body. The original text is what the user typed; the request carries only English.

Supported endpoints
  POST /v1/responses   OpenAI Responses API (Codex CLI)
  POST /v1/messages    Anthropic Messages API (Claude Code via ANTHROPIC_BASE_URL)
  GET  /healthz        liveness probe
  *                    proxied verbatim (e.g. GET /v1/models)

Behavior
  * Every user text item in the request body is passed through --detect first;
    English and structured blocks (environment context, tool output) are left
    alone. Translation failures fall back to the original text, never to an
    error, so a dead translator cannot break the session.
  * History is rewritten too, not just the last message: Codex resends the
    whole conversation each turn, and an earlier turn's Chinese would leak
    otherwise. Repeated translations are cheap because translate.sh caches.
  * Responses are relayed byte-for-byte and streamed; SSE is never buffered.
  * Auth, tool definitions, instructions, and image parts are forwarded as-is.

Environment
  TRANSLATE_PROXY_LISTEN        host:port, default 127.0.0.1:8788
  TRANSLATE_PROXY_UPSTREAM      scheme://host[:port][/base], default https://api.anthropic.com
  TRANSLATE_PROXY_SCRIPT        default ../scripts/translate.sh
  TRANSLATE_PROXY_TIMEOUT       seconds per script call, default 25
  TRANSLATE_PROXY_REWRITE_ALL   1 (default) rewrites all user items; 0 only the last
  TRANSLATE_PROXY_ECHO          1 asks the model to open its reply with the English
                                text it received, so the user sees the translation
  TRANSLATE_PROXY_LOG           file to append the English text to, one record
                                per line (never the original text). Defaults to
                                $XDG_CACHE_HOME/prompt-translate/proxy-en.log;
                                set to 0 to disable
  TRANSLATE_PROXY_DEBUG         1 for stderr diagnostics

This is still a local-development tool: bind it to loopback, terminate TLS in
front of it if you expose it, and do not log prompt text.
"""

import gzip
import http.client
import json
import os
import ssl
import subprocess
import sys
import threading
import time
import urllib.parse
import zlib
from collections import OrderedDict
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
SCRIPT = os.environ.get("TRANSLATE_PROXY_SCRIPT", str(HERE.parent / "scripts" / "translate.sh"))
UPSTREAM = os.environ.get("TRANSLATE_PROXY_UPSTREAM", "https://api.anthropic.com").rstrip("/")
TIMEOUT = float(os.environ.get("TRANSLATE_PROXY_TIMEOUT", "25"))
REWRITE_ALL = os.environ.get("TRANSLATE_PROXY_REWRITE_ALL", "1") != "0"
ECHO = os.environ.get("TRANSLATE_PROXY_ECHO", "0") == "1"
def default_log_path():
    cache = os.environ.get("XDG_CACHE_HOME") or os.path.join(os.path.expanduser("~"), ".cache")
    return os.path.join(cache, "prompt-translate", "proxy-en.log")


if "TRANSLATE_PROXY_LOG" in os.environ:
    LOG_PATH = os.environ["TRANSLATE_PROXY_LOG"].strip()
    if LOG_PATH == "0":
        LOG_PATH = ""
else:
    LOG_PATH = default_log_path()
DEBUG = os.environ.get("TRANSLATE_PROXY_DEBUG", "0") == "1"

ECHO_INSTRUCTION = (
    "The user message has been translated into English for you. Begin every reply "
    "with one line of the form `🌐 <the user message exactly as you received it>`, "
    "then a blank line, then answer normally."
)

HOP_BY_HOP = {
    "host", "content-length", "connection", "transfer-encoding", "upgrade",
    "keep-alive", "proxy-authenticate", "proxy-authorization", "te",
    "accept-encoding",
}
# Blocks Codex injects around the real prompt; translating them is pointless
# and can mangle file paths or ids.
STRUCTURED_PREFIXES = ("<environment_context>", "<user_instructions>", "<user_shell_command>")

CACHE_MAX = 512
_cache = OrderedDict()
_cache_lock = threading.Lock()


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


def cached_translate(text):
    with _cache_lock:
        hit = _cache.get(text)
        if hit is not None:
            _cache.move_to_end(text)
            return hit
    out = run_script([], text).strip()
    with _cache_lock:
        _cache[text] = out
        if len(_cache) > CACHE_MAX:
            _cache.popitem(last=False)
    return out


def log_translation(text):
    if not LOG_PATH:
        return
    try:
        path = Path(LOG_PATH)
        path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        with open(path, "a", encoding="utf-8") as fh:
            fh.write(f"{time.strftime('%Y-%m-%dT%H:%M:%S')}\t{text}\n")
        os.chmod(path, 0o600)
    except Exception as exc:
        log(f"cannot write TRANSLATE_PROXY_LOG: {exc}")


def structured(text):
    head = text.lstrip()
    return head.startswith(STRUCTURED_PREFIXES)


def translate_text(text):
    """Return the translation, or None when the text should stay as is."""
    if not isinstance(text, str) or not text.strip():
        return None
    if structured(text):
        return None
    if not needs_translation(text):
        return None
    out = cached_translate(text)
    if not out or out.startswith("TRANSLATE_"):
        log("translation failed; leaving text unchanged")
        return None
    if out == text:
        return None
    log_translation(out)
    return out


def rewrite_content(parts):
    """Rewrite a content-block array. Return True when anything changed."""
    changed = False
    if isinstance(parts, list):
        for part in parts:
            if not isinstance(part, dict):
                continue
            if part.get("type") not in ("input_text", "text"):
                continue
            translated = translate_text(part.get("text"))
            if translated is not None:
                part["text"] = translated
                changed = True
    return changed


def rewrite_user_items(items):
    """Rewrite user messages in an OpenAI input array. Returns True when changed."""
    changed = False
    candidates = [item for item in items if _is_user_item(item)]
    if not REWRITE_ALL:
        candidates = candidates[-1:]
    for item in candidates:
        content = item.get("content")
        if isinstance(content, str):
            translated = translate_text(content)
            if translated is not None:
                item["content"] = translated
                changed = True
        elif isinstance(content, list):
            changed = rewrite_content(content) or changed
    return changed


def _is_user_item(item):
    if not isinstance(item, dict):
        return False
    if item.get("role") != "user":
        return False
    # Skip function_call_output and other non-message items that carry "user".
    return item.get("type") in (None, "message")


def rewrite_responses(data):
    """OpenAI Responses API: `input` is a string or an item array."""
    payload = data.get("input")
    if isinstance(payload, str):
        translated = translate_text(payload)
        if translated is None:
            return False
        data["input"] = translated
        return True
    if isinstance(payload, list):
        return rewrite_user_items(payload)
    return False


def rewrite_messages(data):
    """Anthropic Messages API: `messages[].content` is a string or block array."""
    messages = data.get("messages")
    if not isinstance(messages, list):
        return False
    users = [m for m in messages if isinstance(m, dict) and m.get("role") == "user"]
    if not REWRITE_ALL:
        users = users[-1:]
    changed = False
    for message in users:
        content = message.get("content")
        if isinstance(content, str):
            translated = translate_text(content)
            if translated is not None:
                message["content"] = translated
                changed = True
        elif isinstance(content, list):
            for block in content:
                if isinstance(block, dict) and block.get("type") == "text":
                    translated = translate_text(block.get("text"))
                    if translated is not None:
                        block["text"] = translated
                        changed = True
    return changed


def add_echo_instruction(data):
    """Tell the model to repeat the English it received, so the user sees it."""
    if "input" in data:
        instructions = data.get("instructions")
        if isinstance(instructions, str):
            data["instructions"] = f"{instructions}\n\n{ECHO_INSTRUCTION}" if instructions else ECHO_INSTRUCTION
        else:
            data["instructions"] = ECHO_INSTRUCTION
        return
    system = data.get("system")
    if isinstance(system, str):
        data["system"] = f"{system}\n\n{ECHO_INSTRUCTION}" if system else ECHO_INSTRUCTION
    elif isinstance(system, list):
        system.append({"type": "text", "text": ECHO_INSTRUCTION})
    else:
        data["system"] = ECHO_INSTRUCTION


def rewrite_payload(body):
    """Return (new_bytes, changed). Never raises on malformed input."""
    try:
        data = json.loads(body.decode("utf-8"))
    except Exception:
        return body, False
    if not isinstance(data, dict):
        return body, False
    if "input" in data:
        changed = rewrite_responses(data)
    elif "messages" in data:
        changed = rewrite_messages(data)
    else:
        return body, False
    if not changed:
        return body, False
    if ECHO:
        add_echo_instruction(data)
    return json.dumps(data, ensure_ascii=False).encode("utf-8"), True


def decode_body(body, encoding):
    """Return (decoded_body, ok). ok=False means we must not rewrite."""
    enc = (encoding or "").strip().lower()
    if enc in ("", "identity"):
        return body, True
    try:
        if enc == "gzip":
            return gzip.decompress(body), True
        if enc == "deflate":
            try:
                return zlib.decompress(body), True
            except zlib.error:
                return zlib.decompress(body, -zlib.MAX_WBITS), True
    except Exception as exc:
        log(f"cannot decode {enc} request body: {exc}")
    return body, False


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "translate-proxy/0.2"

    def log_message(self, *args):
        pass

    # -- routing ---------------------------------------------------------
    def do_GET(self):
        if self.path == "/healthz":
            self._plain(200, b"ok")
            return
        self._proxy("GET")

    def do_POST(self):
        self._proxy("POST")

    def _plain(self, status, payload, content_type="text/plain"):
        self.send_response(status)
        self.send_header("content-type", content_type)
        self.send_header("content-length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    # -- request body ----------------------------------------------------
    def _read_body(self):
        if "chunked" in (self.headers.get("transfer-encoding") or "").lower():
            chunks = []
            while True:
                size_line = self.rfile.readline(65536).strip()
                if not size_line:
                    continue
                try:
                    size = int(size_line.split(b";")[0], 16)
                except ValueError:
                    break
                if size == 0:
                    self.rfile.readline(65536)
                    break
                chunks.append(self.rfile.read(size))
                self.rfile.read(2)  # trailing CRLF
            return b"".join(chunks)
        try:
            length = int(self.headers.get("content-length") or 0)
        except ValueError:
            length = 0
        return self.rfile.read(length) if length > 0 else b""

    # -- forwarding ------------------------------------------------------
    def _proxy(self, method):
        body = self._read_body() if method == "POST" else b""
        headers = {
            key: value
            for key, value in self.headers.items()
            if key.lower() not in HOP_BY_HOP
        }

        content_type = (self.headers.get("content-type") or "").lower()
        if method == "POST" and body and ("json" in content_type or not content_type):
            decoded, ok = decode_body(body, self.headers.get("content-encoding"))
            if ok:
                new_body, changed = rewrite_payload(decoded)
                if changed:
                    body = new_body
                    headers["content-length"] = str(len(body))
                    headers.pop("content-encoding", None)
                    log(f"{self.path} rewritten bytes={len(body)}")

        self._relay(method, headers, body)

    def _connect(self):
        parsed = urllib.parse.urlsplit(UPSTREAM)
        host = parsed.hostname or "127.0.0.1"
        port = parsed.port or (443 if parsed.scheme == "https" else 80)
        timeout = TIMEOUT * 2
        if parsed.scheme == "https":
            conn = http.client.HTTPSConnection(
                host, port, timeout=timeout, context=ssl.create_default_context()
            )
        else:
            conn = http.client.HTTPConnection(host, port, timeout=timeout)
        return conn, parsed.path.rstrip("/")

    def _relay(self, method, headers, body):
        conn, base_path = self._connect()
        target = base_path + self.path
        try:
            conn.request(method, target, body=body if method != "GET" else None, headers=headers)
            response = conn.getresponse()
        except Exception as exc:
            log(f"upstream failed: {exc}")
            conn.close()
            self.send_error(502, "upstream request failed")
            return

        try:
            self.send_response(response.status)
            length = response.getheader("content-length")
            for key, value in response.getheaders():
                lowered = key.lower()
                if lowered in HOP_BY_HOP:
                    continue
                self.send_header(key, value)
            chunked = length is None
            if chunked:
                self.send_header("transfer-encoding", "chunked")
            else:
                self.send_header("content-length", length)
            self.end_headers()

            while True:
                chunk = response.read(8192)
                if not chunk:
                    break
                if chunked:
                    self.wfile.write(f"{len(chunk):X}\r\n".encode("ascii"))
                    self.wfile.write(chunk)
                    self.wfile.write(b"\r\n")
                else:
                    self.wfile.write(chunk)
                self.wfile.flush()
            if chunked:
                self.wfile.write(b"0\r\n\r\n")
                self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            log("client disconnected; aborting upstream")
        except Exception as exc:
            log(f"relay failed: {exc}")
        finally:
            conn.close()


def main():
    listen = os.environ.get("TRANSLATE_PROXY_LISTEN", "127.0.0.1:8788")
    host, _, port = listen.rpartition(":")
    if not host:
        host, port = "127.0.0.1", listen
    server = ThreadingHTTPServer((host or "127.0.0.1", int(port)), Handler)
    server.daemon_threads = True
    print(
        f"translate proxy listening on http://{host or '127.0.0.1'}:{port} -> {UPSTREAM}",
        file=sys.stderr,
    )
    if LOG_PATH:
        print(f"translations: {LOG_PATH}", file=sys.stderr)
    else:
        print("translations: not logged (TRANSLATE_PROXY_LOG=0)", file=sys.stderr)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
