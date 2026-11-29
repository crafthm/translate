#!/usr/bin/env bash
# Tests for the multi-agent adapters and scripts/install-target.sh.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); printf '  ok    %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n        expected: %q\n        actual:   %q\n' "$1" "$2" "$3"; }

check_file() {
  if [ -f "$2" ]; then ok "$1"; else bad "$1" "file $2" "missing"; fi
}

check_contains() {
  if grep -qF -- "$2" "$3" 2>/dev/null; then
    ok "$1"
  else
    bad "$1" "contains $2" "not found in $3"
  fi
}

check_absent() {
  if grep -qF -- "$2" "$3" 2>/dev/null; then
    bad "$1" "does not contain $2" "found in $3"
  else
    ok "$1"
  fi
}

mkdir -p "$TMP/home"
export HOME="$TMP/home"
export TRANSLATE_INSTALL_DIR="$TMP/data"
export OPENCODE_DIR="$TMP/opencode"
export CODEX_HOME="$TMP/codex"
export PI_CODING_AGENT_DIR="$TMP/pi"
export PI_SKILLS_DIR="$TMP/pi-skills"

printf 'Adapter tests\n'

bash "$ROOT/scripts/install-target.sh" --target all --legacy-prompt --with-hook >/dev/null
rc=$?
if [ "$rc" -eq 0 ]; then ok "installer exits 0"; else bad "installer exits 0" "0" "$rc"; fi

check_file "Claude command installed" "$HOME/.claude/commands/translate.md"
check_file "Claude skill installed" "$HOME/.claude/skills/translate-prompt/SKILL.md"
check_file "Claude hook template installed" "$HOME/.claude/hooks/prompt-translate.json"
check_file "OpenCode command installed" "$OPENCODE_DIR/commands/translate.md"
check_file "OpenCode skill installed" "$OPENCODE_DIR/skills/translate-prompt/SKILL.md"
check_file "Codex skill installed" "$CODEX_HOME/skills/translate/SKILL.md"
check_file "Codex legacy prompt installed" "$CODEX_HOME/prompts/translate.md"
check_file "Codex hook template installed" "$CODEX_HOME/hooks/prompt-translate.json"
check_file "Pi prompt installed" "$PI_CODING_AGENT_DIR/prompts/translate.md"
check_file "Pi skill installed" "$PI_SKILLS_DIR/translate-prompt/SKILL.md"
check_file "Shared script installed" "$TRANSLATE_INSTALL_DIR/translate.sh"
check_file "Shared hook installed" "$TRANSLATE_INSTALL_DIR/on-prompt-submit.sh"

if grep -RIl '__TRANSLATE_SCRIPT__\|__TRANSLATE_HOOK__' "$TMP" >/dev/null 2>&1; then
  bad "all placeholders rendered" "no placeholders" "found one"
else
  ok "all placeholders rendered"
fi

if grep -RIl "$(printf '\r')" "$TMP" >/dev/null 2>&1; then
  bad "installed files use LF" "no CRLF" "found CRLF"
else
  ok "installed files use LF"
fi

check_contains "OpenCode command uses inline shell" '!`bash' "$OPENCODE_DIR/commands/translate.md"
# shellcheck disable=SC2016 # literal template variable
check_contains "OpenCode command uses \$ARGUMENTS" '$ARGUMENTS' "$OPENCODE_DIR/commands/translate.md"
check_absent "Codex prompt has no inline shell" '!`' "$CODEX_HOME/prompts/translate.md"
check_absent "Pi prompt has no inline shell" '!`' "$PI_CODING_AGENT_DIR/prompts/translate.md"
check_absent "Portable skill has no inline shell" '!`' "$PI_SKILLS_DIR/translate-prompt/SKILL.md"
# shellcheck disable=SC2016 # literal template variable
check_contains "Codex prompt substitutes \$ARGUMENTS" '$ARGUMENTS' "$CODEX_HOME/prompts/translate.md"
# shellcheck disable=SC2016 # literal template variable
check_contains "Pi prompt substitutes \$ARGUMENTS" '$ARGUMENTS' "$PI_CODING_AGENT_DIR/prompts/translate.md"
check_contains "Codex skill is named translate" 'name: translate' "$CODEX_HOME/skills/translate/SKILL.md"

