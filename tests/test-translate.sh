#!/usr/bin/env bash
# Tests for scripts/translate.sh and the inline-shell quoting used by commands/translate.md.
# Usage: ./tests/test-translate.sh [--live]
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT/scripts/translate.sh"
COMMAND="$ROOT/commands/translate.md"
LIVE=0
[ "${1:-}" = "--live" ] && LIVE=1

TMP="$(mktemp -d)"
MOCK_PIDS=""
cleanup_mocks() {
  # shellcheck disable=SC2086
  [ -n "$MOCK_PIDS" ] && kill $MOCK_PIDS 2>/dev/null
  rm -rf "$TMP"
}
trap cleanup_mocks EXIT
export TRANSLATE_CACHE_DIR="$TMP/cache"

PASS=0
FAIL=0

ok()  { PASS=$((PASS + 1)); printf '  ok    %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n        expected: %q\n        actual:   %q\n' "$1" "$2" "$3"; }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "$2" "$3"; fi; }
has_prefix() { case "$2" in "$3"*) ok "$1" ;; *) bad "$1" "$3..." "$2" ;; esac; }

run() { bash "$SCRIPT" "$@"; }
run_in() { bash "$SCRIPT" "$@"; }

echo "== basic contract =="

out="$(printf '' | run_in)"
has_prefix "empty input reports TRANSLATE_EMPTY" "$out" "TRANSLATE_EMPTY"

out="$(run 'hello world')"
eq "ASCII input is skipped, not translated" "$(printf 'TRANSLATE_SKIPPED\nhello world')" "$out"

out="$(run 'ship it 🚀')"
has_prefix "English with emoji is skipped, not sent to a backend" "$out" "TRANSLATE_SKIPPED"

# shellcheck disable=SC1112
out="$(run 'refactor the user’s handler')"
has_prefix "English with typographic quotes is skipped" "$out" "TRANSLATE_SKIPPED"

out="$(TRANSLATE_BACKEND=passthru TRANSLATE_FORCE=1 run '你好，世界')"
eq "forced passthru returns input unchanged" '你好，世界' "$out"

echo "== special characters survive the script =="

sample=$'含"双引号" 与 \'单引号\'、$HOME、$(id)、反斜杠 \\、tab\t结尾\n第二行 `code` 和 ${VAR}'
out="$(printf '%s' "$sample" | TRANSLATE_BACKEND=passthru TRANSLATE_FORCE=1 run_in)"
eq "quotes, dollars, backticks, newlines preserved" "$sample" "$out"

out="$(printf '%s\n' "$sample" | TRANSLATE_BACKEND=passthru TRANSLATE_FORCE=1 run_in)"
eq "trailing newline is stripped" "$sample" "$out"

sample2=$'第一行\n\n```go\nfmt.Println("hi")\n```\n最后一行'
out="$(printf '%s' "$sample2" | TRANSLATE_BACKEND=passthru TRANSLATE_FORCE=1 run_in)"
eq "markdown/code block preserved" "$sample2" "$out"

echo "== cache =="

out1="$(printf '缓存测试文本' | TRANSLATE_BACKEND=passthru TRANSLATE_FORCE=1 run_in)"
eq "first call translates" '缓存测试文本' "$out1"

out2="$(printf '缓存测试文本' | TRANSLATE_BACKEND=passthru TRANSLATE_FORCE=1 run_in --meta)"
case "$out2" in
  *'cached=1'*) ok "second call is served from cache" ;;
  *) bad "second call is served from cache" "cached=1" "$out2" ;;
esac

out3="$(printf '缓存测试文本' | TRANSLATE_BACKEND=none run_in)"
has_prefix "cache entries are scoped to the backend" "$out3" "TRANSLATE_FAILED"

out4="$(printf '缓存测试文本2' | TRANSLATE_BACKEND=passthru TRANSLATE_FORCE=1 run_in --no-cache)"
eq "--no-cache bypasses the cache" '缓存测试文本2' "$out4"

echo "== cache ttl =="

export TRANSLATE_CACHE_DIR="$TMP/cache-ttl"
printf 'TTL测试内容' | TRANSLATE_BACKEND=passthru TRANSLATE_FORCE=1 run_in >/dev/null
out="$(printf 'TTL测试内容' | TRANSLATE_BACKEND=passthru TRANSLATE_FORCE=1 TRANSLATE_CACHE_TTL=1 run_in --meta)"
case "$out" in
  *'cached=1'*) ok "fresh cache entry is used" ;;
  *) bad "fresh cache entry is used" "cached=1" "$out" ;;
esac
sleep 2
out="$(printf 'TTL测试内容' | TRANSLATE_BACKEND=passthru TRANSLATE_FORCE=1 TRANSLATE_CACHE_TTL=1 run_in --meta)"
case "$out" in
  *'cached=0'*) ok "expired cache entry is refreshed" ;;
  *) bad "expired cache entry is refreshed" "cached=0" "$out" ;;
esac

echo "== failure fallback =="

out="$(printf '帮我修复错误处理' | TRANSLATE_BACKEND=none TRANSLATE_CACHE=0 run_in)"
has_prefix "failure reports TRANSLATE_FAILED" "$out" "TRANSLATE_FAILED"
case "$out" in
  *'<<<ORIGINAL'*'帮我修复错误处理'*'ORIGINAL>>>'*)
    ok "failure echoes the original inside ORIGINAL fences" ;;
  *)
    bad "failure echoes the original inside ORIGINAL fences" "ORIGINAL block with original text" "$out" ;;
esac

echo "== --meta protocol =="

export TRANSLATE_CACHE_DIR="$TMP/cache-meta"
out="$(printf '你好世界' | TRANSLATE_BACKEND=passthru TRANSLATE_FORCE=1 run_in --meta)"
case "$out" in
  TRANSLATE_META\ lang=zh\ name=Chinese\ target=English\ engine=passthru\ cached=0*'<<<TRANSLATION'*'你好世界'*'TRANSLATION>>>'*)
    ok "--meta reports detected language, engine and translation fences" ;;
  *)
    bad "--meta reports detected language, engine and translation fences" "TRANSLATE_META lang=zh name=Chinese ... <<<TRANSLATION ... TRANSLATION>>>" "$out" ;;
esac

out="$(printf '你好世界' | TRANSLATE_BACKEND=passthru run_in --meta)"
case "$out" in
  *'engine=passthru cached=1'*)
    ok "cache hit reports cached=1 and the producing engine" ;;
  *)
    bad "cache hit reports cached=1 and the producing engine" "engine=passthru cached=1" "$out" ;;
esac

echo "== option parsing =="

out="$(printf '你好' | TRANSLATE_BACKEND=passthru TRANSLATE_FORCE=1 run_in --bogus-flag)"
has_prefix "unknown option is rejected" "$out" "TRANSLATE_FAILED"

out="$(printf '' | TRANSLATE_BACKEND=passthru TRANSLATE_FORCE=1 run_in -- --bogus-flag)"
eq "-- terminates option parsing, later flags are text" "--bogus-flag" "$out"

out="$(printf '你好' | run_in --to)"
has_prefix "missing option argument is rejected" "$out" "TRANSLATE_FAILED"

echo "== --status =="

