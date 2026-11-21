#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMMANDS_DIR="${CLAUDE_COMMANDS_DIR:-$HOME/.claude/commands}"
SCRIPTS_DIR="${CLAUDE_TRANSLATE_DIR:-$HOME/.claude/scripts/claude-translate}"

usage() {
  cat <<EOF
Usage: ./install.sh [--project] [--uninstall] [--help]

  (default)    install the /translate command globally  ($COMMANDS_DIR/translate.md)
               and the script at                        ($SCRIPTS_DIR/translate.sh)
  --project    install the command into ./.claude/commands instead (script stays global)
  --uninstall  remove the installed command and script
  --help       show this help

Environment overrides: CLAUDE_COMMANDS_DIR, CLAUDE_TRANSLATE_DIR
EOF
}

MODE="global"
for arg in "$@"; do
  case "$arg" in
    --project) MODE="project" ;;
    --uninstall) MODE="uninstall" ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown option: $arg" >&2; usage >&2; exit 2 ;;
  esac
done

if [ "$MODE" = "project" ]; then
  COMMANDS_DIR="$PWD/.claude/commands"
fi

if [ "$MODE" = "uninstall" ]; then
  rm -f "$COMMANDS_DIR/translate.md"
  if [ -f "$SCRIPTS_DIR/translate.sh" ]; then
    rm -rf "$SCRIPTS_DIR"
  fi
  echo "uninstalled /translate (command: $COMMANDS_DIR/translate.md, script: $SCRIPTS_DIR)"
  exit 0
fi

mkdir -p "$COMMANDS_DIR" "$SCRIPTS_DIR"
install -m 0644 "$ROOT/commands/translate.md" "$COMMANDS_DIR/translate.md"
install -m 0755 "$ROOT/scripts/translate.sh" "$SCRIPTS_DIR/translate.sh"

echo "installed /translate"
echo "  command: $COMMANDS_DIR/translate.md"
echo "  script : $SCRIPTS_DIR/translate.sh"

# Smoke test: make sure the script at least runs and reports its contract.
if printf '' | "$SCRIPTS_DIR/translate.sh" | grep -q '^TRANSLATE_EMPTY'; then
  echo "  self-check: ok"
else
  echo "  self-check: FAILED (script did not return TRANSLATE_EMPTY on empty input)" >&2
  exit 1
fi

cat <<'EOF'

Next steps:
  1. Restart the Claude Code session (or start a new one) so the command is picked up.
  2. Try:  /translate 帮我重构这个函数的错误处理
  3. If translation fails, run with TRANSLATE_DEBUG=1 to see backend diagnostics:
       TRANSLATE_DEBUG=1 ~/.claude/scripts/claude-translate/translate.sh 你好
EOF
