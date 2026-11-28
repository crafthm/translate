#!/usr/bin/env bash
# Tests for proxy/translate_proxy.py: Responses API rewrite, Messages rewrite,
# history handling, SSE relay, header forwarding, and failure fallback.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
PIDS=""
cleanup() {
  # shellcheck disable=SC2086
  [ -n "$PIDS" ] && kill $PIDS 2>/dev/null
  rm -rf "$TMP"
}
trap cleanup EXIT

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); printf '  ok    %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n        expected: %q\n        actual:   %q\n' "$1" "$2" "$3"; }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "$2" "$3"; fi; }
contains() {
  case "$2" in
    *"$3"*) ok "$1" ;;
    *) bad "$1" "contains $3" "$2" ;;
  esac
}

if ! command -v python3 >/dev/null 2>&1; then
  echo "  skip  (python3 not available)"
  exit 0
fi

cat > "$TMP/translator.sh" <<'EOF'
#!/usr/bin/env bash
input="$(cat)"
case " $* " in
  *" --detect "*)
    case "$input" in
      *FAILME*) printf 'lang=zh name=Chinese need=1\n' ;;
      *hello*) printf 'lang=en name=English need=0\n' ;;
      *ENV*) printf 'lang=en name=English need=0\n' ;;
      *) printf 'lang=zh name=Chinese need=1\n' ;;
    esac ;;
  *)
    case "$input" in
      *FAILME*) printf 'TRANSLATE_FAILED: mock\n' ;;
      *) printf 'EN:%s' "$input" ;;
    esac ;;
esac
EOF
chmod +x "$TMP/translator.sh"

cat > "$TMP/mock.py" <<'EOF'
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

portfile, recfile = sys.argv[1], sys.argv[2]


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def do_POST(self):
        length = int(self.headers.get("content-length") or 0)
        body = self.rfile.read(length)
        with open(recfile, "w", encoding="utf-8") as fh:
            json.dump({"path": self.path, "auth": self.headers.get("authorization", ""),
                       "body": json.loads(body.decode("utf-8"))}, fh)
        if "/responses" in self.path:
            self.send_response(200)
            self.send_header("content-type", "text/event-stream")
            self.send_header("transfer-encoding", "chunked")
            self.end_headers()
            for i in range(3):
                event = f"data: {{\"n\":{i}}}\n\n".encode()
                self.wfile.write(f"{len(event):X}\r\n".encode() + event + b"\r\n")
                self.wfile.flush()
                time.sleep(0.01)
            self.wfile.write(b"0\r\n\r\n")
            self.wfile.flush()
            return
        payload = json.dumps({"echo": json.loads(body.decode("utf-8"))}).encode()
        self.send_response(200)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)


server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(portfile, "w", encoding="utf-8") as fh:
    fh.write(str(server.server_address[1]))
server.serve_forever()
EOF

python3 "$TMP/mock.py" "$TMP/mock.port" "$TMP/rec.json" >/dev/null 2>&1 &
PIDS="$PIDS $!"
for _ in $(seq 1 100); do
  [ -s "$TMP/mock.port" ] && break
  sleep 0.05
done
MOCK_PORT="$(cat "$TMP/mock.port")"

free_port() {
  python3 -c 'import socket
s = socket.socket()
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1])
s.close()'
}

start_proxy() {
  local port="$1"
  shift
  env "$@" TRANSLATE_PROXY_LISTEN="127.0.0.1:$port" \
    TRANSLATE_PROXY_UPSTREAM="http://127.0.0.1:$MOCK_PORT" \
    TRANSLATE_PROXY_SCRIPT="$TMP/translator.sh" \
    python3 "$ROOT/proxy/translate_proxy.py" >/dev/null 2>&1 &
  PIDS="$PIDS $!"
  for _ in $(seq 1 100); do
    if python3 -c "import urllib.request,sys
try:
    urllib.request.urlopen('http://127.0.0.1:$port/healthz', timeout=1)
except Exception:
    sys.exit(1)" 2>/dev/null; then
      return 0
    fi
    sleep 0.05
  done
  return 1
}

PORT="$(free_port)"
start_proxy "$PORT" TRANSLATE_PROXY_REWRITE_ALL=1 TRANSLATE_PROXY_LOG= || { echo "proxy did not start"; exit 1; }

post() {
  python3 - "$PORT" "$1" "$2" <<'PY'
import json, sys, urllib.request
port, path, body = int(sys.argv[1]), sys.argv[2], sys.argv[3]
request = urllib.request.Request(
    f"http://127.0.0.1:{port}{path}",
    data=body.encode(),
    headers={"content-type": "application/json", "authorization": "Bearer test-token"},
)
with urllib.request.urlopen(request, timeout=10) as response:
    sys.stdout.write(response.headers.get("content-type", "") + "\n")
    sys.stdout.write(response.read().decode())
PY
}

echo "== messages api =="
out="$(post /v1/messages '{"model":"x","messages":[{"role":"user","content":"你好世界"}]}')"
contains "messages: Chinese prompt is translated" "$out" 'EN:'
out="$(post /v1/messages '{"model":"x","messages":[{"role":"user","content":"hello world"}]}')"
contains "messages: English prompt is untouched" "$out" 'hello'
eq "messages: authorization survives the hop" "Bearer test-token" "$(python3 -c 'import json;print(json.load(open("'"$TMP"'/rec.json"))["auth"])')"

