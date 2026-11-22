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
#       --backend <name>  api | claude | passthru | none | auto
#       --no-cache        bypass the on-disk cache
#       --meta            emit TRANSLATE_META + <<<TRANSLATION fences (v0.2)
#       --detect          print "lang=<code> name=<name> need=<0|1>" and exit
#       --stats           print a summary of the statistics file and exit
#   -h, --help            show help
#       --version         print the script version
#
# Output contract (stdout only, exit code 0):
#   <translated text>            success (v0.1)
#   TRANSLATE_META ...\n<<<TRANSLATION ... TRANSLATION>>>   success with --meta
#   TRANSLATE_SKIPPED\n<text>    input is already ASCII/English (fast path)
#   TRANSLATE_EMPTY: <hint>      no input text
#   TRANSLATE_FAILED: <hint>     no backend could translate the text; the input
#                                follows in a <<<ORIGINAL ... ORIGINAL>>> block
# Diagnostics never go to stdout; set TRANSLATE_DEBUG=1 to see them on stderr.
#
# Environment:
#   TRANSLATE_BACKEND        api|claude|passthru|none|auto            (default: auto)
#   TRANSLATE_TO             target language                       (default: English)
#   TRANSLATE_MODEL          model for the api backend (default: claude-haiku-4-5)
#   TRANSLATE_TIMEOUT        seconds, default 25
#   TRANSLATE_MAX_TOKENS     default 4096
#   TRANSLATE_MAX_BYTES      input size before chunking, default 131072 (0 = off)
#   TRANSLATE_CACHE          1|0, default 1
#   TRANSLATE_CACHE_DIR      default ${XDG_CACHE_HOME:-~/.cache}/claude-translate
#   TRANSLATE_CACHE_TTL      cache age in seconds, default 604800 (7 days)
#   TRANSLATE_SKIP_ASCII     1|0, default 1 (skip Latin-only input)
#   TRANSLATE_LATIN          auto|always|never, default auto (Latin-script text)
#   TRANSLATE_CONFIG         config file, default ${XDG_CONFIG_HOME:-~/.config}/claude-translate/config
#   TRANSLATE_STATS          1 to record latency/token/cache stats, default 0
#   TRANSLATE_STATS_FILE     default ${TRANSLATE_CACHE_DIR}/stats.tsv
#   TRANSLATE_FORCE          1 to translate even ASCII input (used by tests)
#   TRANSLATE_DEBUG          1 for stderr diagnostics
#
# Config file: KEY=VALUE lines. Precedence: command line > environment >
# config file > defaults.
#
# The api backend talks to an Anthropic-compatible /v1/messages endpoint:
#   ANTHROPIC_BASE_URL       default https://api.anthropic.com
#   ANTHROPIC_AUTH_TOKEN     sent as Bearer (or x-api-key when it looks like a key)
#   ANTHROPIC_API_KEY        sent as x-api-key
#   ANTHROPIC_DEFAULT_HAIKU_MODEL used when TRANSLATE_MODEL is unset

set -uo pipefail

VERSION="1.0.0"
PROTOCOL_VERSION="2"

# ---------------------------------------------------------------- config -----

CONFIG_FILE="${TRANSLATE_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/claude-translate/config}"
if [ -r "$CONFIG_FILE" ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"
    value="${line#*=}"
    case "$key" in
      TRANSLATE_[A-Z0-9_]*)
        # Environment wins over the config file; only fill in unset values.
        if [ -z "${!key:-}" ]; then export "${key}=${value}"; fi
        ;;
    esac
  done < "$CONFIG_FILE"
fi

