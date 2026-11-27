#!/usr/bin/env bash
# SessionStart hook: expose a bare /translate command for plugin users.
#
# Claude Code namespaces plugin components, so the plugin itself cannot provide
# /translate. This hook copies the backend to a stable data directory and writes
# a small user-level command at ~/.claude/commands/translate.md. It never
# overwrites an existing user-authored command and always exits 0.
set -uo pipefail

ROOT="${CLAUDE_PLUGIN_ROOT:-}"
if [ -z "$ROOT" ] || [ ! -d "$ROOT" ]; then
  ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." 2>/dev/null && pwd)" || exit 0
fi

TEMPLATE="$ROOT/adapters/claude/commands/translate.md"
SOURCE_SCRIPT="$ROOT/scripts/translate.sh"
SOURCE_HOOK="$ROOT/scripts/on-prompt-submit.sh"
[ -f "$TEMPLATE" ] && [ -f "$SOURCE_SCRIPT" ] && [ -f "$SOURCE_HOOK" ] || exit 0

CONFIG_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
COMMANDS_DIR="${CLAUDE_COMMANDS_DIR:-$CONFIG_DIR/commands}"
DATA_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/prompt-translate"
TARGET="$COMMANDS_DIR/translate.md"
SCRIPT="$DATA_DIR/translate.sh"
HOOK="$DATA_DIR/on-prompt-submit.sh"

case "$DATA_DIR$COMMANDS_DIR" in
  *'"'*|*'$'*|*'`'*|*$'\n'*|*\\*) exit 0 ;;
esac

mkdir -p "$DATA_DIR" 2>/dev/null || exit 0
if ! tr -d '\r' < "$SOURCE_SCRIPT" > "$SCRIPT.tmp.$$" 2>/dev/null; then
  rm -f "$SCRIPT.tmp.$$" 2>/dev/null
  exit 0
fi
mv "$SCRIPT.tmp.$$" "$SCRIPT" 2>/dev/null || exit 0
chmod 0755 "$SCRIPT" 2>/dev/null || true
if ! tr -d '\r' < "$SOURCE_HOOK" > "$HOOK.tmp.$$" 2>/dev/null; then
  rm -f "$HOOK.tmp.$$" 2>/dev/null
  exit 0
fi
mv "$HOOK.tmp.$$" "$HOOK" 2>/dev/null || exit 0
chmod 0755 "$HOOK" 2>/dev/null || true

# Respect an existing command, whether user-authored or installed earlier.
[ -e "$TARGET" ] && exit 0

random_hex() {
  if [ -r /dev/urandom ] && command -v od >/dev/null 2>&1; then
    od -An -N8 -tx1 /dev/urandom | tr -d ' \n'
  else
    printf '%s%s' "$$" "${RANDOM:-0}"
  fi
}

sed_replacement() { printf '%s' "$1" | sed 's/[\/&|\\]/\\&/g'; }

script_repl="$(sed_replacement "$SCRIPT")"
hook_repl="$(sed_replacement "$HOOK")"
delim="__TRANSLATE_EOF_$(random_hex)__"
input_delim="__TRANSLATE_INPUT_EOF_$(random_hex)__"

mkdir -p "$COMMANDS_DIR" 2>/dev/null || exit 0
tmp="$TARGET.tmp.$$"
if ! sed -e "s|__TRANSLATE_SCRIPT__|$script_repl|g" \
         -e "s|__TRANSLATE_HOOK__|$hook_repl|g" \
         -e "s|__TRANSLATE_EOF_a91f__|$delim|g" \
         -e "s|__TRANSLATE_INPUT_EOF_a91f__|$input_delim|g" \
         "$TEMPLATE" > "$tmp" 2>/dev/null; then
  rm -f "$tmp" 2>/dev/null
  exit 0
fi
if grep -qF '__TRANSLATE_SCRIPT__' "$tmp" 2>/dev/null; then
  rm -f "$tmp" 2>/dev/null
  exit 0
fi
mv "$tmp" "$TARGET" 2>/dev/null || rm -f "$tmp" 2>/dev/null
chmod 0644 "$TARGET" 2>/dev/null || true
exit 0
