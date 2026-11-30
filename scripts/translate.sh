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
#       --backend <name>  api | claude | google | azure | amazon | passthru | none | auto
#       --no-cache        bypass the on-disk cache
#       --meta            emit TRANSLATE_META + <<<TRANSLATION fences (v0.2)
#       --detect          print "lang=<code> name=<name> need=<0|1>" and exit
#       --stats           print a summary of the statistics file and exit
#       --status          show provider configuration and connectivity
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
#   TRANSLATE_BACKEND        api|claude|google|azure|amazon|passthru|none|auto (default: auto)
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
#   TRANSLATE_STATUS_TIMEOUT seconds per status connectivity probe, default 5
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
#
# The google backend talks to Google Cloud Translation v2:
#   TRANSLATE_GOOGLE_API_KEY   API key (alias: GOOGLE_TRANSLATE_API_KEY)
#   TRANSLATE_GOOGLE_ENDPOINT  default https://translation.googleapis.com
#
# The azure backend talks to Microsoft Azure Translator v3:
#   TRANSLATE_AZURE_KEY        subscription key (aliases: AZURE_TRANSLATOR_KEY)
#   TRANSLATE_AZURE_REGION     subscription region (aliases: AZURE_TRANSLATOR_REGION)
#   TRANSLATE_AZURE_ENDPOINT   default https://api.cognitive.microsofttranslator.com
#
# The amazon backend talks to Amazon Translate (SigV4-signed):
#   AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY, optional AWS_SESSION_TOKEN
#   TRANSLATE_AMAZON_REGION    default AWS_REGION/AWS_DEFAULT_REGION/us-east-1
#   TRANSLATE_AMAZON_ENDPOINT  default https://translate.<region>.amazonaws.com
#   TRANSLATE_AMAZON_AUTO=1    let TRANSLATE_BACKEND=auto select amazon (off by
#                              default: generic AWS credentials are common)

set -uo pipefail

VERSION="1.1.0"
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
  -b, --backend <name>   api | claude | google | azure | amazon | passthru | none | auto
      --no-cache         ignore and do not write the cache
      --meta             emit TRANSLATE_META and <<<TRANSLATION fences
      --detect           print the detected language and exit
      --stats            print a summary of recorded statistics
      --status           show provider configuration and connectivity
  -h, --help             show this help
      --version          print the script version

Environment: TRANSLATE_BACKEND, TRANSLATE_TO, TRANSLATE_MODEL, TRANSLATE_TIMEOUT,
             TRANSLATE_MAX_TOKENS, TRANSLATE_MAX_BYTES, TRANSLATE_CACHE,
             TRANSLATE_CACHE_DIR, TRANSLATE_CACHE_TTL, TRANSLATE_SKIP_ASCII,
             TRANSLATE_LATIN, TRANSLATE_CONFIG, TRANSLATE_STATS,
             TRANSLATE_STATS_FILE, TRANSLATE_STATUS_TIMEOUT, TRANSLATE_FORCE,
             TRANSLATE_DEBUG,
             TRANSLATE_GOOGLE_API_KEY, TRANSLATE_AZURE_KEY, TRANSLATE_AZURE_REGION,
             TRANSLATE_AMAZON_REGION, AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY.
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
STATUS_ONLY=0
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
    --status) STATUS_ONLY=1; shift ;;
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

if [ "$STATUS_ONLY" = "1" ]; then
  : # printed from main after all helper functions are defined
elif [ -z "${TEXT//[[:space:]]/}" ]; then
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

google_key() {
  printf '%s' "${TRANSLATE_GOOGLE_API_KEY:-${GOOGLE_TRANSLATE_API_KEY:-}}"
}

azure_key() {
  printf '%s' "${TRANSLATE_AZURE_KEY:-${AZURE_TRANSLATOR_KEY:-}}"
}

azure_region() {
  printf '%s' "${TRANSLATE_AZURE_REGION:-${AZURE_TRANSLATOR_REGION:-}}"
}

amazon_credentials_present() {
  [ -n "${AWS_ACCESS_KEY_ID:-}" ] && [ -n "${AWS_SECRET_ACCESS_KEY:-}" ]
}

