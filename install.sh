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
CRLF line endings are stripped while copying, so a Windows checkout works.

Platforms: Linux, macOS, and Windows via Git Bash (bash install.sh). On Windows
you can also use the native installer: powershell -File install.ps1.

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
  *'"'*|*'$'*|*'`'*|*$'\n'*)
    echo "unsupported script directory: $SCRIPTS_DIR (shell-special characters)" >&2
    exit 2 ;;
  *\\*)
    echo "unsupported script directory: $SCRIPTS_DIR (backslashes; use forward slashes, e.g. /c/Users/you/.claude/scripts)" >&2
    exit 2 ;;
esac

have() { command -v "$1" >/dev/null 2>&1; }

random_hex() {
  if [ -r /dev/urandom ] && have od; then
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

# Copy with CRLF stripped: a checkout with core.autocrlf=true (the default on
# Windows) would otherwise break the shebang and every heredoc terminator.
# `tr` is used instead of `sed 's/\r$//'` because BSD sed has no \r escape.
# `install` is not part of Git for Windows' coreutils, so cp+chmod is used.
crlf_stripped=0
if grep -q "$(printf '\r')" "$ROOT/scripts/translate.sh" 2>/dev/null; then
  crlf_stripped=1
fi
tr -d '\r' < "$ROOT/scripts/translate.sh" > "$SCRIPTS_DIR/translate.sh"
chmod 0755 "$SCRIPTS_DIR/translate.sh" 2>/dev/null || true

if [ "$SCRIPTS_DIR" = "$HOME/.claude/scripts/claude-translate" ]; then
  # Default install: keep the portable $HOME reference from the template.
  RENDERED_PATH="$DEFAULT_SCRIPT_REF"
  tr -d '\r' < "$ROOT/commands/translate.md" |
    sed -e "s|$DEFAULT_DELIM|$DELIM|g" > "$COMMAND_FILE"
else
  RENDERED_PATH="$SCRIPTS_DIR/translate.sh"
  tr -d '\r' < "$ROOT/commands/translate.md" |
    sed -e "s|$PATH_RE|$PATH_NEW|g" \
        -e "s|$DEFAULT_DELIM|$DELIM|g" > "$COMMAND_FILE"
fi
chmod 0644 "$COMMAND_FILE" 2>/dev/null || true

if ! grep -qF -- "$DELIM" "$COMMAND_FILE" || ! grep -qF -- "$RENDERED_PATH" "$COMMAND_FILE"; then
  echo "install: template rendering failed" >&2
  exit 1
fi
if grep -q "$(printf '\r')" "$COMMAND_FILE" 2>/dev/null; then
  echo "install: CRLF survived rendering in $COMMAND_FILE" >&2
  exit 1
fi

echo "installed /translate"
echo "  command: $COMMAND_FILE"
echo "  script : $SCRIPTS_DIR/translate.sh"
echo "  heredoc: $DELIM"
if [ "$crlf_stripped" = 1 ]; then
  echo "  note   : stripped CRLF line endings from the source (core.autocrlf?)"
fi

# Smoke test: make sure the script at least runs and reports its contract.
# `bash <path>` (not the path alone) so a missing exec bit on NTFS is harmless.
if printf '' | bash "$SCRIPTS_DIR/translate.sh" | grep -q '^TRANSLATE_EMPTY'; then
  echo "  self-check: ok"
else
  echo "  self-check: FAILED (script did not return TRANSLATE_EMPTY on empty input)" >&2
  exit 1
fi

# Dependencies that live inside bash, not on the Windows PATH: warn, never fail.
hash_tool=""
for tool in sha256sum shasum openssl; do
  if have "$tool"; then hash_tool="$tool"; break; fi
done
if [ -z "$hash_tool" ]; then
  echo "  warn: no sha256sum/shasum/openssl; the cache and the amazon backend are disabled" >&2
fi
if ! have jq && ! have python3; then
  echo "  warn: neither jq nor python3 found; the api/google/azure backends need one" >&2
fi
if ! have timeout; then
  echo "  note: no timeout(1); the auto-translate hook relies on the script's own curl timeout" >&2
fi

cat <<'EOF'

Next steps:
  1. Restart the Claude Code session (or start a new one) so the command is picked up.
  2. Try:  /translate 帮我重构这个函数的错误处理
  3. If translation fails, run with TRANSLATE_DEBUG=1 to see backend diagnostics:
       TRANSLATE_DEBUG=1 ~/.claude/scripts/claude-translate/translate.sh 你好
EOF