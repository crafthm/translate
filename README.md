# translate

[中文](README.zh.md) | **English**

A `/translate` command for Claude Code: it detects the language of a prompt, translates non-English prompts into English, **shows the translation first**, and then **executes the English version**. Chinese (and other non-English) prompts get more reliable instruction following, and you can see exactly what the model "understood".

## How it works

```text
/translate <prompt>
      │
      ▼
commands/translate.md          command template: inline shell + state branches + display format
      │  stdin (quoted heredoc with a random delimiter)
      ▼
scripts/translate.sh           language detection → cache → backend → protocol output
      │
      ▼
api | claude | google | azure | amazon | passthru   translation backends
```

- Language detection runs locally (Unicode script statistics): no network, no cost;
- English and other Latin-script text pass through without a backend call;
- Translations come back as `TRANSLATE_META` + `<<<TRANSLATION ... TRANSLATION>>>`; the model displays and acts on them;
- On failure the script echoes `<<<ORIGINAL ... ORIGINAL>>>` so the command template can retry or degrade without blocking the session;
- The script always exits 0; diagnostics go to stderr only.

## Requirements

| Dependency | Purpose | Required |
|---|---|---|
| bash | Script runtime | Yes |
| curl | Call the translation API | For the `api` / `google` / `azure` / `amazon` backends |
| jq or python3 | Build/parse JSON | At least one for the `api` / `google` / `azure` / `amazon` backends |
| openssl or perl | AWS SigV4 signing | For the `amazon` backend (perl's core `Digest::SHA` covers macOS LibreSSL) |
| sha256sum, shasum, or openssl | Cache keys | Any one; the cache is disabled when none is present |
| perl | Precise Unicode script detection | Recommended; falls back to a coarse non-ASCII check |
| claude CLI | Fallback backend when no API key is available | Optional |
| python3 | Local mock servers in the test suite | Tests only |

## Installation

```bash
./install.sh                  # global: command + script
./install.sh --project        # command only, into ./.claude/commands
./install.sh --uninstall      # remove command and script (keep the cache)
./install.sh --uninstall --purge   # also delete the cache
```

Default locations:

- Command: `~/.claude/commands/translate.md`
- Script: `~/.claude/scripts/claude-translate/translate.sh`

Override with `CLAUDE_COMMANDS_DIR`, `CLAUDE_TRANSLATE_DIR`, or `TRANSLATE_CACHE_DIR`. Installation:

1. generates a **per-machine random heredoc delimiter** for the command template;
2. rewrites the script path in the template to the actual install path;
3. runs an empty-input self-check (must return `TRANSLATE_EMPTY`).

Restart the Claude Code session after installing.

### Platforms

| Platform | Installer | Notes |
|---|---|---|
| Linux | `./install.sh` | Reference platform; CI runs the full suite |
| macOS | `./install.sh` | `/bin/bash` is 3.2 (the scripts stay 3.2-compatible); no `sha256sum`, so `shasum` is used for cache keys; LibreSSL rejects `-macopt hexkey:`, so SigV4 falls back to perl |
| Windows | `install.ps1` (native) or `bash install.sh` in Git Bash | Requires Git for Windows because the command runs `bash "$HOME/..."`; install a JSON engine (`jq` or `python3`) and you are set |

On Windows, the native installer mirrors `install.sh` one-to-one:

```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1              # global
powershell -ExecutionPolicy Bypass -File .\install.ps1 -Project     # command only
powershell -ExecutionPolicy Bypass -File .\install.ps1 -Uninstall   # remove
powershell -ExecutionPolicy Bypass -File .\install.ps1 -Uninstall -Purge
```

Both installers strip CRLF while copying (a `core.autocrlf=true` checkout would otherwise
break the shebang and the heredoc terminators) and warn about a missing JSON engine or hash
tool instead of failing. `.gitattributes` keeps the repository LF on every platform.

Paths passed to `CLAUDE_TRANSLATE_DIR` are substituted into a double-quoted bash command, so
they must not contain `"`, `$`, `` ` `` or newlines. Use forward slashes on Windows
(`/c/Users/you/.claude/scripts`); `install.ps1` converts `C:\...` paths for you.

### Install as a plugin (distribution and auto-update)

The repository is also a Claude Code plugin and a self-hosted marketplace:

```text
.claude-plugin/plugin.json        # plugin manifest
.claude-plugin/marketplace.json   # marketplace catalog
skills/translate/SKILL.md         # plugin entry point (/<plugin>:translate)
hooks/hooks.json                  # optional auto-translation hook
scripts/translate.sh              # backend bundled with the plugin
```

Install from a session:

```text
/plugin marketplace add crafthm/translate
/plugin install prompt-translate@turbosnail-translate
```

Or from a shell:

```bash
claude plugin marketplace add crafthm/translate
claude plugin install prompt-translate@turbosnail-translate
```

To release an update, bump `version` in `.claude-plugin/plugin.json` and push. Users then run
`claude plugin update prompt-translate@turbosnail-translate`.

Notes:

- Plugin components are namespaced: the command is `/prompt-translate:translate`, not bare `/translate`;
- The plugin references its script as `${CLAUDE_PLUGIN_ROOT}/scripts/translate.sh`; no install-time path rewriting is needed;
- The manifest sets `commands` to an empty list so the plugin does not expose the old `$HOME`-based command template; keep using `./install.sh` if you want bare `/translate`;
- Develop with `claude --plugin-dir .`; validate before releasing with `claude plugin validate --strict .`.

## Usage

```text
/translate 帮我给这个函数加错误处理
/translate refactor this function        # English is executed directly, no translation
```

Calling the script directly (debugging or integration):

```bash
translate.sh "你好"                       # translation only
translate.sh --meta "你好"                # protocol output (used by the command template)
translate.sh --detect "エラー処理"        # lang=ja name=Japanese need=1
translate.sh --stats                      # summary of recorded latency/token/cache stats
translate.sh --backend passthru "你好"    # passthrough for debugging
echo "多行文本" | translate.sh            # read from stdin
```

## Output protocol

| Output | Meaning |
|---|---|
| `<translation>` | Success (default mode) |
| `TRANSLATE_META lang=zh name=Chinese target=English engine=api cached=0` + `<<<TRANSLATION ... TRANSLATION>>>` | Success (`--meta`) |
| `TRANSLATE_SKIPPED\n<original>` | No translation needed; execute as-is |
| `TRANSLATE_EMPTY: <hint>` | No input |
| `TRANSLATE_FAILED: <hint>` + `<<<ORIGINAL ... ORIGINAL>>>` | Translation failed; the original is echoed for degradation |

Every path exits 0; a failure never aborts `/translate` with a non-zero status.

## Configuration

Precedence: **command line > environment > config file > defaults**.

The config file lives at `${XDG_CONFIG_HOME:-~/.config}/claude-translate/config` and uses `KEY=VALUE` lines, for example:

```ini
TRANSLATE_BACKEND=api
TRANSLATE_MODEL=claude-haiku-4-5
TRANSLATE_CACHE_TTL=604800
```

| Variable | Default | Description |
|---|---|---|
| `TRANSLATE_BACKEND` | `auto` | `api \| claude \| google \| azure \| amazon \| passthru \| none \| auto` |
| `TRANSLATE_TO` | `English` | Target language |
| `TRANSLATE_MODEL` | empty | Override the API model (default `claude-haiku-4-5`) |
| `TRANSLATE_GOOGLE_API_KEY` | empty | Google Cloud Translation API key (`GOOGLE_TRANSLATE_API_KEY` also works) |
| `TRANSLATE_AZURE_KEY` | empty | Azure Translator subscription key (`AZURE_TRANSLATOR_KEY` also works) |
| `TRANSLATE_AZURE_REGION` | empty | Azure Translator region (required for multi-service resources) |
| `TRANSLATE_AMAZON_REGION` | see above | AWS region for Amazon Translate |
| `TRANSLATE_AMAZON_AUTO` | `0` | Let `auto` select `amazon` when AWS credentials are present |
| `TRANSLATE_TIMEOUT` | `25` | Per-request timeout in seconds; one retry on failure |
| `TRANSLATE_MAX_TOKENS` | `4096` | Translation length cap |
| `TRANSLATE_MAX_BYTES` | `131072` | Split input into paragraph chunks above this size; `0` disables |
| `TRANSLATE_CACHE` | `1` | Enable the on-disk cache |
| `TRANSLATE_CACHE_DIR` | `~/.cache/claude-translate` | Cache directory (`0700`, files `0600`) |
| `TRANSLATE_CACHE_TTL` | `604800` | Cache lifetime in seconds (7 days by default); `0` means no expiry |
| `TRANSLATE_SKIP_ASCII` | `1` | Treat Latin text as English and pass it through |
| `TRANSLATE_LATIN` | `auto` | `auto \| always \| never`; `always` forces translation of Latin text |
| `TRANSLATE_CONFIG` | see above | Custom config file path |
| `TRANSLATE_STATS` | `0` | Record latency/token/cache statistics |
| `TRANSLATE_STATS_FILE` | `~/.cache/claude-translate/stats.tsv` | Statistics file (`0600`) |
| `TRANSLATE_DEBUG` | `0` | Write diagnostics to stderr |

`TRANSLATE_FORCE` (used by tests) forces translation of ASCII input.

### Backend selection

With `TRANSLATE_BACKEND=auto`:

1. `ANTHROPIC_AUTH_TOKEN` / `ANTHROPIC_API_KEY` is set → `api`
2. `TRANSLATE_GOOGLE_API_KEY` (or `GOOGLE_TRANSLATE_API_KEY`) is set → `google`
3. `TRANSLATE_AZURE_KEY` (or `AZURE_TRANSLATOR_KEY`) is set → `azure`
4. `TRANSLATE_AMAZON_AUTO=1` and AWS credentials are set → `amazon`
5. otherwise, a `claude` CLI is available → `claude`
6. otherwise `none` (emits `TRANSLATE_FAILED`)

Amazon is opt-in for auto-selection because `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` are often present for unrelated reasons; use `--backend amazon` or set `TRANSLATE_AMAZON_AUTO=1`.

### `api` backend

- Endpoint: `POST {ANTHROPIC_BASE_URL}/v1/messages`, default `https://api.anthropic.com`
- Default model: `claude-haiku-4-5`; override with `ANTHROPIC_DEFAULT_HAIKU_MODEL` or `TRANSLATE_MODEL`
- Auth: `ANTHROPIC_API_KEY` → `x-api-key`; `ANTHROPIC_AUTH_TOKEN` → `Bearer` (`sk-ant-` values are sent as a key)
- The request body omits `temperature`, which some models reject with a 400
- The response is the concatenation of `content[].text`; an empty response is a failure

### `claude` backend

```bash
timeout "$TRANSLATE_TIMEOUT" claude -p "$text" --tools "" --append-system-prompt "..."
```

`--tools ""` disables every tool in the nested session so it cannot touch project files. This backend starts slowly and consumes session quota; use it only when no API key is available.

### `google` backend

Google Cloud Translation (Basic/v2), API-key auth:

```bash
TRANSLATE_GOOGLE_API_KEY=... translate.sh --backend google "你好"
```

- Endpoint: `POST {TRANSLATE_GOOGLE_ENDPOINT}/language/translate/v2`, default `https://translation.googleapis.com`
- Auth: `x-goog-api-key` header (`TRANSLATE_GOOGLE_API_KEY` or `GOOGLE_TRANSLATE_API_KEY`)
- Source language is auto-detected; `TRANSLATE_TO` is mapped to a Google code (`Chinese` → `zh-CN`, `Japanese` → `ja`, …)
- The API's HTML entities in `translatedText` are decoded

### `azure` backend

Microsoft Azure Translator (v3):

```bash
TRANSLATE_AZURE_KEY=... TRANSLATE_AZURE_REGION=eastus translate.sh --backend azure "你好"
```

- Endpoint: `POST {TRANSLATE_AZURE_ENDPOINT}/translate?api-version=3.0&to=<code>`, default `https://api.cognitive.microsofttranslator.com`
- Auth: `Ocp-Apim-Subscription-Key`; `TRANSLATE_AZURE_REGION` adds `Ocp-Apim-Subscription-Region` (required for multi-service resources, optional for a single-service Translator resource)
- Aliases: `AZURE_TRANSLATOR_KEY`, `AZURE_TRANSLATOR_REGION`
- Source language is auto-detected; `Chinese` maps to `zh-Hans`

### `amazon` backend

Amazon Translate with AWS Signature Version 4 (computed with `openssl`, with a `perl` `Digest::SHA` fallback for LibreSSL/macOS):

```bash
AWS_ACCESS_KEY_ID=... AWS_SECRET_ACCESS_KEY=... \
  translate.sh --backend amazon "你好"
```

- Endpoint: `POST https://translate.<region>.amazonaws.com/`, target `AWSShineFrontendService_20170701.TranslateText`
- Credentials: `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY`, optional `AWS_SESSION_TOKEN`
- Region: `TRANSLATE_AMAZON_REGION`, else `AWS_REGION` / `AWS_DEFAULT_REGION`, else `us-east-1`
- `TRANSLATE_AMAZON_ENDPOINT` overrides the endpoint (self-hosted gateway or tests)
- `SourceLanguageCode` is always `auto`
- Needs the `translate:TranslateText` IAM permission
- The API accepts at most 5,000 bytes per request; when `TRANSLATE_MAX_BYTES` is unset the script caps chunks at 4,500 bytes (Google 29,000, Azure 49,000)

### Machine-translation code protection

The `google`, `azure` and `amazon` backends mask fenced code blocks with `[[CT_CODE_n]]` placeholders before the request and restore them byte-for-byte afterwards. If the provider damages a placeholder or a block, the quality guard below turns the result into `TRANSLATE_FAILED` instead of returning mangled code.

### Quality guards

After any remote backend (`api`, `claude`, `google`, `azure`, `amazon`) returns, the script checks that:

- fenced code blocks keep the same count and byte-identical content;
- the translation is not still dominated by the source language (proper nouns and quotations excepted).

If either check fails, the result becomes `TRANSLATE_FAILED` + `ORIGINAL` and the degraded translation is not cached.

## Caching

- Key: `sha256(protocol_version | backend | model | target | text)`; switching backends or models never reuses stale translations;
- Directory `0700`, files `0600` (prompts can be sensitive);
- Entries expire after 7 days by default and are deleted and re-translated on expiry;
- `--no-cache` or `TRANSLATE_CACHE=0` bypasses the cache entirely;
- Cache hits are marked `cached=1` in `TRANSLATE_META`.

## Statistics

With `TRANSLATE_STATS=1`, every translation (success or failure, including cache hits) appends one TSV row to `TRANSLATE_STATS_FILE`:

```text
# ts	result	backend	model	lang	target	bytes	cached	ms	in_tokens	out_tokens
```

- Neither the prompt nor the translation is recorded; only metadata;
- The `api` backend records input/output tokens from the response `usage`; other backends record 0;
- File permissions `0600`, directory `0700`;
- Summary:

```bash
TRANSLATE_STATS=1 translate.sh "你好" >/dev/null
translate.sh --stats
```

```text
stats: ~/.cache/claude-translate/stats.tsv
requests: 3  ok: 2  failed: 1  cached: 1 (33.3%)
latency_ms: avg 18  max 22
tokens: input 0  output 0
backends: passthru=2 none=1
```

## Automatic translation mode (optional)

The plugin ships a `UserPromptSubmit` hook (`hooks/hooks.json`), **disabled by default**:

- Enable with the environment variable `TRANSLATE_AUTO=1` or `TRANSLATE_AUTO=1` in the config file;
- Behavior: when translation is needed, the hook injects the English translation via `hookSpecificOutput.additionalContext`. `UserPromptSubmit` cannot replace the prompt, so the model still sees the original;
- It silently skips slash commands, English prompts, detection failures, and translation failures;
- Latency switch: `TRANSLATE_AUTO_TIMEOUT` (5 seconds by default, once for detection and once for translation); the hook itself times out after 15 seconds;
- Injected context is capped at 4000 characters; when enabled, every submission triggers one local detection pass.

## Experimental: local proxy

`proxy/translate_proxy.py` is the "actually replace the prompt" prototype:

- Listens on `127.0.0.1:8788` and handles `POST /v1/messages`;
- Rewrites text blocks in the last user message with `translate.sh`, then forwards upstream while keeping the system prompt, tool definitions, and auth headers;
- Forwards unchanged when the prompt is English or translation fails;
- Prototype only: buffered request/response (no streaming), `/v1/messages` only, no TLS termination.

```bash
TRANSLATE_PROXY_UPSTREAM=https://api.anthropic.com python3 proxy/translate_proxy.py

# in another terminal
ANTHROPIC_BASE_URL=http://127.0.0.1:8788 claude
```

Configuration: `TRANSLATE_PROXY_LISTEN`, `TRANSLATE_PROXY_UPSTREAM`, `TRANSLATE_PROXY_SCRIPT`, `TRANSLATE_PROXY_TIMEOUT`, `TRANSLATE_PROXY_DEBUG`.
Do not expose the proxy to the public internet.

## Security and privacy

- With a remote backend (`api`, `claude`, `google`, `azure`, `amazon`), **the original text is sent to the corresponding service**. For confidential prompts, set `TRANSLATE_BACKEND=none` (and handle translation yourself) or point the backend at a self-hosted gateway (`ANTHROPIC_BASE_URL`, `TRANSLATE_GOOGLE_ENDPOINT`, `TRANSLATE_AZURE_ENDPOINT`, `TRANSLATE_AMAZON_ENDPOINT`); this project has no local-model backend.
- The command template's heredoc delimiter is generated randomly at install time; the script refuses input that contains a leftover delimiter marker (fail-safe).
- The script rejects input containing unexpected control characters so a truncated heredoc is never processed.
- Diagnostics go to stderr only; nothing is logged by default; cache files are permission-restricted.
- Do not use `/translate` on untrusted text: the text is interpolated into a shell heredoc, and a random delimiter reduces, but does not eliminate, collision risk.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `TRANSLATE_FAILED: no translation backend available` | Configure an API key / provider credentials, install the `claude` CLI, or set `TRANSLATE_DEBUG=1` for details |
| API returns 401/403 | Check the key and the `ANTHROPIC_AUTH_TOKEN` type; some subscription OAuth tokens cannot call the API directly — use an API key or the `claude` backend |
| Google returns 403 / `PERMISSION_DENIED` | Enable the Cloud Translation API on the project and use an API key that may call it |
| Azure returns 401 | Check `TRANSLATE_AZURE_KEY`; for multi-service resources also set `TRANSLATE_AZURE_REGION` |
| Amazon returns 403 | Check the IAM user has `translate:TranslateText`, the region is correct, and the server clock is accurate (SigV4 allows a small skew) |
| API returns 404 | The model id does not exist; set `TRANSLATE_MODEL` to a model your gateway supports |
| `jq: error while loading shared libraries` | The system jq is unusable; the script automatically falls back to python3, no action needed |
| English prompts are still translated | Check whether the 10% non-Latin threshold was crossed, or inspect the decision with `--detect` |
| Pure-Latin foreign text (e.g. German) is not translated | Set `TRANSLATE_LATIN=always` |
| Placeholder not replaced / command produces no output | Confirm the session was restarted; if `disableSkillShellExecution` is on, commands cannot pre-execute |
| Want a detailed trace | `TRANSLATE_DEBUG=1 translate.sh "你好"` |

## Testing

```bash
bash tests/test-translate.sh          # unit/contract/installer/mock-backend tests
bash tests/test-translate.sh --live   # also calls the real backend (needs working credentials)
```

Coverage: protocol, language-detection matrix, special characters and heredoc handling, cache key/TTL/permissions, configuration precedence, input integrity, long-input chunking, installer random delimiter and path rewriting, uninstall/`--purge`, portability (CRLF checkouts, backslash path rejection, PowerShell installer), local HTTP mocks (normal/empty/401/429/500/slow/non-JSON/quality guards), statistics recording and summary, auto-translation hook, plugin manifest validation, and proxy rewriting.

Static checks and CI:

```bash
shellcheck scripts/translate.sh scripts/on-prompt-submit.sh install.sh tests/test-translate.sh
```

CI configuration: `.github/workflows/ci.yml`. The `lint` job runs shellcheck, syntax checks and
plugin validation on Ubuntu; `test` runs the full suite on Ubuntu and macOS (covering bash 3.2,
the missing-`sha256sum` fallback and LibreSSL); `windows` runs syntax checks, a portable subset of
the suite, and smoke tests for both installers under Git Bash.

## Known limitations

- Other pure-ASCII Latin languages (e.g. `Wie geht es dir`) cannot be distinguished by script statistics and pass through as English by default;
- Japanese written with Han characters only can be labeled Chinese (a label error; translation to English is unaffected);
- Mixed text below the 10% non-Latin threshold is passed through, e.g. a short English sentence containing two Chinese characters;
- Requests dominated by code can be classified as `unknown` and executed as-is.

For the full design, see [docs/design.md](docs/design.md).

## License

See [LICENSE](LICENSE).