# Accept common aliases and return the canonical backend name.
normalize_backend() {
  case "$1" in
    google|gcp|google-cloud|google-translate) echo google ;;
    azure|msft|microsoft|azure-translator)    echo azure ;;
    amazon|aws|amazon-translate)              echo amazon ;;
    *)                                        printf '%s' "$1" ;;
  esac
}

resolve_backend() {
  case "$(normalize_backend "$BACKEND")" in
    auto)
      if [ -n "${ANTHROPIC_AUTH_TOKEN:-}" ] || [ -n "${ANTHROPIC_API_KEY:-}" ]; then
        echo api
      elif [ -n "$(google_key)" ]; then
        echo google
      elif [ -n "$(azure_key)" ]; then
        echo azure
      elif [ "${TRANSLATE_AMAZON_AUTO:-0}" = "1" ] && amazon_credentials_present; then
        echo amazon
      elif command -v claude >/dev/null 2>&1; then
        echo claude
      else
        echo none
      fi ;;
    *) normalize_backend "$BACKEND" ;;
  esac
}

# Map a language name or code to a provider-neutral code (design §4.3.8).
base_lang_code() {
  local t
  t="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
  case "$t" in
    english|en) echo en ;;
    chinese|simplified-chinese|chinese-simplified|zh|zh-cn|zh-hans|zh_cn|中文|简体中文|简体|汉语) echo zh ;;
    traditional-chinese|chinese-traditional|zh-tw|zh-hant|zh_tw|繁体中文|繁體中文|繁体) echo zh-tw ;;
    japanese|ja|日本語|日语|日語) echo ja ;;
    korean|ko|한국어|韩语|韓語) echo ko ;;
    russian|ru|俄语|俄語) echo ru ;;
    french|fr|法语|法語) echo fr ;;
    german|de|德语|德語) echo de ;;
    spanish|es|西班牙语|西班牙語) echo es ;;
    portuguese|pt|葡萄牙语|葡语) echo pt ;;
    italian|it|意大利语|意大利語) echo it ;;
    arabic|ar|阿拉伯语|阿拉伯語) echo ar ;;
    hindi|hi|印地语|印地語) echo hi ;;
    thai|th|泰语|泰語) echo th ;;
    vietnamese|vi|越南语|越南語) echo vi ;;
    indonesian|id|印尼语|印尼語) echo id ;;
    turkish|tr|土耳其语|土耳其語) echo tr ;;
    dutch|nl|荷兰语|荷蘭語) echo nl ;;
    polish|pl|波兰语|波蘭語) echo pl ;;
    ukrainian|uk|乌克兰语|烏克蘭語) echo uk ;;
    hebrew|he|希伯来语|希伯來語) echo he ;;
    greek|el|希腊语|希臘語) echo el ;;
    swedish|sv|瑞典语|瑞典語) echo sv ;;
    danish|da|丹麦语|丹麥語) echo da ;;
    finnish|fi|芬兰语|芬蘭語) echo 'fi' ;;
    norwegian|no|挪威语|挪威語) echo no ;;
    czech|cs|捷克语|捷克語) echo cs ;;
    *) printf '%s' "$t" ;;
  esac
}

# Turn TRANSLATE_TO into the code a provider expects.
target_code() {
  local provider="$1" code
  code="$(base_lang_code "$TARGET")"
  [ -n "$code" ] || code=en
  case "$provider:$code" in
    google:zh)    code=zh-CN ;;
    google:zh-tw) code=zh-TW ;;
    azure:zh)     code=zh-Hans ;;
    azure:zh-tw)  code=zh-Hant ;;
    amazon:zh-tw) code=zh-TW ;;
  esac
  printf '%s' "$code"
}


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

# ------------------------------------------------------------- status -------

status_curl_reason() {
  case "$1" in
    6)  printf 'DNS failure' ;;
    7)  printf 'connection refused' ;;
    28) printf 'timeout' ;;
    35) printf 'TLS handshake failure' ;;
    60) printf 'TLS certificate failure' ;;
    *)  printf 'curl exit %s' "$1" ;;
  esac
}

