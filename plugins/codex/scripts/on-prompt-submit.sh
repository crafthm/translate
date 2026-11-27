#!/usr/bin/env bash
# UserPromptSubmit hook: opt-in automatic translation context (design M3).
#
# Disabled by default. Enable with TRANSLATE_AUTO=1 in the environment or in
# ~/.config/claude-translate/config. The hook never blocks a prompt: on any
# error, timeout, or failed translation it exits 0 with no output.
#
# Output: {"hookSpecificOutput":{"hookEventName":"UserPromptSubmit",
#          "additionalContext":"..."}} so the model sees the English version
# alongside the original prompt. UserPromptSubmit cannot replace the prompt.
set -uo pipefail

CONFIG="${TRANSLATE_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/claude-translate/config}"
AUTO="${TRANSLATE_AUTO:-}"
if [ -z "$AUTO" ] && [ -r "$CONFIG" ]; then
  AUTO="$(sed -n 's/^TRANSLATE_AUTO=//p' "$CONFIG" 2>/dev/null | tail -n 1)"
fi
[ "${AUTO:-0}" = "1" ] || exit 0

# Drain stdin first so the harness never sees a broken pipe.
PAYLOAD="$(cat 2>/dev/null || true)"
[ -n "$PAYLOAD" ] || exit 0

if [ -n "${TRANSLATE_SCRIPT:-}" ]; then
  SCRIPT="$TRANSLATE_SCRIPT"
elif [ -n "${CLAUDE_PLUGIN_ROOT:-}" ] && [ -f "$CLAUDE_PLUGIN_ROOT/scripts/translate.sh" ]; then
  SCRIPT="$CLAUDE_PLUGIN_ROOT/scripts/translate.sh"
else
  SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/translate.sh"
fi
[ -f "$SCRIPT" ] || exit 0

TIMEOUT="${TRANSLATE_AUTO_TIMEOUT:-5}"

if command -v python3 >/dev/null 2>&1; then
  PROMPT="$(printf '%s' "$PAYLOAD" | python3 -c '
import json, sys
try:
    print(json.load(sys.stdin).get("prompt", ""))
except Exception:
    pass
' 2>/dev/null || true)"
elif command -v jq >/dev/null 2>&1 && jq -n '{}' >/dev/null 2>&1; then
  PROMPT="$(printf '%s' "$PAYLOAD" | jq -r '.prompt // ""' 2>/dev/null || true)"
else
  exit 0
fi
[ -n "${PROMPT//[[:space:]]/}" ] || exit 0

# Slash commands and paths are not translated automatically.
case "$PROMPT" in
  /*) exit 0 ;;
esac

run_limited() {
  if command -v timeout >/dev/null 2>&1; then
    timeout "$TIMEOUT" "$@"
  else
    "$@"
  fi
}

DETECT="$(printf '%s' "$PROMPT" | run_limited "$SCRIPT" --detect 2>/dev/null || true)"
case "$DETECT" in
  *need=1*) ;;
  *) exit 0 ;;
esac

OUT="$(printf '%s' "$PROMPT" | run_limited "$SCRIPT" --meta 2>/dev/null || true)"
case "$OUT" in
  TRANSLATE_META*) ;;
  *) exit 0 ;;
esac

TRANSLATION="$(printf '%s\n' "$OUT" | awk '
  /^<<<TRANSLATION$/ { fence = 1; next }
  /^TRANSLATION>>>$/ { fence = 0 }
  fence { print }
')"
[ -n "${TRANSLATION//[[:space:]]/}" ] || exit 0

# Keep the injected context small (UserPromptSubmit context is capped).
if [ "${#TRANSLATION}" -gt 4000 ]; then
  TRANSLATION="${TRANSLATION:0:4000}..."
fi
CONTEXT="English translation of the user's prompt (use it for disambiguation): $TRANSLATION"

if command -v python3 >/dev/null 2>&1; then
  printf '%s' "$CONTEXT" | python3 -c '
import json, sys
print(json.dumps({"hookSpecificOutput": {
    "hookEventName": "UserPromptSubmit",
    "additionalContext": sys.stdin.read(),
}}))
'
elif command -v jq >/dev/null 2>&1 && jq -n '{}' >/dev/null 2>&1; then
  jq -n --arg t "$CONTEXT" \
    '{hookSpecificOutput:{hookEventName:"UserPromptSubmit",additionalContext:$t}}'
fi
exit 0