CACHE_DIR="${TRANSLATE_CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/claude-translate}"
CACHE_ENABLED="${TRANSLATE_CACHE:-1}"
CACHE_TTL="${TRANSLATE_CACHE_TTL:-604800}"
SKIP_ASCII="${TRANSLATE_SKIP_ASCII:-1}"
LATIN_MODE="${TRANSLATE_LATIN:-auto}"
FORCE="${TRANSLATE_FORCE:-0}"
TIMEOUT="${TRANSLATE_TIMEOUT:-25}"
MAX_TOKENS="${TRANSLATE_MAX_TOKENS:-4096}"
MAX_BYTES="${TRANSLATE_MAX_BYTES:-131072}"
BACKEND="${TRANSLATE_BACKEND:-auto}"
DEBUG="${TRANSLATE_DEBUG:-0}"
TARGET="${TRANSLATE_TO:-English}"
STATS_ENABLED="${TRANSLATE_STATS:-0}"
STATS_FILE="${TRANSLATE_STATS_FILE:-$CACHE_DIR/stats.tsv}"
USAGE_FILE=""
START_MS=0

case "$CACHE_TTL" in ''|*[!0-9]*) CACHE_TTL=604800 ;; esac
case "$MAX_BYTES" in ''|*[!0-9]*) MAX_BYTES=131072 ;; esac

BODY_TMP=""
cleanup() {
  [ -n "$BODY_TMP" ] && rm -f "$BODY_TMP"
  [ -n "$USAGE_FILE" ] && rm -f "$USAGE_FILE"
}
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
  -b, --backend <name>   api | claude | passthru | none | auto
      --no-cache         ignore and do not write the cache
      --meta             emit TRANSLATE_META and <<<TRANSLATION fences
      --detect           print the detected language and exit
      --stats            print a summary of recorded statistics
  -h, --help             show this help
      --version          print the script version

Environment: TRANSLATE_BACKEND, TRANSLATE_TO, TRANSLATE_MODEL, TRANSLATE_TIMEOUT,
             TRANSLATE_MAX_TOKENS, TRANSLATE_MAX_BYTES, TRANSLATE_CACHE,
             TRANSLATE_CACHE_DIR, TRANSLATE_CACHE_TTL, TRANSLATE_SKIP_ASCII,
             TRANSLATE_LATIN, TRANSLATE_CONFIG, TRANSLATE_STATS,
             TRANSLATE_STATS_FILE, TRANSLATE_FORCE, TRANSLATE_DEBUG.
EOF
}

fail() { printf 'TRANSLATE_FAILED: %s\n' "$*"; exit 0; }

# ------------------------------------------------------------- statistics ----

now_ms() {
  if command -v perl >/dev/null 2>&1; then
    perl -MTime::HiRes=time -e 'printf "%.0f\n", time * 1000'
  else
    printf '%s000' "$(date +%s)"
  fi
}

stats_field() { printf '%s' "$1" | tr '\t\r\n' '   '; }

# Append one TSV record. Prompt text is never written (design §6.2).
record_stats() {
  local result="$1" ms in_tok=0 out_tok=0 dir
  [ "$STATS_ENABLED" = "1" ] || return 0
  ms=$(( $(now_ms) - START_MS ))
  if [ -n "$USAGE_FILE" ] && [ -s "$USAGE_FILE" ]; then
    read -r in_tok out_tok <<< "$(awk -F'\t' '{i+=$1; o+=$2} END {printf "%d %d\n", i+0, o+0}' "$USAGE_FILE")"
  fi
  dir="$(dirname "$STATS_FILE")"
  mkdir -p "$dir" 2>/dev/null || return 0
  chmod 700 "$dir" 2>/dev/null || true
  if [ ! -e "$STATS_FILE" ]; then
    ( umask 077
      printf '# ts\tresult\tbackend\tmodel\tlang\ttarget\tbytes\tcached\tms\tin_tokens\tout_tokens\n' > "$STATS_FILE" ) 2>/dev/null || true
  fi
  ( umask 077
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
      "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$result" \
      "$(stats_field "${CHOSEN:-unknown}")" "$(stats_field "${MODEL:-}")" \
      "$(stats_field "${DETECTED_LANG:-unknown}")" "$(stats_field "${TARGET:-}")" \
      "${TEXT_BYTES:-0}" "${CACHED:-0}" "$ms" "$in_tok" "$out_tok" >> "$STATS_FILE" ) 2>/dev/null || true
  chmod 600 "$STATS_FILE" 2>/dev/null || true
}

