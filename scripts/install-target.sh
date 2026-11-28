#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TARGET=""
PROJECT=0
UNINSTALL=0
LEGACY=0
WITH_HOOK=0

usage() {
  cat <<'EOF'
Usage: bash scripts/install-target.sh --target <claude|opencode|codex|pi|all> [options]

Options:
  --target <name>  agent to install (default: all)
  --project        install into the current project instead of the user directory
  --uninstall      remove the selected adapter files
  --legacy-prompt  also install the deprecated Codex prompt template
  --with-hook      install a UserPromptSubmit hook template
  -h, --help       show this help

Environment overrides:
  TRANSLATE_INSTALL_DIR  shared script directory
  CLAUDE_COMMANDS_DIR    Claude command directory
  OPENCODE_DIR           OpenCode config directory
  CODEX_HOME             Codex config directory
  PI_CODING_AGENT_DIR    Pi agent directory
  PI_SKILLS_DIR          Pi skill directory

The shared script is installed once at:
  ${XDG_DATA_HOME:-$HOME/.local/share}/prompt-translate/translate.sh
EOF
}

die() { echo "install-target: $*" >&2; exit 2; }

while [ "$#" -gt 0 ]; do
  case "$1" in
    --target) [ "$#" -ge 2 ] || die "--target needs a value"; TARGET="$2"; shift 2 ;;
    --target=*) TARGET="${1#*=}"; shift ;;
    --project) PROJECT=1; shift ;;
    --uninstall) UNINSTALL=1; shift ;;
    --legacy-prompt) LEGACY=1; shift ;;
    --with-hook) WITH_HOOK=1; shift ;;
    -h|--help) usage; exit 0 ;;
    claude|opencode|codex|pi|all) [ -z "$TARGET" ] || die "target already set"; TARGET="$1"; shift ;;
    *) die "unknown option: $1" ;;
  esac
done

[ -n "$TARGET" ] || TARGET=all
case "$TARGET" in
  claude|opencode|codex|pi|all) ;;
  *) die "unknown target: $TARGET" ;;
esac

want() {
  [ "$TARGET" = "all" ] || [ "$TARGET" = "$1" ]
}

check_path() {
  case "$1" in
    *'"'*|*'$'*|*'`'*|*$'\n'*|*\\*)
      die "unsupported path (quote, dollar, backtick, backslash, or newline): $1" ;;
  esac
}

have() { command -v "$1" >/dev/null 2>&1; }

random_hex() {
  if [ -r /dev/urandom ] && have od; then
    od -An -N8 -tx1 /dev/urandom | tr -d ' \n'
  else
    printf '%s%s%s' "$$" "${RANDOM:-0}" "${RANDOM:-0}"
  fi
}

sed_replacement() { printf '%s' "$1" | sed 's/[\/&|\\]/\\&/g'; }

DELIM="__TRANSLATE_EOF_$(random_hex)__"
INPUT_DELIM="__TRANSLATE_INPUT_EOF_$(random_hex)__"

DATA_DIR="${TRANSLATE_INSTALL_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/prompt-translate}"
SHARED_SCRIPT="$DATA_DIR/translate.sh"
SHARED_HOOK="$DATA_DIR/on-prompt-submit.sh"
check_path "$DATA_DIR"

render_file() {
  src="$1"
  dst="$2"
  script_repl="$(sed_replacement "$3")"
  hook_repl="$(sed_replacement "$4")"
  mkdir -p "$(dirname "$dst")"
  tmp="$dst.tmp.$$"
  tr -d '\r' < "$src" |
    sed -e "s|__TRANSLATE_SCRIPT__|$script_repl|g" \
        -e "s|__TRANSLATE_HOOK__|$hook_repl|g" \
        -e "s|__TRANSLATE_EOF_a91f__|$DELIM|g" \
        -e "s|__TRANSLATE_INPUT_EOF_a91f__|$INPUT_DELIM|g" > "$tmp"
  mv "$tmp" "$dst"
  chmod 0644 "$dst" 2>/dev/null || true
  if grep -q "$(printf '\r')" "$dst" 2>/dev/null; then
    die "CRLF survived rendering in $dst"
  fi
  if grep -qF '__TRANSLATE_SCRIPT__' "$src" && grep -qF '__TRANSLATE_SCRIPT__' "$dst"; then
    die "script path was not rendered in $dst"
  fi
  if grep -qF '__TRANSLATE_HOOK__' "$src" && grep -qF '__TRANSLATE_HOOK__' "$dst"; then
    die "hook path was not rendered in $dst"
  fi
}

