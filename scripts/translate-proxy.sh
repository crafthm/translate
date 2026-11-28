#!/usr/bin/env bash
# Start the rewriting proxy and follow its translation log.
#
#   scripts/translate-proxy.sh              # Codex, follow the log
#   scripts/translate-proxy.sh --claude     # Claude Code
#   scripts/translate-proxy.sh --no-follow  # run the proxy only
#
# Ctrl-C stops both the proxy and the tail.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
umask 077
MODE="codex"
FOLLOW=1

usage() {
  cat <<'EOF'
usage: translate-proxy.sh [--codex|--claude] [--no-follow]

This proxy exists for Codex, which has no hook that can rewrite a prompt
before the model sees it. OpenCode and Pi can do the same rewrite in their
plugin hooks and do not need it.

  --codex       upstream defaults to https://api.openai.com (default)
  --claude      optional: strict replacement for Claude Code,
                upstream defaults to https://api.anthropic.com
  --no-follow   do not tail the translation log

Environment:
  TRANSLATE_PROXY_UPSTREAM  overrides the upstream for either mode
  TRANSLATE_PROXY_LOG       log path (default: $XDG_CACHE_HOME/prompt-translate/proxy-en.log)
  TRANSLATE_PROXY_LISTEN    listen address (default: 127.0.0.1:8788)
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --codex) MODE="codex" ;;
    --claude) MODE="claude" ;;
    --no-follow) FOLLOW=0 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "translate-proxy: unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

if [ "$MODE" = "claude" ]; then
  : "${TRANSLATE_PROXY_UPSTREAM:=https://api.anthropic.com}"
else
  : "${TRANSLATE_PROXY_UPSTREAM:=https://api.openai.com}"
fi
export TRANSLATE_PROXY_UPSTREAM

CACHE_HOME="${XDG_CACHE_HOME:-$HOME/.cache}"
: "${TRANSLATE_PROXY_LOG:=$CACHE_HOME/prompt-translate/proxy-en.log}"
if [ "$TRANSLATE_PROXY_LOG" != "0" ] && [ -n "$TRANSLATE_PROXY_LOG" ]; then
  mkdir -p "$(dirname "$TRANSLATE_PROXY_LOG")"
  touch "$TRANSLATE_PROXY_LOG"
  export TRANSLATE_PROXY_LOG
fi

python3 "$ROOT/proxy/translate_proxy.py" &
proxy_pid=$!

tail_pid=""
cleanup() {
  [ -n "$tail_pid" ] && kill "$tail_pid" 2>/dev/null || true
  kill "$proxy_pid" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

if [ "$FOLLOW" -eq 1 ] && [ -n "${TRANSLATE_PROXY_LOG:-}" ] && [ "$TRANSLATE_PROXY_LOG" != "0" ]; then
  tail -n 20 -F "$TRANSLATE_PROXY_LOG" &
  tail_pid=$!
fi

wait "$proxy_pid"