print_stats() {
  if [ ! -s "$STATS_FILE" ]; then
    printf 'no stats recorded. Set TRANSLATE_STATS=1 to collect.\n'
    return 0
  fi
  printf 'stats: %s\n' "$STATS_FILE"
  awk -F'\t' '
    /^#/ { next }
    NF >= 11 {
      n++; res[$2]++; bk[$3]++;
      if ($8 == 1) cached++;
      ms += $9; if ($9 > max) max = $9;
      it += $10; ot += $11
    }
    END {
      if (n == 0) { print "no entries"; exit }
      printf "requests: %d  ok: %d  failed: %d  cached: %d", n, res["ok"] + 0, res["failed"] + 0, cached + 0
      printf " (%.1f%%)\n", 100.0 * cached / n
      printf "latency_ms: avg %d  max %d\n", ms / n, max
      printf "tokens: input %d  output %d\n", it, ot
      printf "backends:"
      for (b in bk) printf " %s=%d", b, bk[b]
      printf "\n"
    }
  ' "$STATS_FILE"
}

# ---------------------------------------------------------------- input ------

TEXT=""
HAVE_TEXT=0
META=0
DETECT_ONLY=0
STATS_ONLY=0
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --version) printf 'translate.sh %s\n' "$VERSION"; exit 0 ;;
    -t|--to)
      [ $# -ge 2 ] || fail 'option --to requires an argument'
      TARGET="$2"; shift 2 ;;
    -b|--backend)
      [ $# -ge 2 ] || fail 'option --backend requires an argument'
      BACKEND="$2"; shift 2 ;;
    --no-cache) CACHE_ENABLED=0; shift ;;
    --meta) META=1; shift ;;
    --detect) DETECT_ONLY=1; shift ;;
    --stats) STATS_ONLY=1; shift ;;
    --) shift
        if [ $# -gt 0 ]; then TEXT="${TEXT:+$TEXT }$*"; HAVE_TEXT=1; fi
        break ;;
    -*) fail "unknown option: $1 (put -- before text that starts with -)" ;;
    *) TEXT="${TEXT:+$TEXT }$1"; HAVE_TEXT=1; shift ;;
  esac
done

if [ "$STATS_ONLY" = "1" ]; then
  print_stats
  exit 0
fi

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

# -------------------------------------------------------------- integrity ----

# Control characters other than tab/newline signal a corrupted heredoc (§6.1).
if printf '%s' "$TEXT" | LC_ALL=C tr -d '\011\012' | LC_ALL=C grep -q '[[:cntrl:]]'; then
  fail 'input contains control characters; refusing to translate'
fi

# A heredoc delimiter marker in the input suggests the heredoc was truncated.
if printf '%s\n' "$TEXT" | LC_ALL=C grep -Eq '^__CLAUDE_TRANSLATE_EOF_[0-9a-fA-F]+__$'; then
  fail 'input contains a heredoc delimiter marker; refusing to translate'
fi

# ----------------------------------------------------------------- helpers ---

text_bytes() { printf '%s' "$1" | wc -c | tr -d '[:space:]'; }

has_non_ascii() {
  [ -n "$(printf '%s' "$1" | LC_ALL=C tr -d '\000-\177')" ]
}