# Reachability only: any HTTP response proves DNS/TLS/HTTP works. 401/403 is
# expected for providers whose credentials are not configured. This function
# never sends prompt text and never prints credentials.
status_probe() {
  local url="$1" timeout="${TRANSLATE_STATUS_TIMEOUT:-5}" out rc http secs
  if ! command -v curl >/dev/null 2>&1; then
    printf 'unknown (curl not found)'
    return 0
  fi
  case "$timeout" in ''|*[!0-9]*|0) timeout=5 ;; esac
  out="$(curl -sS -o /dev/null -w '%{http_code} %{time_total}' \
    --connect-timeout "$timeout" --max-time "$timeout" -X GET "$url" 2>/dev/null)"
  rc=$?
  if [ "$rc" -ne 0 ]; then
    printf 'unreachable (%s)' "$(status_curl_reason "$rc")"
    return 0
  fi
  http="${out%% *}"
  secs="${out#* }"
  case "$http" in
    2*|3*) printf 'ok (HTTP %s, %ss)' "$http" "$secs" ;;
    401|403) printf 'reachable (HTTP %s, auth/denied, %ss)' "$http" "$secs" ;;
    5*) printf 'reachable (HTTP %s, server error, %ss)' "$http" "$secs" ;;
    *) printf 'reachable (HTTP %s, %ss)' "$http" "$secs" ;;
  esac
}

status_selected() {
  [ "$1" = "$ACTIVE_BACKEND" ] && printf '  <- selected'
}

