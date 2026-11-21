#!/usr/bin/env bash
#
# translate.sh - translation backend for the Claude Code /translate command.
#
# Input:
#   translate.sh "text"              # translate the argument(s)
#   translate.sh < file              # translate stdin (this is what /translate uses)
#
# Options:
#   -t, --to <language>   target language (default: English)
#       --backend <name>  api | claude | ollama | passthru | none | auto
#       --no-cache        bypass the on-disk cache
#   -h, --help            show help
#
# Output contract (stdout only, exit code 0):
#   <translated text>            success
#   TRANSLATE_SKIPPED\n<text>    input is already ASCII/English (fast path)
#   TRANSLATE_EMPTY: <hint>      no input text
#   TRANSLATE_FAILED: <hint>     no backend could translate the text
# Diagnostics never go to stdout; set TRANSLATE_DEBUG=1 to see them on stderr.
#
# Environment:
#   TRANSLATE_BACKEND        api|claude|ollama|passthru|none|auto   (default: auto)
#   TRANSLATE_TO             target language                       (default: English)
#   TRANSLATE_MODEL          model for the api backend
#   TRANSLATE_TIMEOUT        seconds, default 25
#   TRANSLATE_MAX_TOKENS     default 4096
#   TRANSLATE_CACHE          1|0, default 1
#   TRANSLATE_CACHE_DIR      default ${XDG_CACHE_HOME:-~/.cache}/claude-translate
#   TRANSLATE_SKIP_ASCII     1|0, default 1 (skip pure-ASCII input)
#   TRANSLATE_FORCE          1 to translate even ASCII input (used by tests)
#   TRANSLATE_DEBUG          1 for stderr diagnostics
#
# The api backend talks to an Anthropic-compatible /v1/messages endpoint:
#   ANTHROPIC_BASE_URL       default https://api.anthropic.com
#   ANTHROPIC_AUTH_TOKEN     sent as Bearer (or x-api-key when it looks like a key)
#   ANTHROPIC_API_KEY        sent as x-api-key
#   ANTHROPIC_DEFAULT_HAIKU_MODEL / ANTHROPIC_MODEL used when TRANSLATE_MODEL is unset

set -uo pipefail

VERSION="0.1.0"

CACHE_DIR="${TRANSLATE_CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/claude-translate}"
CACHE_ENABLED="${TRANSLATE_CACHE:-1}"
SKIP_ASCII="${TRANSLATE_SKIP_ASCII:-1}"
FORCE="${TRANSLATE_FORCE:-0}"
TIMEOUT="${TRANSLATE_TIMEOUT:-25}"
MAX_TOKENS="${TRANSLATE_MAX_TOKENS:-4096}"
BACKEND="${TRANSLATE_BACKEND:-auto}"
DEBUG="${TRANSLATE_DEBUG:-0}"
TARGET="${TRANSLATE_TO:-English}"

BODY_TMP=""
cleanup() { [ -n "$BODY_TMP" ] && rm -f "$BODY_TMP"; }
trap cleanup EXIT

log() { [ "$DEBUG" = "1" ] && printf '[translate] %s\n' "$*" >&2; return 0; }

usage() {
  cat <<'EOF'
translate.sh - translate text into a target language (default: English)

Usage:
  translate.sh [options] "text to translate"
  translate.sh [options] < file

Options:
  -t, --to <language>    target language (default: English)
  -b, --backend <name>   api | claude | ollama | passthru | none | auto
      --no-cache         ignore and do not write the cache
  -h, --help             show this help

Environment: TRANSLATE_BACKEND, TRANSLATE_TO, TRANSLATE_MODEL, TRANSLATE_TIMEOUT,
             TRANSLATE_CACHE, TRANSLATE_CACHE_DIR, TRANSLATE_SKIP_ASCII,
             TRANSLATE_FORCE, TRANSLATE_DEBUG.
EOF
}

# ---------------------------------------------------------------- input ------

TEXT=""
HAVE_TEXT=0
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    -t|--to) TARGET="${2:-English}"; shift 2 ;;
    -b|--backend) BACKEND="${2:-auto}"; shift 2 ;;
    --no-cache) CACHE_ENABLED=0; shift ;;
    --) shift
        if [ $# -gt 0 ]; then TEXT="${TEXT:+$TEXT }$*"; HAVE_TEXT=1; fi
        break ;;
    *) TEXT="${TEXT:+$TEXT }$1"; HAVE_TEXT=1; shift ;;
  esac