# Detect the dominant script of the natural-language parts (design §4.2).
# Code, inline code, URLs, paths and CLI flags are stripped first so that
# technical noise cannot dominate the statistics. Output: "<need> <lang> <name>".
detect_language() {
  local text="$1" out=""
  if command -v perl >/dev/null 2>&1; then
    out="$(printf '%s' "$text" | perl -CSD -e '
      use strict;
      use warnings;
      local $/;
      my $t = <STDIN>;
      $t = q{} unless defined $t;
      $t =~ s/```.*?```//gs;
      $t =~ s/`[^`\n]*`//g;
      $t =~ s#\b(?:https?|ftp)://[^\s<>"\x27]+##gi;
      $t =~ s#[A-Za-z]:\\[^\s]+# #g;
      $t =~ s#(?:^|[\s(])(?:~|\.{1,2})?/[A-Za-z0-9._/-]*# #g;
      $t =~ s#(?<![\p{L}\p{N}])[A-Za-z0-9._-]+(?:/[A-Za-z0-9._-]+)+# #g;
      $t =~ s#(?:^|\s)--?[A-Za-z][A-Za-z0-9-]*# #g;
      my @tags = (["zh","Chinese"],["ja","Japanese"],["ko","Korean"],
                  ["ru","Russian"],["ar","Arabic"],["he","Hebrew"],
                  ["hi","Hindi"],["th","Thai"],["el","Greek"]);
      my @re = (qr/\p{Han}/, qr/\p{Hiragana}|\p{Katakana}/, qr/\p{Hangul}/,
                qr/\p{Cyrillic}/, qr/\p{Arabic}/, qr/\p{Hebrew}/,
                qr/\p{Devanagari}/, qr/\p{Thai}/, qr/\p{Greek}/);
      my @cnt;
      for my $i (0..$#re) { $cnt[$i] = () = $t =~ /$re[$i]/g; }
      my $latin = () = $t =~ /\p{Latin}/g;
      my $letters = () = $t =~ /\p{L}/g;
      my $nonlatin = $letters - $latin;
      my ($need, $lang, $name) = (0, "en", "English");
      if ($letters == 0) {
        ($lang, $name) = ("unknown", "Unknown");
      } elsif ($nonlatin > 0 && $nonlatin / $letters >= 0.10) {
        $need = 1;
        if ($cnt[1] > 0) { ($lang, $name) = @{$tags[1]}; }
        elsif ($cnt[2] > 0) { ($lang, $name) = @{$tags[2]}; }
        else {
          my $best = 0;
          for my $i (0..$#cnt) { $best = $i if $cnt[$i] > $cnt[$best]; }
          ($lang, $name) = @{$tags[$best]} if $cnt[$best] > 0;
        }
      }
      print "$need $lang $name\n";
    ' 2>/dev/null)"
    if [ -n "$out" ]; then
      printf '%s\n' "$out"
      return 0
    fi
  fi
  # No script analysis available: fall back to the coarse non-ASCII check.
  if has_non_ascii "$text"; then
    printf '1 unknown Unknown\n'
  else
    printf '0 en English\n'
  fi
}

# Fenced code blocks (fence lines plus contents) must survive translation (§4.3.5).
code_blocks() {
  printf '%s\n' "$1" | awk '
    /^[[:space:]]*```/ { infence = !infence; print; next }
    infence { print }
  '
}

quality_ok() {
  [ "$(code_blocks "$1")" = "$(code_blocks "$2")" ]
}

residue_ok() {
  local src_lang="$1" translated="$2" need lang
  read -r need lang _ <<< "$(detect_language "$translated")"
  if [ "$need" = "1" ] && [ "$lang" = "$src_lang" ]; then return 1; fi
  return 0
}

file_mtime() {
  stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || printf '0'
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
      else
        echo none
      fi ;;
    *) echo "$BACKEND" ;;
  esac
}

# Claude Code appends "[1M]" to request its 1M-context beta. Upstream APIs do
# not know that suffix, so strip it before sending the model id.
normalize_model() {
  local model="$1"
  case "$model" in
    *'[1M]') model="${model%'[1M]'}" ;;
    *'[1m]') model="${model%'[1m]'}" ;;
  esac
  printf '%s' "$model"
}

pick_model() {
  if [ -n "${TRANSLATE_MODEL:-}" ]; then
    normalize_model "$TRANSLATE_MODEL"
  elif [ -n "${ANTHROPIC_DEFAULT_HAIKU_MODEL:-}" ]; then
    normalize_model "$ANTHROPIC_DEFAULT_HAIKU_MODEL"
  else
    printf '%s' "claude-haiku-4-5"
  fi
}

json_engine() {
  if command -v jq >/dev/null 2>&1 && jq -n '{}' >/dev/null 2>&1; then
    echo jq
  elif command -v python3 >/dev/null 2>&1; then
    echo python3
  else
    echo none
  fi
}

