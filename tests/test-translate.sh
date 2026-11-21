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
trap 'rm -rf "$TMP"' EXIT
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
out2="$(printf '缓存测试文本' | TRANSLATE_BACKEND=none run_in)"
eq "second call is served from cache" "$out1" "$out2"

out3="$(printf '缓存测试文本2' | TRANSLATE_BACKEND=passthru TRANSLATE_FORCE=1 run_in --no-cache)"
eq "--no-cache bypasses the cache" '缓存测试文本2' "$out3"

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

echo "== command template sanity =="

if grep -q '^!`bash "\$HOME/.claude/scripts/claude-translate/translate.sh" <<' "$COMMAND"; then
  ok "template uses inline shell with a quoted heredoc"
else
  bad "template uses inline shell with a quoted heredoc" "!\"... <<'DELIM'" "$(grep -n '^!' "$COMMAND" || true)"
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

echo "== live translation (optional) =="

if [ "$LIVE" -eq 1 ]; then
  out="$(TRANSLATE_CACHE=0 run '帮我重构这个函数的错误处理' 2>"$TMP/live.err")"
  if [ -z "$out" ] || [ "${out#TRANSLATE_FAILED}" != "$out" ]; then
    bad "live translation of Chinese text" "English text" "$out $(cat "$TMP/live.err")"
  elif printf '%s' "$out" | LC_ALL=C grep -qP '[\x{4E00}-\x{9FFF}]'; then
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