status_env=(env -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN \
  -u TRANSLATE_GOOGLE_API_KEY -u GOOGLE_TRANSLATE_API_KEY \
  -u TRANSLATE_AZURE_KEY -u AZURE_TRANSLATOR_KEY \
  -u AWS_ACCESS_KEY_ID -u AWS_SECRET_ACCESS_KEY \
  TRANSLATE_STATUS_TIMEOUT=1 \
  ANTHROPIC_BASE_URL=http://127.0.0.1:9 \
  TRANSLATE_GOOGLE_ENDPOINT=http://127.0.0.1:9 \
  TRANSLATE_AZURE_ENDPOINT=http://127.0.0.1:9 \
  TRANSLATE_AMAZON_ENDPOINT=http://127.0.0.1:9)

out="$(printf '' | "${status_env[@]}" bash "$SCRIPT" --status)"
case "$out" in
  *'translate status'*'api / haiku'*'google'*'azure'*'amazon'*'claude CLI'*)
    ok "--status lists all provider sections" ;;
  *)
    bad "--status lists all provider sections" "provider sections" "$out" ;;
esac
case "$out" in
  *'connectivity: unreachable ('*)
    ok "--status reports unreachable probes" ;;
  *)
    bad "--status reports unreachable probes" "unreachable (<reason>)" "$out" ;;
esac

out="$(printf '' | "${status_env[@]}" \
  ANTHROPIC_API_KEY=sk-status-secret \
  TRANSLATE_GOOGLE_API_KEY=google-status-secret \
  TRANSLATE_AZURE_KEY=azure-status-secret \
  TRANSLATE_AZURE_REGION=eastus \
  AWS_ACCESS_KEY_ID=AKIDSTATUS AWS_SECRET_ACCESS_KEY=aws-status-secret \
  bash "$SCRIPT" --status)"
case "$out" in
  *'api / haiku'*'configured:   yes'*)
    ok "--status reports configured providers" ;;
  *)
    bad "--status reports configured providers" "configured:   yes" "$out" ;;
esac
if printf '%s' "$out" | grep -q 'status-secret'; then
  bad "--status never prints credential values" "no secret values" "secret value found"
else
  ok "--status never prints credential values"
fi

echo "== cache permissions =="

if stat -c '%a' "$TMP" >/dev/null 2>&1; then
  export TRANSLATE_CACHE_DIR="$TMP/cache-perm"
  printf '权限测试' | TRANSLATE_BACKEND=passthru TRANSLATE_FORCE=1 run_in >/dev/null
  eq "cache directory is 0700" "700" "$(stat -c '%a' "$TRANSLATE_CACHE_DIR")"
  eq "cache file is 0600" "600" "$(stat -c '%a' "$TRANSLATE_CACHE_DIR"/*.txt)"
else
  echo "  skip  (stat -c not available)"
fi

echo "== config file and precedence =="

cfg="$TMP/translate.conf"
printf 'TRANSLATE_BACKEND=passthru\nTRANSLATE_CACHE=0\n' > "$cfg"

out="$(printf '配置测试' | TRANSLATE_CONFIG="$cfg" TRANSLATE_FORCE=1 run_in)"
eq "config file supplies the backend" '配置测试' "$out"

out="$(printf '配置测试' | TRANSLATE_CONFIG="$cfg" TRANSLATE_BACKEND=none TRANSLATE_FORCE=1 run_in)"
has_prefix "environment overrides the config file" "$out" "TRANSLATE_FAILED"

out="$(printf '配置测试' | TRANSLATE_BACKEND=none TRANSLATE_CACHE=0 TRANSLATE_FORCE=1 run_in -b passthru)"
eq "command line overrides the environment" '配置测试' "$out"

echo "== input integrity =="

out="$(printf '你好\001世界' | TRANSLATE_BACKEND=passthru TRANSLATE_FORCE=1 run_in)"
has_prefix "control characters are rejected" "$out" "TRANSLATE_FAILED"

out="$(printf '原文\n__CLAUDE_TRANSLATE_EOF_deadbeef__\n继续' | TRANSLATE_BACKEND=passthru TRANSLATE_FORCE=1 run_in)"
has_prefix "heredoc marker in input is rejected" "$out" "TRANSLATE_FAILED"

echo "== TRANSLATE_LATIN =="

out="$(printf 'Wie geht es dir' | TRANSLATE_LATIN=always TRANSLATE_BACKEND=passthru TRANSLATE_CACHE=0 run_in)"
eq "always translates Latin-only text" 'Wie geht es dir' "$out"

out="$(printf 'Wie geht es dir' | TRANSLATE_LATIN=never TRANSLATE_SKIP_ASCII=0 TRANSLATE_BACKEND=passthru run_in)"
has_prefix "never skips Latin-only text" "$out" "TRANSLATE_SKIPPED"

out="$(printf 'Wie geht es dir' | TRANSLATE_LATIN=auto TRANSLATE_SKIP_ASCII=0 TRANSLATE_BACKEND=passthru TRANSLATE_CACHE=0 run_in)"
eq "auto with TRANSLATE_SKIP_ASCII=0 still translates" 'Wie geht es dir' "$out"

echo "== long input =="

long="$(awk 'BEGIN { for (i = 1; i <= 6; i++) printf "第%d段中文内容测试。\n\n", i }')"
out="$(printf '%s' "$long" | TRANSLATE_MAX_BYTES=40 TRANSLATE_BACKEND=passthru TRANSLATE_FORCE=1 run_in)"
eq "multi-paragraph input is chunked and reassembled" "$long" "$out"

out="$(printf '长%.0s' {1..20} | TRANSLATE_MAX_BYTES=10 TRANSLATE_BACKEND=passthru TRANSLATE_FORCE=1 run_in)"
has_prefix "single block over the limit fails" "$out" "TRANSLATE_FAILED"

echo "== statistics =="

export TRANSLATE_CACHE_DIR="$TMP/cache-stats"
STATS="$TMP/stats.tsv"
printf '统计测试文本' | TRANSLATE_STATS=1 TRANSLATE_STATS_FILE="$STATS" TRANSLATE_BACKEND=passthru TRANSLATE_FORCE=1 run_in >/dev/null
printf '统计测试文本' | TRANSLATE_STATS=1 TRANSLATE_STATS_FILE="$STATS" TRANSLATE_BACKEND=passthru TRANSLATE_FORCE=1 run_in >/dev/null
printf '失败统计' | TRANSLATE_STATS=1 TRANSLATE_STATS_FILE="$STATS" TRANSLATE_BACKEND=none run_in >/dev/null

eq "stats file has a header and three records" "4" "$(wc -l < "$STATS" | tr -d ' ')"

summary="$(TRANSLATE_STATS_FILE="$STATS" bash "$SCRIPT" --stats)"
case "$summary" in
  *'requests: 3  ok: 2  failed: 1  cached: 1'*) ok "stats summary counts results and cache hits" ;;
  *) bad "stats summary counts results and cache hits" "requests: 3 ok: 2 failed: 1 cached: 1" "$summary" ;;
esac
case "$summary" in
  *'backends:'*'passthru=2'*'none=1'*) ok "stats summary groups by backend" ;;
  *) bad "stats summary groups by backend" "passthru=2 none=1" "$summary" ;;
esac

if grep -q '统计测试文本' "$STATS"; then
  bad "stats never record prompt text" "no prompt text" "prompt text found"
else
  ok "stats never record prompt text"
fi

if stat -c '%a' "$TMP" >/dev/null 2>&1; then
  eq "stats file is 0600" "600" "$(stat -c '%a' "$STATS")"