print_status() {
  local active base google_endpoint azure_endpoint azure_reg amazon_endpoint amazon_reg
  local claude_path claude_version cfg

  active="$(resolve_backend)"
  ACTIVE_BACKEND="$active"

  printf 'translate status\n'
  if [ -r "$CONFIG_FILE" ]; then
    printf 'config file: %s (found)\n' "$CONFIG_FILE"
  else
    printf 'config file: %s (missing)\n' "$CONFIG_FILE"
  fi
  printf 'target:      %s\n' "$TARGET"
  if [ "$(normalize_backend "$BACKEND")" = "auto" ]; then
    printf 'backend:     auto -> %s\n' "$active"
  else
    printf 'backend:     %s\n' "$active"
  fi
  printf '\n'

  base="${ANTHROPIC_BASE_URL:-https://api.anthropic.com}"
  base="${base%/}"
  if [ "${base%/v1}" != "$base" ]; then base="${base%/v1}"; fi
  if [ -n "${ANTHROPIC_API_KEY:-}" ] || [ -n "${ANTHROPIC_AUTH_TOKEN:-}" ]; then cfg=yes; else cfg=no; fi
  printf 'api / haiku%s\n' "$(status_selected api)"
  printf '  configured:   %s\n' "$cfg"
  printf '  endpoint:     %s/v1/messages\n' "$base"
  printf '  model:        %s\n' "$(pick_model)"
  printf '  connectivity: %s\n\n' "$(status_probe "$base/v1/messages")"

  google_endpoint="${TRANSLATE_GOOGLE_ENDPOINT:-https://translation.googleapis.com}"
  google_endpoint="${google_endpoint%/}"
  if [ -n "$(google_key)" ]; then cfg=yes; else cfg=no; fi
  printf 'google%s\n' "$(status_selected google)"
  printf '  configured:   %s\n' "$cfg"
  printf '  endpoint:     %s/language/translate/v2\n' "$google_endpoint"
  printf '  model:        google-translate-v2\n'
  printf '  connectivity: %s\n\n' "$(status_probe "$google_endpoint/language/translate/v2")"

  azure_endpoint="${TRANSLATE_AZURE_ENDPOINT:-https://api.cognitive.microsofttranslator.com}"
  azure_endpoint="${azure_endpoint%/}"
  azure_reg="$(azure_region)"
  if [ -n "$azure_reg" ]; then :; else azure_reg="(not set)"; fi
  if [ -n "$(azure_key)" ]; then cfg=yes; else cfg=no; fi
  printf 'azure%s\n' "$(status_selected azure)"
  printf '  configured:   %s\n' "$cfg"
  printf '  endpoint:     %s/translate?api-version=3.0&to=en\n' "$azure_endpoint"
  printf '  model:        azure-translator-v3\n'
  printf '  region:       %s\n' "$azure_reg"
  printf '  connectivity: %s\n\n' "$(status_probe "$azure_endpoint/translate?api-version=3.0&to=en")"

  amazon_reg="${TRANSLATE_AMAZON_REGION:-${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-1}}}"
  amazon_endpoint="${TRANSLATE_AMAZON_ENDPOINT:-https://translate.${amazon_reg}.amazonaws.com}"
  amazon_endpoint="${amazon_endpoint%/}"
  if amazon_credentials_present; then cfg=yes; else cfg=no; fi
  printf 'amazon%s\n' "$(status_selected amazon)"
  printf '  configured:   %s\n' "$cfg"
  printf '  endpoint:     %s/\n' "$amazon_endpoint"
  printf '  model:        amazon-translate\n'
  printf '  region:       %s\n' "$amazon_reg"
  printf '  connectivity: %s\n\n' "$(status_probe "$amazon_endpoint/")"

  claude_path="$(command -v claude 2>/dev/null || true)"
  if [ -n "$claude_path" ]; then
    cfg=yes
    claude_version="$(timeout 3 claude --version 2>/dev/null | head -n 1 || true)"
  else
    cfg=no
    claude_version="(not available)"
  fi
  printf 'claude CLI%s\n' "$(status_selected claude)"
  printf '  configured:   %s\n' "$cfg"
  printf '  command:      %s\n' "${claude_path:-not found}"
  printf '  version:      %s\n' "${claude_version:-unknown}"
  printf '  note:         fallback when no API key; uses Claude Code settings\n'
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

# Extract a value from a JSON file. jq_filter is the jq expression; py_path is
# the same path for python (dot-separated, numeric segments index arrays).
json_extract() {
  local engine="$1" file="$2" jq_filter="$3" py_path="$4"
  if [ "$engine" = "jq" ]; then
    jq -r "$jq_filter // empty" "$file" 2>/dev/null
  else
    python3 -c '
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        value = json.load(fh)
    for part in sys.argv[2].split("."):
        value = value[int(part)] if part.isdigit() else value[part]
    if value is None:
        sys.exit(1)
    print(value, end="")
except Exception:
    sys.exit(1)
' "$file" "$py_path" 2>/dev/null
  fi
}

build_google_payload() {
  local engine="$1" text="$2" target="$3"
  if [ "$engine" = "jq" ]; then
    jq -n --arg q "$text" --arg t "$target" \
      '{q:$q, target:$t, format:"text"}'
  else
    printf '%s' "$text" | TARGET="$target" python3 -c '
import json, os, sys
print(json.dumps({"q": sys.stdin.read(), "target": os.environ["TARGET"], "format": "text"}))
'
  fi
}

build_azure_payload() {
  local engine="$1" text="$2"
  if [ "$engine" = "jq" ]; then
    jq -n --arg t "$text" '[{Text:$t}]'
  else
    printf '%s' "$text" | python3 -c '
import json, sys
print(json.dumps([{"Text": sys.stdin.read()}]))
'
  fi
}

build_amazon_payload() {
  local engine="$1" text="$2" target="$3"
  if [ "$engine" = "jq" ]; then
    jq -n --arg t "$text" --arg target "$target" \
      '{Text:$t, SourceLanguageCode:"auto", TargetLanguageCode:$target}'
  else
    printf '%s' "$text" | TARGET="$target" python3 -c '
import json, os, sys
print(json.dumps({
    "Text": sys.stdin.read(),
    "SourceLanguageCode": "auto",
    "TargetLanguageCode": os.environ["TARGET"],
}))
'
  fi
}

# Google returns HTML entities even with format=text.
html_unescape() {
  printf '%s' "$1" | if command -v python3 >/dev/null 2>&1; then
    python3 -c 'import html, sys; sys.stdout.write(html.unescape(sys.stdin.read()))'
  else
    sed -e 's/&quot;/"/g' -e "s/&#39;/'/g" -e "s/&#x27;/'/g" \
        -e 's/&lt;/</g' -e 's/&gt;/>/g' -e 's/&amp;/\&/g'
  fi
}

# POST body to url, writing the response to file. Retries once. Extra args are
# passed to curl (headers). Returns 0 only for a 2xx response.
http_post() {
  local file="$1" url="$2" body="$3" attempt http rc
  shift 3
  for attempt in 1 2; do
    http="$(curl -sS -o "$file" -w '%{http_code}' --max-time "$TIMEOUT" \
      "$@" -d "$body" "$url" 2>/dev/null)"
    rc=$?
    if [ "$rc" -eq 0 ] && [ "${http:0:1}" = "2" ]; then
      return 0
    fi
    log "request failed: rc=$rc http=$http url=$url body=$(head -c 200 "$file" 2>/dev/null)"
    [ "$attempt" -eq 1 ] && sleep 1
  done
  return 1
}

# --------------------------------------------------------------- hashing ----
# Portable SHA-256. GNU sha256sum, macOS shasum, or openssl (any version);
# the on-disk cache and the amazon backend both need a hex digest, and macOS
# ships neither sha256sum nor a LibreSSL build that speaks `-macopt hexkey:`.
hash_engine() {
  if command -v sha256sum >/dev/null 2>&1; then
    echo sha256sum
  elif command -v shasum >/dev/null 2>&1; then
    echo shasum
  elif command -v openssl >/dev/null 2>&1; then
    echo openssl
  else
    echo none
  fi
}

sha256_hex() {
  case "$(hash_engine)" in
    sha256sum) sha256sum | awk '{print $1}' ;;
    shasum)    shasum -a 256 | awk '{print $1}' ;;
    openssl)   openssl dgst -sha256 2>/dev/null | awk '{print $NF}' ;;
    *)         return 1 ;;
  esac
}

