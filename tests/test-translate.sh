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