fi

echo "== auto-translate hook =="

HOOK="$ROOT/scripts/on-prompt-submit.sh"
FAKE="$TMP/fake-translate.sh"
cat > "$FAKE" <<'EOF'
#!/usr/bin/env bash
input="$(cat)"
case " $* " in
  *" --detect "*)
    case "$input" in
      *hello*) printf 'lang=en name=English need=0\n' ;;
      *) printf 'lang=zh name=Chinese need=1\n' ;;
    esac ;;
  *)
    printf 'TRANSLATE_META lang=zh name=Chinese target=English engine=fake cached=0\n'
    printf '<<<TRANSLATION\n'
    printf 'Translated: %s\n' "$input"
    printf 'TRANSLATION>>>\n' ;;
esac
EOF
chmod +x "$FAKE"

out="$(printf '%s' '{"prompt":"你好世界"}' | TRANSLATE_AUTO=0 TRANSLATE_SCRIPT="$FAKE" bash "$HOOK")"
eq "hook is silent when disabled" "" "$out"

out="$(printf '%s' '{"prompt":"你好世界"}' | TRANSLATE_AUTO=1 TRANSLATE_SCRIPT="$FAKE" bash "$HOOK")"
if command -v python3 >/dev/null 2>&1; then
  injected="$(printf '%s' "$out" | python3 -c '
import json, sys
try:
    print(json.load(sys.stdin)["hookSpecificOutput"]["additionalContext"])
except Exception:
    pass
' 2>/dev/null || true)"
  case "$injected" in
    *'Translated: 你好世界'*) ok "hook injects the translation as additionalContext" ;;
    *) bad "hook injects the translation as additionalContext" "additionalContext with Translated: 你好世界" "$out" ;;
  esac
else
  echo "  skip  (python3 not available)"
fi

out="$(printf '%s' '{"prompt":"hello world"}' | TRANSLATE_AUTO=1 TRANSLATE_SCRIPT="$FAKE" bash "$HOOK")"
eq "hook stays silent for English prompts" "" "$out"

out="$(printf '%s' '{"prompt":"/translate 你好"}' | TRANSLATE_AUTO=1 TRANSLATE_SCRIPT="$FAKE" bash "$HOOK")"
eq "hook skips slash commands" "" "$out"

printf 'TRANSLATE_AUTO=1\n' > "$TMP/auto.conf"
out="$(printf '%s' '{"prompt":"你好"}' | env -u TRANSLATE_AUTO \
  TRANSLATE_CONFIG="$TMP/auto.conf" TRANSLATE_SCRIPT="$FAKE" bash "$HOOK")"
case "$out" in
  *'additionalContext'*) ok "config file can enable the hook" ;;
  *) bad "config file can enable the hook" "additionalContext" "$out" ;;
esac

FAIL_FAKE="$TMP/fail-translate.sh"
cat > "$FAIL_FAKE" <<'EOF'
#!/usr/bin/env bash
input="$(cat)"
case " $* " in
  *" --detect "*) printf 'lang=zh name=Chinese need=1\n' ;;
  *) printf 'TRANSLATE_FAILED: nope\n<<<ORIGINAL\n%s\nORIGINAL>>>\n' "$input" ;;
esac
EOF
chmod +x "$FAIL_FAKE"
out="$(printf '%s' '{"prompt":"你好"}' | TRANSLATE_AUTO=1 TRANSLATE_SCRIPT="$FAIL_FAKE" bash "$HOOK")"
eq "hook stays silent when translation fails" "" "$out"

echo "== language detection =="

if command -v perl >/dev/null 2>&1; then
  detect() { printf '%s' "$1" | bash "$SCRIPT" --detect; }

  eq "Chinese" "lang=zh name=Chinese need=1" "$(detect '帮我重构错误处理')"
  eq "Japanese kana wins over Han" "lang=ja name=Japanese need=1" "$(detect 'エラー処理を直して')"
  eq "Korean" "lang=ko name=Korean need=1" "$(detect '오류 처리를 수정해줘')"
  eq "Russian" "lang=ru name=Russian need=1" "$(detect 'исправь обработку ошибок')"
  eq "mixed Chinese/English" "lang=zh name=Chinese need=1" "$(detect '帮我 review 这个 PR')"
  eq "English with a short CJK citation is below the threshold" \
    "lang=en name=English need=0" \
    "$(detect 'please translate the quoted phrase "你好" into Chinese for the documentation page')"
  eq "emoji alone does not trigger translation" "lang=en name=English need=0" "$(detect 'ship it 🚀')"
  # shellcheck disable=SC1112
  eq "typographic quotes do not trigger translation" "lang=en name=English need=0" "$(detect 'refactor the user’s handler')"
  eq "ASCII path does not dilute the ratio" \
    "lang=zh name=Chinese need=1" \
    "$(detect '改一下 /home/lizh/workspace/translate/scripts/translate.sh')"
  # shellcheck disable=SC2016
  eq "Chinese around inline code is still detected" \
    "lang=zh name=Chinese need=1" \
    "$(detect '帮我看看 `fmt.Println` 这段代码')"
  eq "code-only input is unknown" \
    "lang=unknown name=Unknown need=0" \
    "$(detect '```go