json_ok=0
if command -v python3 >/dev/null 2>&1; then
  python3 -m json.tool "$CODEX_HOME/hooks/prompt-translate.json" >/dev/null 2>&1 && json_ok=1
elif command -v jq >/dev/null 2>&1; then
  jq empty "$CODEX_HOME/hooks/prompt-translate.json" >/dev/null 2>&1 && json_ok=1
fi
if [ "$json_ok" = 1 ]; then
  ok "Codex hook is valid JSON"
else
  bad "Codex hook is valid JSON" "parseable JSON" "invalid or no JSON tool"
fi

out="$(printf '{"prompt":"你好，世界"}' | TRANSLATE_AUTO=1 TRANSLATE_BACKEND=passthru TRANSLATE_FORCE=1 TRANSLATE_CACHE=0 bash "$TRANSLATE_INSTALL_DIR/on-prompt-submit.sh" 2>/dev/null)"
case "$out" in
  *additionalContext*) ok "hook emits additionalContext" ;;
  *) bad "hook emits additionalContext" "hookSpecificOutput.additionalContext" "$out" ;;
esac

out="$(printf '' | bash "$TRANSLATE_INSTALL_DIR/translate.sh" 2>/dev/null)"
case "$out" in
  TRANSLATE_EMPTY*) ok "shared script self-check" ;;
  *) bad "shared script self-check" "TRANSLATE_EMPTY..." "$out" ;;
esac

bash "$ROOT/scripts/install-target.sh" --target opencode --uninstall >/dev/null
if [ ! -f "$OPENCODE_DIR/commands/translate.md" ]; then
  ok "uninstall removes OpenCode command"
else
  bad "uninstall removes OpenCode command" "missing" "still present"
fi

space="$TMP/with space"
TRANSLATE_INSTALL_DIR="$space/data" OPENCODE_DIR="$space/opencode" \
  bash "$ROOT/scripts/install-target.sh" --target opencode >/dev/null
check_contains "paths with spaces stay quoted" "bash \"$space/data/translate.sh\"" "$space/opencode/commands/translate.md"
out="$(printf '' | bash "$space/data/translate.sh" 2>/dev/null)"
case "$out" in
  TRANSLATE_EMPTY*) ok "script in a path with spaces runs" ;;
  *) bad "script in a path with spaces runs" "TRANSLATE_EMPTY..." "$out" ;;
esac

# shellcheck disable=SC2016 # deliberately unsafe literal
if TRANSLATE_INSTALL_DIR='$bad' bash "$ROOT/scripts/install-target.sh" --target codex >/dev/null 2>&1; then
  bad "installer rejects shell-special paths" "non-zero exit" "zero"
else
  ok "installer rejects shell-special paths"
fi

# --- plugin packages -------------------------------------------------------
check_contains "Claude bare command uses inline shell" '!`bash' "$HOME/.claude/commands/translate.md"
check_contains "Claude bare command points at shared script" "$TRANSLATE_INSTALL_DIR/translate.sh" "$HOME/.claude/commands/translate.md"

CODEX_PLUGIN="$ROOT/plugins/codex"
check_file "Codex plugin manifest exists" "$CODEX_PLUGIN/.codex-plugin/plugin.json"
check_file "Codex plugin skill exists" "$CODEX_PLUGIN/skills/translate/SKILL.md"
check_file "Codex plugin hook exists" "$CODEX_PLUGIN/hooks/hooks.json"
check_file "Codex marketplace exists" "$ROOT/.agents/plugins/marketplace.json"