done

if [ "$HAVE_TEXT" -eq 0 ] && [ ! -t 0 ]; then
  TEXT="$(cat)"
fi

# Drop trailing newlines so heredoc indentation does not change the input.
while [ -n "$TEXT" ] && [ "${TEXT: -1}" = $'\n' ]; do
  TEXT="${TEXT%$'\n'}"
done

if [ -z "${TEXT//[[:space:]]/}" ]; then
  printf 'TRANSLATE_EMPTY: no text provided. Usage: /translate <your prompt>\n'
  exit 0
fi

has_non_ascii() {
  [ -n "$(printf '%s' "$1" | LC_ALL=C tr -d '\000-\177')" ]
}

# -------------------------------------------------------------- backends -----

build_system_prompt() {
  cat <<EOF
You are a precise translation engine. Translate the user's text into $TARGET.

Rules:
- Output ONLY the translation. No preamble, no explanations, no surrounding quotes.
- Preserve Markdown structure, code blocks, inline code, file paths, URLs, shell
  commands, identifiers and placeholders exactly as written. Never translate code.
- Keep line breaks and ordering.
- If the text is already entirely in $TARGET, return it unchanged.
EOF
}

resolve_backend() {
  case "$BACKEND" in
    auto)
      if [ -n "${ANTHROPIC_AUTH_TOKEN:-}" ] || [ -n "${ANTHROPIC_API_KEY:-}" ]; then
        echo api
      elif command -v claude >/dev/null 2>&1; then
        echo claude
      elif command -v ollama >/dev/null 2>&1; then
        echo ollama
      else
        echo none
      fi ;;
    *) echo "$BACKEND" ;;
  esac
}

pick_model() {
  if [ -n "${TRANSLATE_MODEL:-}" ]; then
    printf '%s' "$TRANSLATE_MODEL"
  elif [ -n "${ANTHROPIC_DEFAULT_HAIKU_MODEL:-}" ]; then
    printf '%s' "$ANTHROPIC_DEFAULT_HAIKU_MODEL"
  elif [ -n "${ANTHROPIC_MODEL:-}" ]; then
    printf '%s' "$ANTHROPIC_MODEL"
  else
    printf '%s' "claude-haiku-5-5"
  fi
}

backend_api() {
  local text="$1"
  local base model payload payload_file http rc out attempt
  local -a hdr

  command -v jq >/dev/null 2>&1 || { log "jq not found"; return 1; }
  command -v curl >/dev/null 2>&1 || { log "curl not found"; return 1; }

  base="${ANTHROPIC_BASE_URL:-https://api.anthropic.com}"
  base="${base%/}"
  if [ "${base%/v1}" != "$base" ]; then base="${base%/v1}"; fi
  model="$(pick_model)"

  hdr=(-H 'content-type: application/json' -H 'anthropic-version: 2023-06-01')
  if [ -n "${ANTHROPIC_API_KEY:-}" ]; then
    hdr+=(-H "x-api-key: ${ANTHROPIC_API_KEY}")
  elif [ -n "${ANTHROPIC_AUTH_TOKEN:-}" ]; then
    case "${ANTHROPIC_AUTH_TOKEN}" in
      sk-ant-*) hdr+=(-H "x-api-key: ${ANTHROPIC_AUTH_TOKEN}") ;;
      *)        hdr+=(-H "authorization: Bearer ${ANTHROPIC_AUTH_TOKEN}") ;;
    esac
  fi

  payload="$(jq -n --arg m "$model" --arg s "$(build_system_prompt)" --arg t "$text" \
    --argjson mt "$MAX_TOKENS" \
    '{model:$m, max_tokens:$mt, temperature:0, system:$s,
      messages:[{role:"user", content:$t}]}')" || { log "failed to build payload"; return 1; }

  for attempt in 1 2; do
    payload_file="$(mktemp "${TMPDIR:-/tmp}/translate.XXXXXX")" || return 1
    BODY_TMP="$payload_file"
    http="$(curl -sS -o "$payload_file" -w '%{http_code}' --max-time "$TIMEOUT" \
      "${hdr[@]}" -d "$payload" "$base/v1/messages" 2>/dev/null)"
    rc=$?
    if [ "$rc" -eq 0 ] && [ "${http:0:1}" = "2" ]; then
      out="$(jq -r 'if type=="object" and (.content|type=="array")
                     then ([.content[]? | select(.type=="text") | .text] | join(""))
                     else "" end' "$payload_file" 2>/dev/null)"
      rm -f "$payload_file"; BODY_TMP=""
      if [ -n "${out//[[:space:]]/}" ]; then
        printf '%s' "$out"
        return 0
      fi
      log "attempt $attempt: empty translation text"
    else
      log "attempt $attempt: curl rc=$rc http=$http body=$(head -c 300 "$payload_file" 2>/dev/null)"
      log "endpoint: $base/v1/messages model: $model"
      rm -f "$payload_file"; BODY_TMP=""
    fi
    [ "$attempt" -eq 1 ] && sleep 1
  done
  return 1
}