fmt.Println("hi")
```')"
else
  echo "  skip  (perl not available)"
fi

echo "== backend mock =="

if command -v python3 >/dev/null 2>&1; then
  cat > "$TMP/mock.py" <<'PY'
import http.server, json, socketserver, sys, time

mode, portfile, reqfile = sys.argv[1], sys.argv[2], sys.argv[3]

class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"

    def do_POST(self):
        length = int(self.headers.get("content-length", "0") or 0)
        body = self.rfile.read(length)
        with open(reqfile, "wb") as fh:
            fh.write(body)
        with open(reqfile + ".meta", "w", encoding="utf-8") as fh:
            fh.write(self.requestline + "\n")
            for name, value in self.headers.items():
                fh.write(f"{name}: {value}\n")
        if mode == "slow":
            time.sleep(3)
        if mode == "empty":
            code, payload = 200, {"content": []}
        elif mode == "notjson":
            code, payload = 200, None
        elif mode in ("401", "429", "500"):
            code, payload = int(mode), {"error": {"message": mode}}
        elif mode == "residue":
            code, payload = 200, {"content": [{"type": "text", "text": "这是没有被翻译的中文内容"}]}
        elif mode.startswith("google"):
            text = "Hello translated"
            if mode == "google-escaped":
                text = "Don&#39;t &amp; won&#39;t"
            elif mode == "google-echo":
                try:
                    text = json.loads(body.decode("utf-8")).get("q") or ""
                except Exception:
                    text = ""
            code, payload = 200, {"data": {"translations": [{"translatedText": text}]}}
        elif mode.startswith("azure"):
            text = "Hello translated"
            if mode == "azure-echo":
                try:
                    text = json.loads(body.decode("utf-8"))[0].get("Text") or ""
                except Exception:
                    text = ""
            code, payload = 200, [{"translations": [{"text": text, "to": "en"}]}]
        elif mode.startswith("amazon"):
            text = "Hello translated"
            if mode == "amazon-echo":
                try:
                    text = json.loads(body.decode("utf-8")).get("Text") or ""
                except Exception:
                    text = ""
            code, payload = 200, {"TranslatedText": text}
        elif mode == "echo":
            text = ""
            try:
                data = json.loads(body.decode("utf-8"))
                for message in reversed(data.get("messages") or []):
                    if message.get("role") != "user":
                        continue
                    content = message.get("content")
                    if isinstance(content, str):
                        text = content
                    elif isinstance(content, list):
                        text = "".join(
                            block.get("text", "") for block in content
                            if isinstance(block, dict) and block.get("type") == "text"
                        )
                    break
            except Exception:
                pass
            code, payload = 200, {"content": [{"type": "text", "text": text}]}
        else:
            code, payload = 200, {"content": [{"type": "text", "text": "Hello translated"}]}
        raw = b"not json" if payload is None else json.dumps(payload).encode()
        self.send_response(code)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def log_message(self, *args):
        pass

class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True

server = Server(("127.0.0.1", 0), Handler)
with open(portfile, "w") as fh:
    fh.write(str(server.server_address[1]))
server.serve_forever()
PY

  start_mock() {
    local mode="$1" portfile="$TMP/port-$1" reqfile="$TMP/req-$1.json" i=0
    : > "$portfile"
    # Detach stdio: the server must not inherit the command-substitution pipe,
    # otherwise `out="$(mock_call ...)"` would wait forever for EOF.
    python3 "$TMP/mock.py" "$mode" "$portfile" "$reqfile" >/dev/null 2>&1 </dev/null &
    MOCK_PIDS="$MOCK_PIDS $!"
    while [ ! -s "$portfile" ] && [ "$i" -lt 100 ]; do
      sleep 0.05
      i=$((i + 1))
    done
    MOCK_PORT="$(cat "$portfile")"
  }

  mock_call() {
    start_mock "$1"
    printf '%s' "$2" | ANTHROPIC_BASE_URL="http://127.0.0.1:$MOCK_PORT" \
      TRANSLATE_BACKEND=api TRANSLATE_CACHE=0 TRANSLATE_FORCE=1 \
      TRANSLATE_TIMEOUT="${3:-5}" run_in
  }

  start_mock normal
  out="$(printf '你好，世界' | env -u ANTHROPIC_DEFAULT_HAIKU_MODEL -u TRANSLATE_MODEL \
    ANTHROPIC_BASE_URL="http://127.0.0.1:$MOCK_PORT" TRANSLATE_BACKEND=api \
    TRANSLATE_CACHE=0 TRANSLATE_FORCE=1 TRANSLATE_TIMEOUT=5 bash "$SCRIPT")"
  eq "api backend joins content[].text" "Hello translated" "$out"

  if grep -q '"model": "claude-haiku-4-5"' "$TMP/req-normal.json"; then
    ok "api request uses the default Haiku model"
  else
    bad "api request uses the default Haiku model" '"model": "claude-haiku-4-5"' "$(cat "$TMP/req-normal.json" 2>/dev/null)"
  fi
  if grep -q '"temperature"' "$TMP/req-normal.json"; then
    bad "api request omits temperature" "no temperature" "$(cat "$TMP/req-normal.json")"
  else
    ok "api request omits temperature"
  fi

  start_mock normal
  out="$(printf '你好' | env -u TRANSLATE_MODEL \
    ANTHROPIC_DEFAULT_HAIKU_MODEL='qwen-test[1M]' \
    ANTHROPIC_BASE_URL="http://127.0.0.1:$MOCK_PORT" TRANSLATE_BACKEND=api \
    TRANSLATE_CACHE=0 TRANSLATE_FORCE=1 TRANSLATE_TIMEOUT=5 bash "$SCRIPT")"
  eq "model selection works with a [1M] alias" "Hello translated" "$out"
  if grep -q '"model": "qwen-test"' "$TMP/req-normal.json"; then
    ok "the [1M] context suffix is stripped from the model id"
  else
    bad "the [1M] context suffix is stripped from the model id" '"model": "qwen-test"' "$(cat "$TMP/req-normal.json" 2>/dev/null)"
  fi

  out="$(mock_call empty '你好')"
  has_prefix "empty content is a failure" "$out" "TRANSLATE_FAILED"

  out="$(mock_call notjson '你好')"
  has_prefix "non-JSON response is a failure" "$out" "TRANSLATE_FAILED"

  for code in 401 429 500; do
    out="$(mock_call "$code" '你好')"
    has_prefix "HTTP $code is a failure" "$out" "TRANSLATE_FAILED"
  done

  out="$(mock_call slow '你好' 1)"
  has_prefix "slow response times out" "$out" "TRANSLATE_FAILED"

  out="$(mock_call residue '你好')"
  has_prefix "untranslated source language is rejected" "$out" "TRANSLATE_FAILED"

  out="$(mock_call normal $'请修改这段代码\n```bash\necho hi\n```')"
  has_prefix "code blocks changed by the backend are rejected" "$out" "TRANSLATE_FAILED"
else
  echo "  skip  (python3 not available)"
fi

echo "== cloud backends (google / azure / amazon) =="

if command -v python3 >/dev/null 2>&1; then
  google_call() {
    local mode="$1" text="$2" target="${3:-English}"
    start_mock "$mode"
    printf '%s' "$text" | TRANSLATE_GOOGLE_API_KEY=test-google-key \
      TRANSLATE_GOOGLE_ENDPOINT="http://127.0.0.1:$MOCK_PORT" \
      TRANSLATE_BACKEND=google TRANSLATE_TO="$target" TRANSLATE_CACHE=0 \
      TRANSLATE_FORCE=1 TRANSLATE_TIMEOUT=5 run_in
  }

  out="$(google_call google '你好，世界')"
  eq "google backend parses data.translations[].translatedText" "Hello translated" "$out"
  if grep -q '"target": "en"' "$TMP/req-google.json"; then
    ok "google request sends the target language code"
  else
    bad "google request sends the target language code" '"target": "en"' "$(cat "$TMP/req-google.json" 2>/dev/null)"
  fi
  if grep -qi '^x-goog-api-key: test-google-key' "$TMP/req-google.json.meta"; then
    ok "google request carries the API key header"
  else
    bad "google request carries the API key header" "x-goog-api-key" "$(cat "$TMP/req-google.json.meta" 2>/dev/null)"
  fi
  if grep -q 'POST /language/translate/v2 ' "$TMP/req-google.json.meta"; then
    ok "google request hits the v2 translate endpoint"
  else
    bad "google request hits the v2 translate endpoint" "POST /language/translate/v2" "$(cat "$TMP/req-google.json.meta" 2>/dev/null)"
  fi

  out="$(google_call google-escaped '你好')"
  eq "google HTML entities are decoded" "Don't & won't" "$out"

  out="$(google_call google-echo 'hello world' Japanese)"
  eq "google backend echoes the translated text" "hello world" "$out"
  if grep -q '"target": "ja"' "$TMP/req-google-echo.json"; then
    ok "language names map to google codes (Japanese -> ja)"
  else
    bad "language names map to google codes (Japanese -> ja)" '"target": "ja"' "$(cat "$TMP/req-google-echo.json" 2>/dev/null)"
  fi

  out="$(google_call google-echo 'hello' Chinese)"
  if grep -q '"target": "zh-CN"' "$TMP/req-google-echo.json"; then
    ok "Chinese maps to zh-CN for google"
  else
    bad "Chinese maps to zh-CN for google" '"target": "zh-CN"' "$(cat "$TMP/req-google-echo.json" 2>/dev/null)"
  fi

  code_sample=$'Please keep this block.\n\n```bash\necho "hi"\n```\n\nThanks'
  out="$(google_call google-echo "$code_sample")"
  eq "google backend masks and restores fenced code blocks" "$code_sample" "$out"

  out="$(google_call 401 '你好')"
  has_prefix "google HTTP 401 is a failure" "$out" "TRANSLATE_FAILED"

  out="$(printf '你好' | env -u TRANSLATE_GOOGLE_API_KEY -u GOOGLE_TRANSLATE_API_KEY \
    -u GOOGLE_API_KEY TRANSLATE_BACKEND=google TRANSLATE_CACHE=0 bash "$SCRIPT")"
  has_prefix "google without an API key fails" "$out" "TRANSLATE_FAILED"

  azure_call() {
    local mode="$1" text="$2" target="${3:-English}"
    start_mock "$mode"
    printf '%s' "$text" | TRANSLATE_AZURE_KEY=test-azure-key \
      TRANSLATE_AZURE_REGION=eastus \
      TRANSLATE_AZURE_ENDPOINT="http://127.0.0.1:$MOCK_PORT" \
      TRANSLATE_BACKEND=azure TRANSLATE_TO="$target" TRANSLATE_CACHE=0 \
      TRANSLATE_FORCE=1 TRANSLATE_TIMEOUT=5 run_in
  }

  out="$(azure_call azure '你好')"
  eq "azure backend parses translations[].text" "Hello translated" "$out"
  if grep -qi '^ocp-apim-subscription-key: test-azure-key' "$TMP/req-azure.json.meta"; then
    ok "azure request carries the subscription key header"
  else
    bad "azure request carries the subscription key header" "Ocp-Apim-Subscription-Key" "$(cat "$TMP/req-azure.json.meta" 2>/dev/null)"
  fi
  if grep -qi '^ocp-apim-subscription-region: eastus' "$TMP/req-azure.json.meta"; then
    ok "azure request carries the subscription region header"
  else
    bad "azure request carries the subscription region header" "Ocp-Apim-Subscription-Region: eastus" "$(cat "$TMP/req-azure.json.meta" 2>/dev/null)"
  fi
  if grep -q 'POST /translate?api-version=3.0&to=en ' "$TMP/req-azure.json.meta"; then
    ok "azure request uses the v3 translate endpoint"
  else
    bad "azure request uses the v3 translate endpoint" "POST /translate?api-version=3.0&to=en" "$(cat "$TMP/req-azure.json.meta" 2>/dev/null)"
  fi

  azure_call azure-echo 'hello' Chinese >/dev/null
  if grep -q 'to=zh-Hans' "$TMP/req-azure-echo.json.meta"; then
    ok "Chinese maps to zh-Hans for azure"
  else
    bad "Chinese maps to zh-Hans for azure" "to=zh-Hans" "$(cat "$TMP/req-azure-echo.json.meta" 2>/dev/null)"
  fi

  out="$(azure_call 401 '你好')"
  has_prefix "azure HTTP 401 is a failure" "$out" "TRANSLATE_FAILED"

  amazon_call() {
    local mode="$1" text="$2" target="${3:-English}"
    start_mock "$mode"
    printf '%s' "$text" | env -u AWS_SESSION_TOKEN \
      AWS_ACCESS_KEY_ID=AKIDTEST AWS_SECRET_ACCESS_KEY=SECRET123 \
      TRANSLATE_AMAZON_REGION=us-east-1 \
      TRANSLATE_AMAZON_ENDPOINT="http://127.0.0.1:$MOCK_PORT" \
      TRANSLATE_BACKEND=amazon TRANSLATE_TO="$target" TRANSLATE_CACHE=0 \
      TRANSLATE_FORCE=1 TRANSLATE_TIMEOUT=5 bash "$SCRIPT"
  }

  out="$(amazon_call amazon '你好')"
  eq "amazon backend parses TranslatedText" "Hello translated" "$out"
  if grep -qi '^authorization: AWS4-HMAC-SHA256 Credential=AKIDTEST/[0-9]*/us-east-1/translate/aws4_request' \
      "$TMP/req-amazon.json.meta"; then
    ok "amazon request is SigV4 signed"
  else
    bad "amazon request is SigV4 signed" "Authorization: AWS4-HMAC-SHA256 Credential=AKIDTEST/..." "$(cat "$TMP/req-amazon.json.meta" 2>/dev/null)"
  fi
  if grep -qi '^x-amz-target: AWSShineFrontendService_20170701.TranslateText' "$TMP/req-amazon.json.meta"; then
    ok "amazon request sets the TranslateText target"
  else
    bad "amazon request sets the TranslateText target" "X-Amz-Target: ...TranslateText" "$(cat "$TMP/req-amazon.json.meta" 2>/dev/null)"
  fi
  if grep -q '"SourceLanguageCode": "auto"' "$TMP/req-amazon.json"; then
    ok "amazon request asks for source auto-detection"
  else
    bad "amazon request asks for source auto-detection" '"SourceLanguageCode": "auto"' "$(cat "$TMP/req-amazon.json" 2>/dev/null)"
  fi

  amazon_call amazon-echo 'hello' Chinese >/dev/null
  if grep -q '"TargetLanguageCode": "zh"' "$TMP/req-amazon-echo.json"; then
    ok "Chinese maps to zh for amazon"
  else
    bad "Chinese maps to zh for amazon" '"TargetLanguageCode": "zh"' "$(cat "$TMP/req-amazon-echo.json" 2>/dev/null)"
  fi

  out="$(amazon_call amazon-echo "$code_sample")"
  eq "amazon backend masks and restores fenced code blocks" "$code_sample" "$out"

  out="$(amazon_call 401 '你好')"
  has_prefix "amazon HTTP 401 is a failure" "$out" "TRANSLATE_FAILED"

  out="$(printf '你好' | env -u AWS_ACCESS_KEY_ID -u AWS_SECRET_ACCESS_KEY \
    TRANSLATE_BACKEND=amazon TRANSLATE_CACHE=0 bash "$SCRIPT")"
  has_prefix "amazon without credentials fails" "$out" "TRANSLATE_FAILED"

  # auto selection picks provider keys before falling back to the claude CLI.
  start_mock google
  out="$(printf '你好' | env -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN \
    -u TRANSLATE_BACKEND -u TRANSLATE_AZURE_KEY -u AZURE_TRANSLATOR_KEY \
    -u GOOGLE_TRANSLATE_API_KEY -u GOOGLE_API_KEY \
    TRANSLATE_GOOGLE_API_KEY=test-google-key \
    TRANSLATE_GOOGLE_ENDPOINT="http://127.0.0.1:$MOCK_PORT" \
    TRANSLATE_CACHE=0 TRANSLATE_FORCE=1 bash "$SCRIPT" --meta)"
  case "$out" in
    *'engine=google'*) ok "auto selects google when only a Google key is set" ;;
    *) bad "auto selects google when only a Google key is set" "engine=google" "$out" ;;
  esac

  start_mock amazon
  out="$(printf '你好' | env -u AWS_SESSION_TOKEN -u ANTHROPIC_API_KEY \
    -u ANTHROPIC_AUTH_TOKEN -u TRANSLATE_BACKEND -u TRANSLATE_GOOGLE_API_KEY \
    -u GOOGLE_TRANSLATE_API_KEY -u GOOGLE_API_KEY -u TRANSLATE_AZURE_KEY \
    -u AZURE_TRANSLATOR_KEY \
    TRANSLATE_AMAZON_AUTO=1 AWS_ACCESS_KEY_ID=AKIDTEST \
    AWS_SECRET_ACCESS_KEY=SECRET123 TRANSLATE_AMAZON_REGION=us-east-1 \
    TRANSLATE_AMAZON_ENDPOINT="http://127.0.0.1:$MOCK_PORT" \
    TRANSLATE_CACHE=0 TRANSLATE_FORCE=1 bash "$SCRIPT" --meta)"
  case "$out" in
    *'engine=amazon'*) ok "auto selects amazon when TRANSLATE_AMAZON_AUTO=1" ;;
    *) bad "auto selects amazon when TRANSLATE_AMAZON_AUTO=1" "engine=amazon" "$out" ;;
  esac

  start_mock google
  out="$(printf '你好' | TRANSLATE_GOOGLE_API_KEY=test-google-key \
    TRANSLATE_GOOGLE_ENDPOINT="http://127.0.0.1:$MOCK_PORT" \
    TRANSLATE_BACKEND=gcp TRANSLATE_CACHE=0 TRANSLATE_FORCE=1 run_in --meta)"
  case "$out" in
    *'engine=google'*) ok "backend alias gcp resolves to google" ;;
    *) bad "backend alias gcp resolves to google" "engine=google" "$out" ;;
  esac
else
  echo "  skip  (python3 not available)"
fi

echo "== proxy prototype =="

if command -v python3 >/dev/null 2>&1; then
  PROXY_FAKE="$TMP/fake-translator.sh"
  cat > "$PROXY_FAKE" <<'EOF'
#!/usr/bin/env bash
input="$(cat)"
case " $* " in
  *" --detect "*)
    case "$input" in
      *hello*) printf 'lang=en name=English need=0\n' ;;
      *) printf 'lang=zh name=Chinese need=1\n' ;;
    esac ;;
  *) printf 'TRANSLATED:%s' "$input" ;;
esac
EOF
  chmod +x "$PROXY_FAKE"

  start_mock echo
  PROXY_UPSTREAM="http://127.0.0.1:$MOCK_PORT"
  PROXY_PORT="$(python3 -c 'import socket
s = socket.socket()
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1])
s.close()')"
  TRANSLATE_PROXY_LISTEN="127.0.0.1:$PROXY_PORT" \
    TRANSLATE_PROXY_UPSTREAM="$PROXY_UPSTREAM" \
    TRANSLATE_PROXY_LOG= \
    TRANSLATE_PROXY_SCRIPT="$PROXY_FAKE" \
    python3 "$ROOT/proxy/translate_proxy.py" >/dev/null 2>&1 </dev/null &
  MOCK_PIDS="$MOCK_PIDS $!"

  i=0
  while [ "$i" -lt 100 ]; do
    if python3 -c "import urllib.request
urllib.request.urlopen('http://127.0.0.1:$PROXY_PORT/healthz', timeout=1)" 2>/dev/null; then
      break
    fi
    sleep 0.05
    i=$((i + 1))
  done

  proxy_post() {
    python3 - "$PROXY_PORT" "$1" <<'PY'
import json, sys, urllib.request
port, text = int(sys.argv[1]), sys.argv[2]
body = json.dumps({
    "model": "x",
    "max_tokens": 10,
    "messages": [{"role": "user", "content": text}],
}).encode()
request = urllib.request.Request(
    f"http://127.0.0.1:{port}/v1/messages",
    data=body,
    headers={"content-type": "application/json"},
)
with urllib.request.urlopen(request, timeout=10) as response:
    print(response.read().decode())
PY
  }

  out="$(proxy_post '你好世界')"
  proxy_text="$(printf '%s' "$out" | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
    print("".join(part.get("text", "") for part in data.get("content", [])
                  if part.get("type") == "text"))
except Exception:
    pass
' 2>/dev/null || true)"
  eq "proxy replaces the last user prompt with its translation" "TRANSLATED:你好世界" "$proxy_text"

  out="$(proxy_post 'hello world')"
  proxy_text="$(printf '%s' "$out" | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
    print("".join(part.get("text", "") for part in data.get("content", [])
                  if part.get("type") == "text"))
except Exception:
    pass
' 2>/dev/null || true)"
  eq "proxy leaves English prompts untouched" "hello world" "$proxy_text"
else
  echo "  skip  (python3 not available)"
fi

echo "== inline shell quoting (same heredoc as commands/translate.md) =="

# Simulate what Claude Code does: substitute the user text for $ARGUMENTS, then
# run the resulting shell command in bash.
inline() {
  local text="$1" f="$TMP/inline.sh"
  {
    printf 'bash %q <<'"'"'__CLAUDE_TRANSLATE_EOF_a91f__'"'"'\n' "$SCRIPT"
    printf '%s\n' "$text"
    printf '__CLAUDE_TRANSLATE_EOF_a91f__\n'
  } > "$f"
  TRANSLATE_BACKEND=passthru TRANSLATE_FORCE=1 bash "$f"
}

tricky=$'帮我修复 "引号" 和 \'单引号\' 以及 $HOME $(whoami) \\ 反斜杠\n```bash\necho "hi"\n```'
eq "heredoc passes tricky text intact" "$tricky" "$(inline "$tricky")"

eq "heredoc handles empty argument" "" "$(inline '' | sed 's/^TRANSLATE_EMPTY.*//')"

# Same heredoc, but with the --meta flag the template actually uses.
inline_meta() {
  local text="$1" f="$TMP/inline-meta.sh"
  {
    printf 'bash %q --meta <<'"'"'__CLAUDE_TRANSLATE_EOF_a91f__'"'"'\n' "$SCRIPT"
    printf '%s\n' "$text"
    printf '__CLAUDE_TRANSLATE_EOF_a91f__\n'
  } > "$f"
  TRANSLATE_BACKEND=passthru TRANSLATE_FORCE=1 TRANSLATE_CACHE=0 bash "$f"
}

out="$(inline_meta "$tricky")"
case "$out" in
  TRANSLATE_META\ lang=zh\ name=Chinese*"$tricky"*'TRANSLATION>>>'*)
    ok "--meta heredoc renders META and passes tricky text intact" ;;
  *)
    bad "--meta heredoc renders META and passes tricky text intact" "META + $tricky" "$out" ;;
esac

echo "== command template sanity =="

# shellcheck disable=SC2016
if grep -q '^!`bash "\$HOME/.claude/scripts/claude-translate/translate.sh" --meta <<' "$COMMAND"; then
  ok "template uses inline shell with --meta and a quoted heredoc"