copy_script() {
  mkdir -p "$DATA_DIR"
  tr -d '\r' < "$ROOT/scripts/translate.sh" > "$SHARED_SCRIPT"
  chmod 0755 "$SHARED_SCRIPT" 2>/dev/null || true
  tr -d '\r' < "$ROOT/scripts/on-prompt-submit.sh" > "$SHARED_HOOK"
  chmod 0755 "$SHARED_HOOK" 2>/dev/null || true
}

self_check() {
  if ! printf '' | bash "$1" | grep -q '^TRANSLATE_EMPTY'; then
    die "self-check failed: $1 did not return TRANSLATE_EMPTY"
  fi
}

install_portable_skill() {
  local dest="$1" script="$2" name="${3:-translate-prompt}" tmp
  render_file "$ROOT/adapters/portable/skills/translate-prompt/SKILL.md" "$dest" "$script" "$script"
  if [ "$name" != "translate-prompt" ]; then
    tmp="$dest.tmp.$$"
    sed -e "s|^name: translate-prompt\$|name: $name|" "$dest" > "$tmp"
    mv "$tmp" "$dest"
    chmod 0644 "$dest" 2>/dev/null || true
    grep -q "^name: $name\$" "$dest" || die "skill name was not rendered in $dest"
  fi
}

remove_if_exists() {
  if [ -f "$1" ]; then
    rm -f "$1"
  fi
  return 0
}

CLAUDE_COMMANDS_DIR_SET=0
if [ -n "${CLAUDE_COMMANDS_DIR:-}" ]; then
  CLAUDE_COMMANDS_DIR_SET=1
fi
CLAUDE_COMMANDS_DIR="${CLAUDE_COMMANDS_DIR:-$HOME/.claude/commands}"
if [ "$PROJECT" = 1 ] && [ "$CLAUDE_COMMANDS_DIR_SET" = 0 ]; then
  CLAUDE_COMMANDS_DIR="$PWD/.claude/commands"
fi
CLAUDE_BASE="$(dirname "$CLAUDE_COMMANDS_DIR")"

OPENCODE_BASE="${OPENCODE_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/opencode}"
CODEX_BASE="${CODEX_HOME:-$HOME/.codex}"
PI_BASE="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}"
PI_SKILLS="${PI_SKILLS_DIR:-$HOME/.agents/skills}"
if [ "$PROJECT" = 1 ]; then
  [ -n "${OPENCODE_DIR:-}" ] || OPENCODE_BASE="$PWD/.opencode"
  [ -n "${CODEX_HOME:-}" ] || CODEX_BASE="$PWD/.codex"
  [ -n "${PI_CODING_AGENT_DIR:-}" ] || PI_BASE="$PWD/.pi"
  [ -n "${PI_SKILLS_DIR:-}" ] || PI_SKILLS="$PWD/.agents/skills"
fi
check_path "$CLAUDE_COMMANDS_DIR"
check_path "$OPENCODE_BASE"
check_path "$CODEX_BASE"
check_path "$PI_BASE"
check_path "$PI_SKILLS"