echo "== responses api =="
BODY='{"model":"x","stream":false,"input":[{"type":"message","role":"user","content":[{"type":"input_text","text":"你好世界"}]},{"type":"message","role":"user","content":[{"type":"input_text","text":"hello there"}]}]}'
out="$(post /v1/responses "$BODY")"
python3 - "$TMP/rec.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))["body"]
items = data["input"]
assert items[0]["content"][0]["text"] == "EN:你好世界", items[0]
assert items[1]["content"][0]["text"] == "hello there", items[1]
PY
eq "responses: every user item is rewritten, English kept" "0" "$?"

BODY='{"input":"你好世界"}'
post /v1/responses "$BODY" >/dev/null
eq "responses: string input is rewritten" "EN:你好世界" "$(python3 -c 'import json;print(json.load(open("'"$TMP"'/rec.json"))["body"]["input"])')"

BODY='{"input":[{"type":"message","role":"user","content":[{"type":"input_text","text":"<environment_context>cwd=/tmp ENV</environment_context>"}]}]}'
post /v1/responses "$BODY" >/dev/null
contains "responses: environment context is not translated" \
  "$(python3 -c 'import json;print(json.load(open("'"$TMP"'/rec.json"))["body"]["input"][0]["content"][0]["text"])')" \
  '<environment_context>'

echo "== failure fallback =="
BODY='{"input":[{"type":"message","role":"user","content":[{"type":"input_text","text":"FAILME 你好"}]}]}'
post /v1/responses "$BODY" >/dev/null
eq "responses: failed translation keeps the original text" "FAILME 你好" \
  "$(python3 -c 'import json;print(json.load(open("'"$TMP"'/rec.json"))["body"]["input"][0]["content"][0]["text"])')"

echo "== streaming =="
out="$(post /v1/responses '{"input":"hello stream","stream":true}')"
contains "sse: content type is preserved" "$out" "text/event-stream"
contains "sse: first event relayed" "$out" 'data: {"n":0}'
contains "sse: last event relayed" "$out" 'data: {"n":2}'

echo "== rewrite scope =="
PORT2="$(free_port)"
start_proxy "$PORT2" TRANSLATE_PROXY_REWRITE_ALL=0 TRANSLATE_PROXY_LOG= || { echo "proxy did not start"; exit 1; }
PORT_SAVE="$PORT"
PORT="$PORT2"
BODY='{"input":[{"type":"message","role":"user","content":[{"type":"input_text","text":"早期中文"}]},{"type":"message","role":"user","content":[{"type":"input_text","text":"最新中文"}]}]}'
post /v1/responses "$BODY" >/dev/null
PORT="$PORT_SAVE"
eq "scope: REWRITE_ALL=0 leaves history alone" "早期中文" \
  "$(python3 -c 'import json;print(json.load(open("'"$TMP"'/rec.json"))["body"]["input"][0]["content"][0]["text"])')"
eq "scope: REWRITE_ALL=0 rewrites the newest user item" "EN:最新中文" \
  "$(python3 -c 'import json;print(json.load(open("'"$TMP"'/rec.json"))["body"]["input"][1]["content"][0]["text"])')"

echo "== display options =="
PORT3="$(free_port)"
start_proxy "$PORT3" TRANSLATE_PROXY_REWRITE_ALL=1 TRANSLATE_PROXY_ECHO=1 \
  TRANSLATE_PROXY_LOG="$TMP/en.log" || { echo "proxy did not start"; exit 1; }
PORT_SAVE="$PORT"
PORT="$PORT3"
post /v1/responses '{"instructions":"base","input":"显示这段译文"}' >/dev/null
PORT="$PORT_SAVE"
contains "echo: instruction is appended to instructions" \
  "$(python3 -c 'import json;print(json.load(open("'"$TMP"'/rec.json"))["body"]["instructions"])')" \
  'Begin every reply'
eq "log: translation is recorded" "EN:显示这段译文" \
  "$(cut -f2- "$TMP/en.log")"
eq "log: one record per translation" "1" "$(wc -l < "$TMP/en.log" | tr -d ' ')"
eq "log: file is private" "600" "$(python3 -c 'import os,sys;print(oct(os.stat(sys.argv[1]).st_mode & 0o777)[2:])' "$TMP/en.log")"

echo "== launcher =="
PORT4="$(free_port)"
LOG4="$TMP/launcher.log"
TRANSLATE_PROXY_LISTEN="127.0.0.1:$PORT4" \
  TRANSLATE_PROXY_UPSTREAM="http://127.0.0.1:$MOCK_PORT" \
  TRANSLATE_PROXY_SCRIPT="$TMP/translator.sh" \
  TRANSLATE_PROXY_LOG="$LOG4" \
  bash "$ROOT/scripts/translate-proxy.sh" --no-follow >/dev/null 2>&1 &
LAUNCHER_PID=$!
PIDS="$PIDS $LAUNCHER_PID"
started=0
for _ in $(seq 1 100); do
  if python3 -c "import urllib.request,sys
try:
    urllib.request.urlopen('http://127.0.0.1:$PORT4/healthz', timeout=1)
except Exception:
    sys.exit(1)" 2>/dev/null; then
    started=1
    break
  fi
  sleep 0.05
done
eq "launcher: proxy is reachable" "1" "$started"
PORT_SAVE="$PORT"
PORT="$PORT4"
post /v1/responses '{"input":"启动器翻译"}' >/dev/null
PORT="$PORT_SAVE"
eq "launcher: translation is appended to the log" "EN:启动器翻译" "$(cut -f2- "$LOG4")"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