else
  bad "template uses inline shell with --meta and a quoted heredoc" "!\"... --meta <<'DELIM'" "$(grep -n '^!' "$COMMAND" || true)"
fi

if grep -q '^__CLAUDE_TRANSLATE_EOF_a91f__`$' "$COMMAND"; then
  ok "template closes the heredoc delimiter"
else
  bad "template closes the heredoc delimiter" "__CLAUDE_TRANSLATE_EOF_a91f__\`" "not found"
fi

if grep -q '^TRANSLATE_OUTPUT>>>$' "$COMMAND"; then
  ok "template has the output fence"
else
  bad "template has the output fence" "TRANSLATE_OUTPUT>>>" "not found"
fi

for marker in TRANSLATE_EMPTY TRANSLATE_SKIPPED TRANSLATE_FAILED; do
  if grep -q "$marker" "$COMMAND"; then ok "template handles $marker"; else bad "template handles $marker" "$marker" "not found"; fi
done

if grep -q '<<<ORIGINAL' "$COMMAND"; then
  ok "template consumes the ORIGINAL fallback block"
else
  bad "template consumes the ORIGINAL fallback block" "<<<ORIGINAL" "not found"
fi

if grep -q 'TRANSLATE_META' "$COMMAND"; then
  ok "template handles the TRANSLATE_META branch"