backend_claude() {
  local text="$1" out
  command -v claude >/dev/null 2>&1 || return 1
  if command -v timeout >/dev/null 2>&1; then
    out="$(timeout "$TIMEOUT" claude -p "$text" \
      --append-system-prompt "$(build_system_prompt)" 2>/dev/null)" || return 1
  else
    out="$(claude -p "$text" --append-system-prompt "$(build_system_prompt)" 2>/dev/null)" || return 1
  fi
  [ -n "${out//[[:space:]]/}" ] || return 1
  printf '%s' "$out"
}

backend_ollama() {
  local text="$1" url model payload out
  command -v jq >/dev/null 2>&1 || return 1
  command -v curl >/dev/null 2>&1 || return 1
  url="${TRANSLATE_OLLAMA_URL:-http://127.0.0.1:11434}"
  model="${TRANSLATE_OLLAMA_MODEL:-qwen2.5:7b}"
  payload="$(jq -n --arg m "$model" --arg p "$(build_system_prompt)"$'\n\n'"$text" \
    '{model:$m, prompt:$p, stream:false, options:{temperature:0}}')" || return 1
  out="$(curl -sS --max-time "$TIMEOUT" "$url/api/generate" \
    -H 'content-type: application/json' -d "$payload" 2>/dev/null \
    | jq -r '.response // empty' 2>/dev/null)" || return 1
  [ -n "${out//[[:space:]]/}" ] || return 1
  printf '%s' "$out"
}

# ---------------------------------------------------------------- main -------

# Fast path: pure-ASCII input is assumed to be English already.
if [ "$FORCE" != "1" ] && [ "$SKIP_ASCII" = "1" ] && ! has_non_ascii "$TEXT"; then
  printf 'TRANSLATE_SKIPPED\n%s\n' "$TEXT"
  exit 0
fi

CACHE_FILE=""
if [ "$CACHE_ENABLED" != "0" ] && command -v sha256sum >/dev/null 2>&1; then
  KEY="$(printf '%s\x1f%s' "$TARGET" "$TEXT" | sha256sum | awk '{print $1}')"
  CACHE_FILE="$CACHE_DIR/$KEY.txt"
  if [ -s "$CACHE_FILE" ]; then
    log "cache hit: $CACHE_FILE"
    cat "$CACHE_FILE"
    exit 0
  fi
fi

CHOSEN="$(resolve_backend)"
log "backend: $CHOSEN target: $TARGET timeout: ${TIMEOUT}s"

case "$CHOSEN" in
  api)      OUT="$(backend_api "$TEXT")" ;;
  claude)   OUT="$(backend_claude "$TEXT")" ;;
  ollama)   OUT="$(backend_ollama "$TEXT")" ;;
  passthru) OUT="$TEXT" ;;
  none|off) OUT="" ;;
  *)
    log "unknown backend: $CHOSEN"
    OUT="" ;;
esac

if [ -z "${OUT//[[:space:]]/}" ]; then
  case "$CHOSEN" in
    none|off)
      printf 'TRANSLATE_FAILED: no translation backend available. Configure ANTHROPIC_BASE_URL/ANTHROPIC_AUTH_TOKEN, install the claude CLI, or set TRANSLATE_BACKEND.\n' ;;
    *)
      printf 'TRANSLATE_FAILED: backend "%s" did not return a translation (see TRANSLATE_DEBUG=1 for details).\n' "$CHOSEN" ;;
  esac
  exit 0
fi

if [ -n "$CACHE_FILE" ]; then
  mkdir -p "$CACHE_DIR" 2>/dev/null && printf '%s\n' "$OUT" > "$CACHE_FILE" 2>/dev/null || true
fi

printf '%s\n' "$OUT"