if [ "$UNINSTALL" = 1 ]; then
  if want claude; then
    remove_if_exists "$CLAUDE_COMMANDS_DIR/translate.md"
    remove_if_exists "$CLAUDE_BASE/skills/translate-prompt/SKILL.md"
    remove_if_exists "$CLAUDE_BASE/hooks/prompt-translate.json"
  fi
  if want opencode; then
    remove_if_exists "$OPENCODE_BASE/commands/translate.md"
    remove_if_exists "$OPENCODE_BASE/skills/translate-prompt/SKILL.md"
  fi
  if want codex; then
    remove_if_exists "$CODEX_BASE/skills/translate-prompt/SKILL.md"
    remove_if_exists "$CODEX_BASE/skills/translate/SKILL.md"
    remove_if_exists "$CODEX_BASE/prompts/translate.md"
    remove_if_exists "$CODEX_BASE/hooks/prompt-translate.json"
  fi
  if want pi; then
    remove_if_exists "$PI_BASE/prompts/translate.md"
    remove_if_exists "$PI_SKILLS/translate-prompt/SKILL.md"
  fi
  if [ "$TARGET" = "all" ]; then
    remove_if_exists "$SHARED_SCRIPT"
    remove_if_exists "$SHARED_HOOK"
  fi
  echo "uninstalled target: $TARGET"
  exit 0
fi

if want claude; then
  copy_script
  self_check "$SHARED_SCRIPT"
  render_file "$ROOT/adapters/claude/commands/translate.md" \
    "$CLAUDE_COMMANDS_DIR/translate.md" "$SHARED_SCRIPT" "$SHARED_HOOK"
  install_portable_skill "$CLAUDE_BASE/skills/translate-prompt/SKILL.md" "$SHARED_SCRIPT"
  if [ "$WITH_HOOK" = 1 ]; then
    render_file "$ROOT/hooks/claude-hooks.json" "$CLAUDE_BASE/hooks/prompt-translate.json" \
      "$SHARED_SCRIPT" "$SHARED_HOOK"
  fi
  echo "installed claude (bare directory install; plugin install is preferred)"
fi

if want opencode || want codex || want pi; then
  copy_script
  self_check "$SHARED_SCRIPT"
fi

if want opencode; then
  render_file "$ROOT/adapters/opencode/commands/translate.md" \
    "$OPENCODE_BASE/commands/translate.md" "$SHARED_SCRIPT" "$SHARED_HOOK"
  install_portable_skill "$OPENCODE_BASE/skills/translate-prompt/SKILL.md" "$SHARED_SCRIPT"
  if [ "$WITH_HOOK" = 1 ]; then
    echo "opencode: hook needs an OpenCode plugin; script is at $SHARED_HOOK" >&2
  fi
  echo "installed opencode"
fi

if want codex; then
  install_portable_skill "$CODEX_BASE/skills/translate/SKILL.md" "$SHARED_SCRIPT" translate
  if [ "$LEGACY" = 1 ]; then
    render_file "$ROOT/adapters/codex/prompts/translate.md" \
      "$CODEX_BASE/prompts/translate.md" "$SHARED_SCRIPT" "$SHARED_HOOK"
  fi
  if [ "$WITH_HOOK" = 1 ]; then
    hook_out="$CODEX_BASE/hooks/prompt-translate.json"
    render_file "$ROOT/hooks/codex-hooks.json" "$hook_out" "$SHARED_SCRIPT" "$SHARED_HOOK"
    echo "codex: hook template written to $hook_out (merge it into the Codex hook config)" >&2
  fi
  echo "installed codex"
fi

if want pi; then
  render_file "$ROOT/adapters/pi/prompts/translate.md" \
    "$PI_BASE/prompts/translate.md" "$SHARED_SCRIPT" "$SHARED_HOOK"
  install_portable_skill "$PI_SKILLS/translate-prompt/SKILL.md" "$SHARED_SCRIPT"
  if [ "$WITH_HOOK" = 1 ]; then
    echo "pi: hook needs a Pi extension; script is at $SHARED_HOOK" >&2
  fi
  echo "installed pi"
fi

echo "shared script: $SHARED_SCRIPT"