# HMAC-SHA256 with a text key. `openssl -hmac` works on OpenSSL and LibreSSL;
# perl's Digest::SHA is core and is the fallback.
hmac_text_key() {
  local key="$1"
  if command -v openssl >/dev/null 2>&1 &&
     openssl dgst -sha256 -hmac "probe" </dev/null >/dev/null 2>&1; then
    openssl dgst -sha256 -hmac "$key" | awk '{print $NF}'
  elif perl_hmac_ok; then
    perl -MDigest::SHA=hmac_sha256_hex -e '
      binmode STDIN;
      my $data = do { local $/; <STDIN> };
      $data = q{} unless defined $data;
      print hmac_sha256_hex($data, $ARGV[0]);
    ' "$key" 2>/dev/null
  else
    return 1
  fi
}

# HMAC-SHA256 with a hex key (SigV4's derived-key chain). LibreSSL (macOS)
# rejects `-macopt hexkey:`, so perl is preferred there.
hmac_hex_key() {
  local key="$1"
  if perl_hmac_ok; then
    perl -MDigest::SHA=hmac_sha256_hex -e '
      binmode STDIN;
      my $data = do { local $/; <STDIN> };
      $data = q{} unless defined $data;
      print hmac_sha256_hex($data, pack("H*", $ARGV[0]));
    ' "$key" 2>/dev/null
  elif command -v openssl >/dev/null 2>&1 &&
       openssl dgst -sha256 -mac HMAC -macopt "hexkey:00" </dev/null >/dev/null 2>&1; then
    openssl dgst -sha256 -mac HMAC -macopt "hexkey:${key}" | awk '{print $NF}'
  else
    return 1
  fi
}

perl_hmac_ok() {
  command -v perl >/dev/null 2>&1 &&
    perl -MDigest::SHA=hmac_sha256_hex -e1 >/dev/null 2>&1
}