build_payload() {
  local engine="$1" model="$2" text="$3" system
  system="$(build_system_prompt)"
  if [ "$engine" = "jq" ]; then
    jq -n --arg m "$model" --arg s "$system" --arg t "$text" \
      --argjson mt "$MAX_TOKENS" \
      '{model:$m, max_tokens:$mt, system:$s,
        messages:[{role:"user", content:$t}]}'
  else
    printf '%s' "$text" | MODEL="$model" SYSTEM="$system" MAX_TOKENS="$MAX_TOKENS" \
      python3 -c '
import json, os, sys
text = sys.stdin.read()
print(json.dumps({
    "model": os.environ["MODEL"],
    "max_tokens": int(os.environ["MAX_TOKENS"]),
    "system": os.environ["SYSTEM"],
    "messages": [{"role": "user", "content": text}],
}))
'
  fi
}

parse_response() {
  local engine="$1" file="$2"
  if [ "$engine" = "jq" ]; then
    jq -r 'if type=="object" and (.content|type=="array")
           then ([.content[]? | select(.type=="text") | .text] | join(""))
           else "" end' "$file" 2>/dev/null
  else
    python3 -c '
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        data = json.load(fh)
except Exception:
    sys.exit(1)
if not isinstance(data, dict) or not isinstance(data.get("content"), list):
    sys.exit(1)
print("".join(part.get("text", "") for part in data["content"]
              if isinstance(part, dict) and part.get("type") == "text"), end="")
' "$file" 2>/dev/null
  fi
}

backend_api() {
  local text="$1"
  local base model payload payload_file http rc out attempt engine
  local -a hdr

  command -v curl >/dev/null 2>&1 || { log "curl not found"; return 1; }
  engine="$(json_engine)"
  [ "$engine" != "none" ] || { log "jq and python3 are both unavailable"; return 1; }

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

  payload="$(build_payload "$engine" "$model" "$text")" || { log "failed to build payload"; return 1; }

  for attempt in 1 2; do
    payload_file="$(mktemp "${TMPDIR:-/tmp}/translate.XXXXXX")" || return 1
    BODY_TMP="$payload_file"
    http="$(curl -sS -o "$payload_file" -w '%{http_code}' --max-time "$TIMEOUT" \
      "${hdr[@]}" -d "$payload" "$base/v1/messages" 2>/dev/null)"
    rc=$?
    if [ "$rc" -eq 0 ] && [ "${http:0:1}" = "2" ]; then
      out="$(parse_response "$engine" "$payload_file")"
      if [ -n "${out//[[:space:]]/}" ] && [ -n "${TRANSLATE_USAGE_FILE:-}" ]; then
        if [ "$engine" = "jq" ]; then
          jq -r '[(.usage.input_tokens // 0), (.usage.output_tokens // 0)] | @tsv' \
            "$payload_file" >> "$TRANSLATE_USAGE_FILE" 2>/dev/null || true
        else
          python3 -c '
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        usage = (json.load(fh) or {}).get("usage") or {}
    print(int(usage.get("input_tokens") or 0), int(usage.get("output_tokens") or 0), sep="\t")
except Exception:
    pass
' "$payload_file" >> "$TRANSLATE_USAGE_FILE" 2>/dev/null || true
        fi
      fi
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
  # --tools "" keeps the nested session from touching the user's project.
  if command -v timeout >/dev/null 2>&1; then
    out="$(timeout "$TIMEOUT" claude -p "$text" --tools "" \
      --append-system-prompt "$(build_system_prompt)" 2>/dev/null)" || return 1
  else
    out="$(claude -p "$text" --tools "" \
      --append-system-prompt "$(build_system_prompt)" 2>/dev/null)" || return 1
  fi
  [ -n "${out//[[:space:]]/}" ] || return 1
  printf '%s' "$out"
}

run_backend() {
  case "$1" in
    api)      backend_api "$2" ;;
    claude)   backend_claude "$2" ;;
    passthru) printf '%s' "$2" ;;
    *)        return 1 ;;
  esac
}

