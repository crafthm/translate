#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Literal placeholder as it appears in the command template.
# shellcheck disable=SC2016
DEFAULT_SCRIPT_REF='$HOME/.claude/scripts/claude-translate/translate.sh'
DEFAULT_DELIM='__CLAUDE_TRANSLATE_EOF_a91f__'

usage() {
  cat <<EOF
Usage: ./install.sh [--project] [--uninstall [--purge]] [--help]

  (default)          install the /translate command globally  ($HOME/.claude/commands/translate.md)
                     and the script at                        ($HOME/.claude/scripts/claude-translate/translate.sh)
  --project          install the command into ./.claude/commands (the script stays global)
  --uninstall        remove the installed command and script
  --purge            with --uninstall, also delete the translation cache
  --help             show this help

Each install generates a random heredoc delimiter for the command template and
rewrites the script path, so the template never depends on a fixed marker.

Environment overrides: CLAUDE_COMMANDS_DIR, CLAUDE_TRANSLATE_DIR,
                       TRANSLATE_CACHE_DIR
EOF
}

MODE="install"
PROJECT=0
PURGE=0
for arg in "$@"; do
  case "$arg" in
    --project) PROJECT=1 ;;
    --uninstall) MODE="uninstall" ;;
    --purge) PURGE=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown option: $arg" >&2; usage >&2; exit 2 ;;
  esac
done

if [ "$PURGE" = 1 ] && [ "$MODE" != "uninstall" ]; then
  echo "--purge can only be used with --uninstall" >&2
  exit 2
fi

COMMANDS_DIR="${CLAUDE_COMMANDS_DIR:-$HOME/.claude/commands}"
SCRIPTS_DIR="${CLAUDE_TRANSLATE_DIR:-$HOME/.claude/scripts/claude-translate}"
CACHE_DIR="${TRANSLATE_CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/claude-translate}"

if [ "$PROJECT" = 1 ]; then
  COMMANDS_DIR="$PWD/.claude/commands"
fi
COMMAND_FILE="$COMMANDS_DIR/translate.md"

if [ "$MODE" = "uninstall" ]; then
  rm -f "$COMMAND_FILE"
  removed_script=0
  # A project install shares the global script; leave it in place.
  if [ "$PROJECT" = 0 ] && [ -f "$SCRIPTS_DIR/translate.sh" ]; then
    rm -rf "$SCRIPTS_DIR"
    removed_script=1
  fi
  echo "uninstalled /translate"
  echo "  command: $COMMAND_FILE"
  if [ "$PROJECT" = 1 ]; then
    echo "  script : kept ($SCRIPTS_DIR; shared install)"
  elif [ "$removed_script" = 1 ]; then
    echo "  script : removed ($SCRIPTS_DIR)"
  fi
  if [ "$PURGE" = 1 ]; then
    rm -rf "$CACHE_DIR"
    echo "  cache  : removed ($CACHE_DIR)"
  fi
  exit 0
fi

# The path is substituted into a double-quoted shell command in the template.
case "$SCRIPTS_DIR" in
  *'"'*|*'$'*|*'`'*|*\\*|*$'\n'*)
    echo "unsupported script directory: $SCRIPTS_DIR (shell-special characters)" >&2
    exit 2 ;;
esac

random_hex() {
  if [ -r /dev/urandom ] && command -v od >/dev/null 2>&1; then
    od -An -N8 -tx1 /dev/urandom | tr -d ' \n'
  else
    printf '%s%s%s' "$$" "${RANDOM:-0}" "${RANDOM:-0}"
  fi
}

# Escape a string for use as a sed BRE pattern / replacement.
sed_pattern() { printf '%s' "$1" | sed 's/[][\\.^$*|]/\\&/g'; }
sed_replacement() { printf '%s' "$1" | sed 's/[\/&|\\]/\\&/g'; }

DELIM="__CLAUDE_TRANSLATE_EOF_$(random_hex)__"
PATH_RE="$(sed_pattern "$DEFAULT_SCRIPT_REF")"
PATH_NEW="$(sed_replacement "$SCRIPTS_DIR/translate.sh")"

mkdir -p "$COMMANDS_DIR" "$SCRIPTS_DIR"
install -m 0755 "$ROOT/scripts/translate.sh" "$SCRIPTS_DIR/translate.sh"

if [ "$SCRIPTS_DIR" = "$HOME/.claude/scripts/claude-translate" ]; then
  # Default install: keep the portable $HOME reference from the template.
  RENDERED_PATH="$DEFAULT_SCRIPT_REF"
  sed -e "s|$DEFAULT_DELIM|$DELIM|g" \
    "$ROOT/commands/translate.md" > "$COMMAND_FILE"
else
  RENDERED_PATH="$SCRIPTS_DIR/translate.sh"
  sed -e "s|$PATH_RE|$PATH_NEW|g" \
      -e "s|$DEFAULT_DELIM|$DELIM|g" \
    "$ROOT/commands/translate.md" > "$COMMAND_FILE"
fi
chmod 0644 "$COMMAND_FILE"

if ! grep -qF -- "$DELIM" "$COMMAND_FILE" || ! grep -qF -- "$RENDERED_PATH" "$COMMAND_FILE"; then
  echo "install: template rendering failed" >&2
  exit 1
fi

echo "installed /translate"
echo "  command: $COMMAND_FILE"
echo "  script : $SCRIPTS_DIR/translate.sh"
echo "  heredoc: $DELIM"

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