else
  bad "template handles the TRANSLATE_META branch" "TRANSLATE_META" "not found"
fi

if grep -q -- '--status' "$COMMAND"; then
  ok "template exposes the status subcommand"
else
  bad "template exposes the status subcommand" "--status" "not found"
fi

if grep -q 'detected:' "$COMMAND"; then
  ok "template displays the detected language"
else
  bad "template displays the detected language" "detected: <name>" "not found"
fi

if grep -q '<<<TRANSLATION' "$COMMAND"; then
  ok "template bounds the translation with fences"
else
  bad "template bounds the translation with fences" "<<<TRANSLATION" "not found"
fi

echo "== installer =="

ICMDS="$TMP/inst-cmds"
ISCRIPTS="$TMP/inst-scripts"
ICMD="$ICMDS/translate.md"

if CLAUDE_COMMANDS_DIR="$ICMDS" CLAUDE_TRANSLATE_DIR="$ISCRIPTS" bash "$ROOT/install.sh" >/dev/null 2>&1; then
  ok "installer runs"
else
  bad "installer runs" "exit 0" "non-zero"
fi

if [ -x "$ISCRIPTS/translate.sh" ]; then
  ok "installed script is executable"
else
  bad "installed script is executable" "0755 $ISCRIPTS/translate.sh" "missing"