# Replace fenced code blocks with [[CT_CODE_n]] tokens so machine-translation
# APIs cannot rewrite code. Blocks are saved under dir/block_n for restore.
mask_code_blocks() {
  local dir="$1" text="$2"
  printf '%s\n' "$text" | awk -v dir="$dir" '
    function close_block() { if (file != "") { close(file); file = "" } }
    /^[[:space:]]*```/ {
      if (!infence) {
        n++; infence = 1; file = dir "/block_" n
        printf "[[CT_CODE_%d]]\n", n
        print $0 > file
        next
      }
      infence = 0; print $0 >> file; close_block(); next
    }
    infence { print $0 >> file; next }
    { print }
    END { close_block() }
  '
}

unmask_code_blocks() {
  local dir="$1" text="$2"
  printf '%s\n' "$text" | awk -v dir="$dir" '
    {
      had = 0
      while (match($0, /\[\[CT_CODE_[0-9]+\]\]/)) {
        had = 1
        token = substr($0, RSTART, RLENGTH)
        num = token; gsub(/[^0-9]/, "", num)
        file = dir "/block_" num
        printf "%s", substr($0, 1, RSTART - 1)
        found = 0
        while ((getline line < file) > 0) { print line; found = 1 }
        close(file)
        if (!found) { printf "%s", token }
        $0 = substr($0, RSTART + RLENGTH)
      }
      if ($0 != "" || !had) print
    }
  '
}

backend_google() {
  local text="$1" key endpoint target payload file out engine
  key="$(google_key)"
  [ -n "$key" ] || { log "google: TRANSLATE_GOOGLE_API_KEY is not set"; return 1; }
  engine="$(json_engine)"
  [ "$engine" != "none" ] || { log "google: jq and python3 are both unavailable"; return 1; }
  target="$(target_code google)"
  payload="$(build_google_payload "$engine" "$text" "$target")" || return 1
  endpoint="${TRANSLATE_GOOGLE_ENDPOINT:-https://translation.googleapis.com}"
  endpoint="${endpoint%/}"
  file="$(mktemp "${TMPDIR:-/tmp}/translate.XXXXXX")" || return 1
  BODY_TMP="$file"
  if ! http_post "$file" "$endpoint/language/translate/v2" "$payload" \
      -H 'content-type: application/json' \
      -H "x-goog-api-key: $key"; then
    rm -f "$file"; BODY_TMP=""
    return 1
  fi
  out="$(json_extract "$engine" "$file" \
    '.data.translations[0].translatedText' 'data.translations.0.translatedText')"
  rm -f "$file"; BODY_TMP=""
  [ -n "${out//[[:space:]]/}" ] || { log "google: empty translation"; return 1; }
  html_unescape "$out"
}

backend_azure() {
  local text="$1" key region endpoint url target payload file out engine
  local -a hdr
  key="$(azure_key)"
  [ -n "$key" ] || { log "azure: TRANSLATE_AZURE_KEY is not set"; return 1; }
  engine="$(json_engine)"
  [ "$engine" != "none" ] || { log "azure: jq and python3 are both unavailable"; return 1; }
  region="$(azure_region)"
  target="$(target_code azure)"
  payload="$(build_azure_payload "$engine" "$text")" || return 1
  endpoint="${TRANSLATE_AZURE_ENDPOINT:-https://api.cognitive.microsofttranslator.com}"
  endpoint="${endpoint%/}"
  url="$endpoint/translate?api-version=3.0&to=$target"
  hdr=(-H 'content-type: application/json' -H "Ocp-Apim-Subscription-Key: $key")
  [ -n "$region" ] && hdr+=(-H "Ocp-Apim-Subscription-Region: $region")
  file="$(mktemp "${TMPDIR:-/tmp}/translate.XXXXXX")" || return 1
  BODY_TMP="$file"
  if ! http_post "$file" "$url" "$payload" "${hdr[@]}"; then
    rm -f "$file"; BODY_TMP=""
    return 1
  fi
  out="$(json_extract "$engine" "$file" \
    '.[0].translations[0].text' '0.translations.0.text')"
  rm -f "$file"; BODY_TMP=""
  [ -n "${out//[[:space:]]/}" ] || { log "azure: empty translation"; return 1; }
  printf '%s' "$out"
}

# AWS SigV4 for the Amazon Translate JSON API.
backend_amazon() {
  local text="$1" access secret token region endpoint scheme rest host path
  local target payload content_type amz_target amz_date date_stamp payload_hash
  local canonical_headers signed_headers canonical_request string_to_sign
  local cred_scope signature k_date k_region k_service k_signing auth nl
  local file out engine
  local -a hdr

  access="${AWS_ACCESS_KEY_ID:-}"
  secret="${AWS_SECRET_ACCESS_KEY:-}"
  token="${AWS_SESSION_TOKEN:-}"
  if [ -z "$access" ] || [ -z "$secret" ]; then
    log "amazon: AWS_ACCESS_KEY_ID/AWS_SECRET_ACCESS_KEY are not set"
    return 1
  fi
  command -v openssl >/dev/null 2>&1 || perl_hmac_ok || {
    log "amazon: openssl or perl (Digest::SHA) is required for SigV4 signing"
    return 1
  }
  engine="$(json_engine)"
  [ "$engine" != "none" ] || { log "amazon: jq and python3 are both unavailable"; return 1; }

  region="${TRANSLATE_AMAZON_REGION:-${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-1}}}"
  target="$(target_code amazon)"
  payload="$(build_amazon_payload "$engine" "$text" "$target")" || return 1

  endpoint="${TRANSLATE_AMAZON_ENDPOINT:-https://translate.${region}.amazonaws.com}"
  endpoint="${endpoint%/}"
  scheme="${endpoint%%://*}"
  rest="${endpoint#*://}"
  case "$rest" in
    */*) host="${rest%%/*}"; path="/${rest#*/}" ;;
    *)   host="$rest"; path="/" ;;
  esac

  content_type="application/x-amz-json-1.1"
  amz_target="AWSShineFrontendService_20170701.TranslateText"
  amz_date="$(date -u +%Y%m%dT%H%M%SZ)"
  date_stamp="${amz_date%%T*}"
  nl=$'\n'
  payload_hash="$(printf '%s' "$payload" | sha256_hex)"
  if [ -n "$token" ]; then
    canonical_headers="content-type:${content_type}${nl}host:${host}${nl}x-amz-date:${amz_date}${nl}x-amz-security-token:${token}${nl}x-amz-target:${amz_target}${nl}"
    signed_headers="content-type;host;x-amz-date;x-amz-security-token;x-amz-target"
  else
    canonical_headers="content-type:${content_type}${nl}host:${host}${nl}x-amz-date:${amz_date}${nl}x-amz-target:${amz_target}${nl}"
    signed_headers="content-type;host;x-amz-date;x-amz-target"
  fi
  canonical_request="POST${nl}${path}${nl}${nl}${canonical_headers}${nl}${signed_headers}${nl}${payload_hash}"
  cred_scope="${date_stamp}/${region}/translate/aws4_request"
  string_to_sign="AWS4-HMAC-SHA256${nl}${amz_date}${nl}${cred_scope}${nl}$(printf '%s' "$canonical_request" | sha256_hex)"
  k_date="$(printf '%s' "$date_stamp" | hmac_text_key "AWS4${secret}")"
  k_region="$(printf '%s' "$region" | hmac_hex_key "$k_date")"
  k_service="$(printf 'translate' | hmac_hex_key "$k_region")"
  k_signing="$(printf 'aws4_request' | hmac_hex_key "$k_service")"
  signature="$(printf '%s' "$string_to_sign" | hmac_hex_key "$k_signing")"
  if [ -z "$k_signing" ] || [ -z "$signature" ]; then
    log "amazon: failed to derive the SigV4 signing key (need openssl -hmac or perl Digest::SHA)"
    return 1
  fi
  auth="AWS4-HMAC-SHA256 Credential=${access}/${cred_scope}, SignedHeaders=${signed_headers}, Signature=${signature}"

  hdr=(-H "content-type: ${content_type}"
       -H "x-amz-date: ${amz_date}"
       -H "x-amz-target: ${amz_target}"
       -H "authorization: ${auth}")
  [ -n "$token" ] && hdr+=(-H "x-amz-security-token: $token")

  file="$(mktemp "${TMPDIR:-/tmp}/translate.XXXXXX")" || return 1
  BODY_TMP="$file"
  if ! http_post "$file" "${scheme}://${host}${path}" "$payload" "${hdr[@]}"; then
    rm -f "$file"; BODY_TMP=""
    return 1
  fi
  out="$(json_extract "$engine" "$file" '.TranslatedText' 'TranslatedText')"
  rm -f "$file"; BODY_TMP=""
  [ -n "${out//[[:space:]]/}" ] || { log "amazon: empty translation"; return 1; }
  printf '%s' "$out"
}

# Machine-translation backends get code blocks masked out before the request
# and restored afterwards, so fenced code survives byte-for-byte.
translate_masked() {
  local backend="$1" text="$2" dir protected raw restored
  dir="$(mktemp -d "${TMPDIR:-/tmp}/translate-code.XXXXXX")" || return 1
  protected="$(mask_code_blocks "$dir" "$text")" || { rm -rf "$dir"; return 1; }
  case "$backend" in
    google) raw="$(backend_google "$protected")" || raw="" ;;
    azure)  raw="$(backend_azure "$protected")" || raw="" ;;
    amazon) raw="$(backend_amazon "$protected")" || raw="" ;;
    *)      raw="" ;;
  esac
  if [ -z "${raw//[[:space:]]/}" ]; then
    rm -rf "$dir"
    return 1
  fi
  restored="$(unmask_code_blocks "$dir" "$raw")"
  rm -rf "$dir"
  printf '%s' "$restored"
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
  case "$(normalize_backend "$1")" in
    api)      backend_api "$2" ;;
    claude)   backend_claude "$2" ;;
    google|azure|amazon) translate_masked "$(normalize_backend "$1")" "$2" ;;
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

if [ "$STATUS_ONLY" = "1" ]; then
  print_status
  exit 0
fi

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
case "$CHOSEN" in
  api)    MODEL="$(pick_model)" ;;
  google) MODEL="google-translate-v2" ;;
  azure)  MODEL="azure-translator-v3" ;;
  amazon) MODEL="amazon-translate" ;;
esac

# Machine-translation APIs have per-request limits well below the default
# 128 KiB chunk size. Cap chunking when the user did not set TRANSLATE_MAX_BYTES.
# Byte counts bound character counts, so these are safe upper bounds:
# amazon 5,000 bytes; google 30,000 chars; azure 50,000 chars.
if [ -z "${TRANSLATE_MAX_BYTES:-}" ]; then
  case "$CHOSEN" in
    amazon) [ "$MAX_BYTES" -gt 4500 ] && MAX_BYTES=4500 ;;
    google) [ "$MAX_BYTES" -gt 29000 ] && MAX_BYTES=29000 ;;
    azure)  [ "$MAX_BYTES" -gt 49000 ] && MAX_BYTES=49000 ;;
  esac
fi

CACHE_FILE=""
KEY=""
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
  if [ "$CACHE_ENABLED" != "0" ] && [ "$(hash_engine)" != "none" ]; then
    KEY="$(printf '%s\x1f%s\x1f%s\x1f%s\x1f%s' \
      "$PROTOCOL_VERSION" "$CHOSEN" "$MODEL" "$TARGET" "$TEXT" | sha256_hex || true)"
    [ -n "$KEY" ] && CACHE_FILE="$CACHE_DIR/$KEY.txt"
  fi
  if [ -n "$CACHE_FILE" ]; then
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
GUARD=0
case "$CHOSEN" in api|claude|google|azure|amazon) GUARD=1 ;; esac
if [ -n "${OUT//[[:space:]]/}" ] && [ "$GUARD" = "1" ]; then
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
        printf 'TRANSLATE_FAILED: no translation backend available. Configure ANTHROPIC_BASE_URL/ANTHROPIC_AUTH_TOKEN, TRANSLATE_GOOGLE_API_KEY, TRANSLATE_AZURE_KEY, AWS credentials, install the claude CLI, or set TRANSLATE_BACKEND.\n' ;;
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