# Translate input larger than MAX_BYTES by packing whole paragraphs into chunks
# (§4.3.7). A single paragraph over the limit fails rather than being truncated.
translate_chunked() {
  local text="$1" backend="$2" pending="" pending_bytes=0
  local para para_bytes chunk_out out_all=""
  local -a chunks=()

  while IFS= read -r -d '' para; do
    para_bytes="$(text_bytes "$para")"
    if [ "$para_bytes" -gt "$MAX_BYTES" ]; then
      log "paragraph of $para_bytes bytes exceeds TRANSLATE_MAX_BYTES=$MAX_BYTES"
      return 1
    fi
    if [ "$pending_bytes" -eq 0 ]; then
      pending="$para"; pending_bytes="$para_bytes"
    elif [ $((pending_bytes + 2 + para_bytes)) -le "$MAX_BYTES" ]; then
      pending="$pending"$'\n\n'"$para"
      pending_bytes=$((pending_bytes + 2 + para_bytes))
    else
      chunks+=("$pending")
      pending="$para"; pending_bytes="$para_bytes"
    fi
  done < <(printf '%s\n' "$text" | LC_ALL=C awk 'BEGIN { RS=""; ORS="\0" } { print }')
  [ "$pending_bytes" -gt 0 ] && chunks+=("$pending")

  for para in "${chunks[@]}"; do
    chunk_out="$(run_backend "$backend" "$para")" || return 1
    [ -n "${chunk_out//[[:space:]]/}" ] || return 1
    out_all="${out_all:+$out_all$'\n\n'}$chunk_out"
  done
  printf '%s' "$out_all"
}

# ------------------------------------------------------------------ main -----

# Language detection runs before the skip/cache decisions; it is local and
# deterministic (no network) and only decides whether translation is needed.
read -r DETECT_NEED DETECTED_LANG DETECTED_NAME <<< "$(detect_language "$TEXT")"
DETECT_NEED="${DETECT_NEED:-0}"
DETECTED_LANG="${DETECTED_LANG:-unknown}"
DETECTED_NAME="${DETECTED_NAME:-Unknown}"

# TRANSLATE_LATIN only affects Latin-only input (detector says "en").
if [ "$DETECTED_LANG" = "en" ] && [ "$DETECT_NEED" = "0" ] && [ "$LATIN_MODE" = "always" ]; then
  DETECT_NEED=1
fi

if [ "$DETECT_ONLY" = "1" ]; then
  printf 'lang=%s name=%s need=%s\n' "$DETECTED_LANG" "$DETECTED_NAME" "$DETECT_NEED"
  exit 0
fi

DO_SKIP=0
if [ "$DETECT_NEED" != "1" ]; then
  if [ "$DETECTED_LANG" = "unknown" ]; then
    DO_SKIP=1
  elif [ "$LATIN_MODE" = "never" ]; then
    DO_SKIP=1
  elif [ "$LATIN_MODE" != "always" ] && [ "$SKIP_ASCII" = "1" ]; then
    DO_SKIP=1
  fi
fi

if [ "$FORCE" != "1" ] && [ "$DO_SKIP" = "1" ]; then
  printf 'TRANSLATE_SKIPPED\n%s\n' "$TEXT"
  exit 0
fi

START_MS="$(now_ms)"
if [ "$STATS_ENABLED" = "1" ]; then
  USAGE_FILE="$(mktemp "${TMPDIR:-/tmp}/translate-usage.XXXXXX" 2>/dev/null || true)"
  if [ -n "$USAGE_FILE" ]; then export TRANSLATE_USAGE_FILE="$USAGE_FILE"; fi
fi

TEXT_BYTES="$(text_bytes "$TEXT")"
CHOSEN="$(resolve_backend)"
MODEL=""
if [ "$CHOSEN" = "api" ]; then MODEL="$(pick_model)"; fi

CACHE_FILE=""
CACHED=0
OUT=""
FAIL_REASON=""

if [ "$MAX_BYTES" -gt 0 ] && [ "$TEXT_BYTES" -gt "$MAX_BYTES" ]; then
  log "input is $TEXT_BYTES bytes (> $MAX_BYTES); translating in chunks"
  OUT="$(translate_chunked "$TEXT" "$CHOSEN")" || OUT=""
  if [ -z "${OUT//[[:space:]]/}" ]; then
    FAIL_REASON="input of $TEXT_BYTES bytes could not be split into translatable chunks"
  fi