fi

if grep -Eq '__CLAUDE_TRANSLATE_EOF_[0-9a-f]+__' "$ICMD"; then
  ok "install generates a random heredoc delimiter"
else
  bad "install generates a random heredoc delimiter" "__CLAUDE_TRANSLATE_EOF_<hex>__" "$(grep -n 'EOF_' "$ICMD" || true)"
fi

if grep -q '__CLAUDE_TRANSLATE_EOF_a91f__' "$ICMD"; then
  bad "the default delimiter is replaced" "no __CLAUDE_TRANSLATE_EOF_a91f__" "$(grep -n 'a91f' "$ICMD")"
else
  ok "the default delimiter is replaced"
fi

delim="$(grep -oE '__CLAUDE_TRANSLATE_EOF_[0-9a-f]+__' "$ICMD" | head -n 1)"
eq "the delimiter is used for open and close" "2" "$(grep -c -- "$delim" "$ICMD")"

if grep -qF -- "$ISCRIPTS/translate.sh" "$ICMD"; then
  ok "install rewrites the script path"
else
  bad "install rewrites the script path" "$ISCRIPTS/translate.sh" "not found"
fi

out="$(printf '' | "$ISCRIPTS/translate.sh")"
has_prefix "installed script passes its self-check" "$out" "TRANSLATE_EMPTY"

# A default install keeps the portable $HOME reference instead of pinning the
# installer's absolute home directory.
mkdir -p "$TMP/home"
( HOME="$TMP/home" bash "$ROOT/install.sh" >/dev/null 2>&1 )
# shellcheck disable=SC2016
if grep -qF '$HOME/.claude/scripts/claude-translate/translate.sh' "$TMP/home/.claude/commands/translate.md"; then
  ok "default install keeps the portable \$HOME path"
else
  # shellcheck disable=SC2016
  bad "default install keeps the portable \$HOME path" '$HOME/.claude/...' "not found"
fi
( HOME="$TMP/home" bash "$ROOT/install.sh" --uninstall >/dev/null 2>&1 )

# The old fixed delimiter is now ordinary text inside the heredoc. Nothing
# after it may run, and the script refuses the marker line.
{
  printf 'bash %q --meta <<'"'"'%s'"'"'\n' "$ISCRIPTS/translate.sh" "$delim"
  printf '%s\n' '原文'
  printf '%s\n' '__CLAUDE_TRANSLATE_EOF_a91f__'
  printf 'touch %q\n' "$TMP/pwned"
  printf '%s\n' "$delim"
} > "$TMP/install-render.sh"
out="$(TRANSLATE_BACKEND=passthru TRANSLATE_FORCE=1 TRANSLATE_CACHE=0 bash "$TMP/install-render.sh")"
has_prefix "old delimiter stays inside the heredoc and is refused" "$out" "TRANSLATE_FAILED"
if [ -e "$TMP/pwned" ]; then
  bad "no shell injection from the old delimiter" "no $TMP/pwned" "file created"
else
  ok "no shell injection from the old delimiter"
fi

mkdir -p "$TMP/proj"
( cd "$TMP/proj" && CLAUDE_TRANSLATE_DIR="$TMP/proj-scripts" bash "$ROOT/install.sh" --project >/dev/null 2>&1 )
if [ -f "$TMP/proj/.claude/commands/translate.md" ]; then
  ok "project install writes .claude/commands"
else
  bad "project install writes .claude/commands" "$TMP/proj/.claude/commands/translate.md" "missing"
fi
( cd "$TMP/proj" && CLAUDE_TRANSLATE_DIR="$TMP/proj-scripts" bash "$ROOT/install.sh" --uninstall --project >/dev/null 2>&1 )
if [ -f "$TMP/proj/.claude/commands/translate.md" ]; then
  bad "project uninstall removes the command" "no translate.md" "still present"
else
  ok "project uninstall removes the command"
fi
if [ -f "$TMP/proj-scripts/translate.sh" ]; then
  ok "project uninstall keeps the shared script"
else
  bad "project uninstall keeps the shared script" "$TMP/proj-scripts/translate.sh" "missing"
fi

mkdir -p "$TMP/purge-cache"
: > "$TMP/purge-cache/entry.txt"
CLAUDE_COMMANDS_DIR="$ICMDS" CLAUDE_TRANSLATE_DIR="$ISCRIPTS" TRANSLATE_CACHE_DIR="$TMP/purge-cache" \
  bash "$ROOT/install.sh" --uninstall --purge >/dev/null 2>&1
if [ -e "$ICMD" ]; then
  bad "uninstall removes the command" "no translate.md" "still present"
else
  ok "uninstall removes the command"
fi
if [ -e "$ISCRIPTS" ]; then
  bad "uninstall removes the script directory" "no $ISCRIPTS" "still present"
else
  ok "uninstall removes the script directory"
fi
if [ -e "$TMP/purge-cache" ]; then
  bad "--purge removes the cache" "no $TMP/purge-cache" "still present"
else
  ok "--purge removes the cache"
fi

echo "== portability =="

# A core.autocrlf=true checkout delivers CRLF. The installer must strip it
# while copying, or the shebang and heredoc terminators break on Windows.
crlfify() { while IFS= read -r line || [ -n "$line" ]; do printf '%s\r\n' "$line"; done < "$1" > "$2"; }