if cmp -s "$ROOT/scripts/translate.sh" "$CODEX_PLUGIN/scripts/translate.sh"; then
  ok "Codex plugin translate.sh matches root"
else
  bad "Codex plugin translate.sh matches root" "identical files" "drifted"
fi
if cmp -s "$ROOT/scripts/on-prompt-submit.sh" "$CODEX_PLUGIN/scripts/on-prompt-submit.sh"; then
  ok "Codex plugin hook script matches root"
else
  bad "Codex plugin hook script matches root" "identical files" "drifted"
fi

if grep -qF 'marketplace add /translate' "$ROOT/README.md" "$ROOT/README.zh.md"; then
  bad "docs use a resolvable marketplace source" "owner/repo or a real path" "found 'marketplace add /translate'"
else
  ok "docs use a resolvable marketplace source"
fi
check_contains "Codex marketplace lists plugin" '"name": "prompt"' "$ROOT/.agents/plugins/marketplace.json"
check_contains "Codex marketplace points at plugin dir" '"source": "./plugins/codex"' "$ROOT/.agents/plugins/marketplace.json"
check_contains "Codex plugin exposes skills dir" '"skills": "./skills/"' "$CODEX_PLUGIN/.codex-plugin/plugin.json"
check_contains "Codex hook uses PLUGIN_ROOT" '${PLUGIN_ROOT}/scripts/on-prompt-submit.sh' "$CODEX_PLUGIN/hooks/hooks.json"
check_contains "Codex hook has Windows command" '"commandWindows"' "$CODEX_PLUGIN/hooks/hooks.json"
check_absent "Codex skill has no inline shell" '!`' "$CODEX_PLUGIN/skills/translate/SKILL.md"
check_absent "Codex skill has no install placeholder" '__TRANSLATE_SCRIPT__' "$CODEX_PLUGIN/skills/translate/SKILL.md"

if grep -q 'install\.sh' "$ROOT/scripts/install-target.sh"; then
  bad "install-target no longer depends on install.sh" "no install.sh reference" "reference found"
else
  ok "install-target no longer depends on install.sh"
fi

# --- bare /translate auto-creation -----------------------------------------
sess_home="$TMP/session-home"
mkdir -p "$sess_home"
HOME="$sess_home" CLAUDE_PLUGIN_ROOT="$ROOT" bash "$ROOT/scripts/on-session-start.sh" >/dev/null 2>&1
sess_cmd="$sess_home/.claude/commands/translate.md"
check_file "SessionStart creates bare /translate" "$sess_cmd"
if [ -f "$sess_cmd" ]; then
  check_contains "bare /translate uses the stable script" "$sess_home/.local/share/prompt-translate/translate.sh" "$sess_cmd"
  check_absent "bare /translate has no unrendered placeholder" '__TRANSLATE_SCRIPT__' "$sess_cmd"
  if grep -q "$(printf '\r')" "$sess_cmd"; then
    bad "bare /translate uses LF" "no CR" "CR found"
  else
    ok "bare /translate uses LF"
  fi
fi

printf 'user command\n' > "$sess_cmd"
HOME="$sess_home" CLAUDE_PLUGIN_ROOT="$ROOT" bash "$ROOT/scripts/on-session-start.sh" >/dev/null 2>&1
if [ "$(cat "$sess_cmd")" = "user command" ]; then
  ok "SessionStart preserves an existing command"
else
  bad "SessionStart preserves an existing command" "user command" "$(cat "$sess_cmd")"
fi

if command -v python3 >/dev/null 2>&1; then
  for f in "$ROOT/.agents/plugins/marketplace.json" "$CODEX_PLUGIN/.codex-plugin/plugin.json"; do
    if python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$f" 2>/dev/null; then
      ok "valid JSON: ${f#$ROOT/}"
    else
      bad "valid JSON: ${f#$ROOT/}" "parseable JSON" "invalid"
    fi
  done
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