else
  if [ "$CACHE_ENABLED" != "0" ] && command -v sha256sum >/dev/null 2>&1; then
    KEY="$(printf '%s\x1f%s\x1f%s\x1f%s\x1f%s' \
      "$PROTOCOL_VERSION" "$CHOSEN" "$MODEL" "$TARGET" "$TEXT" | sha256sum | awk '{print $1}')"
    CACHE_FILE="$CACHE_DIR/$KEY.txt"
    NOW="$(date +%s)"
    MTIME="$(file_mtime "$CACHE_FILE")"
    if [ -s "$CACHE_FILE" ] && [ "$MTIME" -gt 0 ] &&
       { [ "$CACHE_TTL" -le 0 ] || [ $((NOW - MTIME)) -le "$CACHE_TTL" ]; }; then
      log "cache hit: $CACHE_FILE"
      CACHED=1
      OUT="$(cat "$CACHE_FILE")"
      CHOSEN="$(cat "$CACHE_FILE.engine" 2>/dev/null || true)"
      CHOSEN="${CHOSEN:-$CHOSEN}"
    else
      [ -e "$CACHE_FILE" ] && { log "cache expired: $CACHE_FILE"; rm -f "$CACHE_FILE" "$CACHE_FILE.engine"; }
    fi
  fi

  if [ "$CACHED" -eq 0 ]; then
    log "backend: $CHOSEN model: ${MODEL:-n/a} target: $TARGET timeout: ${TIMEOUT}s"
    OUT="$(run_backend "$CHOSEN" "$TEXT")" || OUT=""
  fi
fi

# Quality guards (§4.3.5). passthru mirrors the source by design, so it is exempt.
if [ -n "${OUT//[[:space:]]/}" ] && { [ "$CHOSEN" = "api" ] || [ "$CHOSEN" = "claude" ]; }; then
  if ! quality_ok "$TEXT" "$OUT"; then
    log "quality guard: code blocks changed"
    OUT=""
    FAIL_REASON="translation did not preserve the code blocks verbatim"
  elif [ "$DETECT_NEED" = "1" ] && ! residue_ok "$DETECTED_LANG" "$OUT"; then
    log "quality guard: source language still present"
    OUT=""
    FAIL_REASON="translation still contains a large amount of the source language"
  fi
fi

# Translation failed: echo the original so the caller can retry (design §4.4.2).
if [ -z "${OUT//[[:space:]]/}" ]; then
  record_stats failed
  if [ -n "$FAIL_REASON" ]; then
    printf 'TRANSLATE_FAILED: %s.\n' "$FAIL_REASON"
  else
    case "$CHOSEN" in
      none|off)
        printf 'TRANSLATE_FAILED: no translation backend available. Configure ANTHROPIC_BASE_URL/ANTHROPIC_AUTH_TOKEN, install the claude CLI, or set TRANSLATE_BACKEND.\n' ;;
      *)
        printf 'TRANSLATE_FAILED: backend "%s" did not return a usable translation (see TRANSLATE_DEBUG=1 for details).\n' "$CHOSEN" ;;
    esac
  fi
  printf '<<<ORIGINAL\n%s\nORIGINAL>>>\n' "$TEXT"
  exit 0
fi

record_stats ok

if [ -n "$CACHE_FILE" ] && [ "$CACHED" -eq 0 ]; then
  if mkdir -p "$CACHE_DIR" 2>/dev/null; then
    chmod 700 "$CACHE_DIR" 2>/dev/null || true
    ( umask 077
      printf '%s\n' "$OUT" > "$CACHE_FILE" &&
      printf '%s\n' "$CHOSEN" > "$CACHE_FILE.engine" ) 2>/dev/null || true
  fi
fi

if [ "$META" = "1" ]; then
  printf 'TRANSLATE_META lang=%s name=%s target=%s engine=%s cached=%s\n' \
    "$DETECTED_LANG" "$DETECTED_NAME" "$TARGET" "$CHOSEN" "$CACHED"
  printf '<<<TRANSLATION\n%s\nTRANSLATION>>>\n' "$OUT"
else
  printf '%s\n' "$OUT"
fi