CRLF_ROOT="$TMP/crlf-root"
mkdir -p "$CRLF_ROOT/scripts" "$CRLF_ROOT/commands"
cp "$ROOT/install.sh" "$CRLF_ROOT/install.sh"
crlfify "$SCRIPT" "$CRLF_ROOT/scripts/translate.sh"
crlfify "$COMMAND" "$CRLF_ROOT/commands/translate.md"
CRLF_CMDS="$TMP/crlf-cmds"
CRLF_SCRIPTS="$TMP/crlf-scripts"
if CLAUDE_COMMANDS_DIR="$CRLF_CMDS" CLAUDE_TRANSLATE_DIR="$CRLF_SCRIPTS" \
   bash "$CRLF_ROOT/install.sh" >/dev/null 2>&1; then
  ok "installer accepts a CRLF checkout"
else
  bad "installer accepts a CRLF checkout" "exit 0" "non-zero"
fi

if grep -q "$(printf '\r')" "$CRLF_SCRIPTS/translate.sh" 2>/dev/null; then
  bad "installed script is LF-only" "no CR" "CRLF survived"
else
  ok "installed script is LF-only"
fi

if grep -q "$(printf '\r')" "$CRLF_CMDS/translate.md" 2>/dev/null; then
  bad "rendered command is LF-only" "no CR" "CRLF survived"
else
  ok "rendered command is LF-only"
fi

out="$(printf '' | bash "$CRLF_SCRIPTS/translate.sh" 2>/dev/null)"
has_prefix "script installed from a CRLF checkout still runs" "$out" "TRANSLATE_EMPTY"

# Backslashes cannot be substituted into the template's bash command safely.
rc=0
CLAUDE_COMMANDS_DIR="$TMP/bs-cmds" CLAUDE_TRANSLATE_DIR='C:\Users\test\scripts' \
  bash "$ROOT/install.sh" >/dev/null 2>&1 || rc=$?
eq "installer rejects backslash script directories" "2" "$rc"

if grep -q 'eol=lf' "$ROOT/.gitattributes" 2>/dev/null &&
   grep -Eq '^\*\.sh[[:space:]]+text[[:space:]]+eol=lf' "$ROOT/.gitattributes"; then
  ok ".gitattributes pins shell scripts to LF"
else
  bad ".gitattributes pins shell scripts to LF" "*.sh text eol=lf" "$(cat "$ROOT/.gitattributes" 2>/dev/null)"
fi

# shellcheck disable=SC2016 # the \$HOME reference is literal in the template
for needle in 'ConvertTo-BashPath' 'Random-Hex' 'CLAUDE_TRANSLATE_DIR' \
              '\$HOME/.claude/scripts/claude-translate/translate.sh'; do
  if grep -q "$needle" "$ROOT/install.ps1" 2>/dev/null; then
    ok "PowerShell installer contains $needle"
  else
    bad "PowerShell installer contains $needle" "$needle" "not found"
  fi
done

echo "== plugin packaging =="

SKILL="$ROOT/skills/translate/SKILL.md"
PLUGIN="$ROOT/.claude-plugin/plugin.json"
MARKET="$ROOT/.claude-plugin/marketplace.json"

# shellcheck disable=SC2016
if grep -qF '${CLAUDE_PLUGIN_ROOT}/scripts/translate.sh' "$SKILL"; then
  ok "skill references the bundled script via CLAUDE_PLUGIN_ROOT"
else
  bad "skill references the bundled script via CLAUDE_PLUGIN_ROOT" '${CLAUDE_PLUGIN_ROOT}/scripts/translate.sh' "not found"
fi

if grep -Eq '__CLAUDE_TRANSLATE_EOF_[0-9a-f]+__' "$SKILL"; then
  ok "skill ships a heredoc delimiter"
else
  bad "skill ships a heredoc delimiter" "__CLAUDE_TRANSLATE_EOF_<hex>__" "not found"
fi

if grep -q 'TRANSLATE_META' "$SKILL" && grep -q 'detected:' "$SKILL"; then
  ok "skill handles META output and displays the detected language"
else
  bad "skill handles META output and displays the detected language" "TRANSLATE_META + detected:" "not found"
fi

if grep -q '"name": "prompt"' "$PLUGIN"; then
  ok "plugin manifest has a non-reserved name"
else
  bad "plugin manifest has a non-reserved name" '"name": "prompt"' "$(cat "$PLUGIN" 2>/dev/null)"
fi

if grep -q '"commands": \[\]' "$PLUGIN"; then
  ok "plugin does not expose the user-level \$HOME command template"
else
  bad "plugin does not expose the user-level \$HOME command template" '"commands": []' "$(cat "$PLUGIN" 2>/dev/null)"
fi

if grep -q '"name": "turbosnail-translate"' "$MARKET"; then
  ok "marketplace lists the plugin"
else
  bad "marketplace lists the plugin" '"name": "turbosnail-translate"' "$(cat "$MARKET" 2>/dev/null)"
fi

if [ -x "$ROOT/scripts/on-prompt-submit.sh" ]; then
  ok "hook script is executable"
else
  bad "hook script is executable" "0755 scripts/on-prompt-submit.sh" "not executable"
fi

if grep -q 'on-prompt-submit.sh' "$ROOT/hooks/hooks.json"; then
  ok "hooks.json registers the auto-translate hook"
else
  bad "hooks.json registers the auto-translate hook" "on-prompt-submit.sh" "not found"
fi

if grep -q 'on-session-start.sh' "$ROOT/hooks/hooks.json"; then
  ok "hooks.json registers the bare /translate installer"
else
  bad "hooks.json registers the bare /translate installer" "on-session-start.sh" "not found"
fi

if command -v claude >/dev/null 2>&1; then
  if claude plugin validate --strict "$ROOT" >/dev/null 2>&1; then
    ok "claude plugin validate --strict passes"
  else
    bad "claude plugin validate --strict passes" "Validation passed" "failed"
  fi
else
  echo "  skip  (claude CLI not available)"
fi

echo "== backend defaults =="

if grep -q 'claude-haiku-4-5' "$SCRIPT"; then
  ok "default API model is claude-haiku-4-5"
else
  bad "default API model is claude-haiku-4-5" "claude-haiku-4-5" "$(grep -n 'claude-haiku' "$SCRIPT" || true)"
fi

if grep -q 'claude-haiku-5-5' "$SCRIPT"; then
  bad "nonexistent model id is gone" "no claude-haiku-5-5" "$(grep -n 'claude-haiku-5-5' "$SCRIPT")"
else
  ok "nonexistent model id is gone"
fi

if grep -q 'temperature' "$SCRIPT"; then
  bad "API payload omits temperature" "no temperature field" "$(grep -n 'temperature' "$SCRIPT")"
else
  ok "API payload omits temperature"
fi

echo "== live translation (optional) =="

if [ "$LIVE" -eq 1 ]; then
  out="$(TRANSLATE_CACHE=0 run '帮我重构这个函数的错误处理' 2>"$TMP/live.err")"
  if [ -z "$out" ] || [ "${out#TRANSLATE_FAILED}" != "$out" ]; then
    bad "live translation of Chinese text" "English text" "$out $(cat "$TMP/live.err")"
  elif command -v perl >/dev/null 2>&1 &&
       printf '%s' "$out" | perl -CSD -e 'my $s = do { local $/; <STDIN> }; exit($s =~ /\p{Han}/ ? 0 : 1)'; then
    bad "live translation contains no CJK" "English text" "$out"
  else
    ok "live translation: $out"
  fi
else
  echo "  skip  (pass --live to call the real backend)"
fi

echo
printf 'passed: %d  failed: %d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
