# translate

[English](README.md) | **中文**

## 1. 项目简介

一个coding agent的提示词翻译插件。它会自动检测提示词语言并翻译提示词，并只将发给大模型。


## 2. 使用

在常用的工具里触发翻译后，仅将译文发送给大模型。

| 你在用 | 怎么用 |
|---|---|
| Claude Code | `/translate 帮我给这个函数加错误处理` |
| Codex | `$translate 帮我给这个函数加错误处理` |
| OpenCode | `/translate 帮我给这个函数加错误处理` |
| Pi | `/translate 帮我给这个函数加错误处理` |

## 3. 安装与升级

推荐用宿主 agent 的插件市场安装。插件已经把 skill、hook 和 `scripts/translate.sh` 打包在一起，
不需要先运行 `install.sh`，也不需要在安装期改写脚本路径。

### 安装到Claude Code

```text
/plugin marketplace add crafthm/translate
/plugin install prompt@turbosnail-translate
```

或在 shell 中：

```bash
claude plugin marketplace add crafthm/translate
claude plugin install prompt@turbosnail-translate
```

### 安装到Codex CLI

```bash
codex plugin marketplace add crafthm/translate
codex plugin add prompt@turbosnail-translate
```

如果用的是本地克隆，把仓库路径换成实际目录：

```bash
codex plugin marketplace add /path/to/translate
codex plugin add prompt@turbosnail-translate
```

### 安装到OpenCode 与 Pi

OpenCode 和 Pi 目前没有本项目的插件市场入口，直接安装薄适配器：

```bash
bash scripts/install-target.sh --target opencode
bash scripts/install-target.sh --target pi
```

### 升级

升级方式与安装方式对应。先拿到新代码（本地克隆的仓库先 `git pull`）。

**Claude Code（插件市场）**

```bash
claude plugin marketplace update turbosnail-translate   # Git 源：先刷新市场快照
claude plugin update prompt@turbosnail-translate
```

生效方式：`claude plugin update` 标注 `restart required`，需要**重启 Claude Code**（新会话）
才会加载新版本；`claude plugin list` 可核对版本号。

**Codex CLI（插件市场）**

```bash
codex plugin marketplace upgrade turbosnail-translate   # 仅 Git 源需要；本地路径市场不适用
codex plugin add prompt@turbosnail-translate
```

生效方式：Codex 会把插件**复制**到 `~/.codex/plugins/cache/<marketplace>/<plugin>/<version>`，
直接改仓库文件不会生效；重新 `add` 会覆盖该缓存（版本号不变也会覆盖）。升级后在**新会话**生效。
如果 `hooks/hooks.json` 有改动，Codex 会重新要求信任该 hook（记录在 `~/.codex/.hook-trust`）。
用本地路径添加市场时，`marketplace upgrade` 会报 `not configured as a Git marketplace`，属正常现象，
直接重跑 `codex plugin add` 即可；`codex plugin list` 可核对版本号。

**OpenCode / Pi（薄适配器）**

```bash
bash scripts/install-target.sh --target opencode
bash scripts/install-target.sh --target pi
```

生效方式：安装器会重新渲染命令/提示词模板，并覆盖共享脚本
`${XDG_DATA_HOME:-~/.local/share}/prompt-translate/translate.sh`。共享脚本在下一次调用时立即生效；
命令和提示词模板在**新会话**读取，宿主已在运行的话建议重启。

> 发布新版本时，`.claude-plugin/plugin.json`、`.claude-plugin/marketplace.json`、
> `.agents/plugins/marketplace.json`、`plugins/codex/.codex-plugin/plugin.json` 里的版本号需要同步；
> `plugins/codex/scripts/*` 也要与 `scripts/*` 保持一致（CI 用 `cmp` 校验）。


### 脚本安装

如果不想用插件市场，需要把命令文件直接放到目录里：

```bash
bash scripts/install-target.sh --target claude   # ~/.claude/commands + ~/.claude/skills
bash scripts/install-target.sh --target all      # 所有适配器
bash scripts/install-target.sh --target all --uninstall
```

升级：重新执行对应目标的命令即可覆盖旧文件。命令和 skill 在新会话生效，
共享脚本 `translate.sh` 在下一次调用时生效。


## 4. 翻译引擎

脚本支持多种翻译接口。`auto` 会根据已配置的凭证自动选择；也可以用
`--backend <name>` 或 `TRANSLATE_BACKEND=<name>` 显式指定。

| 后端 | 接口 | 凭证 |
|---|---|---|
| `api` | Anthropic 兼容的 `POST /v1/messages` | `ANTHROPIC_API_KEY` 或 `ANTHROPIC_AUTH_TOKEN` |
| `claude` | 本地 `claude` CLI | 无需 key；消耗会话额度 |
| `google` | Google Cloud Translation v2 | `TRANSLATE_GOOGLE_API_KEY` |
| `azure` | Azure Translator v3 | `TRANSLATE_AZURE_KEY` + 可选区域 |
| `amazon` | Amazon Translate + SigV4 | `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` |
| `passthru` | 调试直通 | 无 |
| `none` | 关闭翻译 | 无 |
| `auto` | 按已配置凭证自动选择 | — |

### 配置

优先级：**命令行 > 环境变量 > 配置文件 > 默认值**。

配置文件默认位于 `${XDG_CONFIG_HOME:-~/.config}/claude-translate/config`，格式为 `KEY=VALUE`，例如：

```ini
TRANSLATE_BACKEND=api
TRANSLATE_MODEL=claude-haiku-4-5
TRANSLATE_CACHE_TTL=604800
```

| 变量 | 默认值 | 说明 |
|---|---|---|
| `TRANSLATE_BACKEND` | `auto` | `api \| claude \| google \| azure \| amazon \| passthru \| none \| auto` |
| `TRANSLATE_TO` | `English` | 目标语言 |
| `TRANSLATE_MODEL` | 空 | 覆盖 API 模型（默认 `claude-haiku-4-5`） |
| `TRANSLATE_GOOGLE_API_KEY` | 空 | Google Cloud Translation API key（`GOOGLE_TRANSLATE_API_KEY` 亦可） |
| `TRANSLATE_AZURE_KEY` | 空 | Azure Translator 订阅 key（`AZURE_TRANSLATOR_KEY` 亦可） |
| `TRANSLATE_AZURE_REGION` | 空 | Azure Translator 区域（多服务资源必填） |
| `TRANSLATE_AMAZON_REGION` | 见下 | Amazon Translate 使用的 AWS 区域 |
| `TRANSLATE_AMAZON_AUTO` | `0` | `1` 时允许 `auto` 在检测到 AWS 凭证时选择 `amazon` |
| `TRANSLATE_TIMEOUT` | `25` | 单次请求超时（秒），失败重试 1 次 |
| `TRANSLATE_MAX_TOKENS` | `4096` | 译文长度上限 |
| `TRANSLATE_MAX_BYTES` | `131072` | 输入超过该字节数时按段落分块；`0` 关闭 |
| `TRANSLATE_CACHE` | `1` | 是否启用磁盘缓存 |
| `TRANSLATE_CACHE_DIR` | `~/.cache/claude-translate` | 缓存目录（`0700`，文件 `0600`） |
| `TRANSLATE_CACHE_TTL` | `604800` | 缓存有效期（秒，默认 7 天）；`0` 表示不过期 |
| `TRANSLATE_SKIP_ASCII` | `1` | 拉丁文本视为英文直接放行 |
| `TRANSLATE_LATIN` | `auto` | `auto \| always \| never`；`always` 强制翻译拉丁文本 |
| `TRANSLATE_CONFIG` | 见上 | 指定配置文件路径 |
| `TRANSLATE_STATS` | `0` | `1` 时记录延迟/token/缓存统计 |
| `TRANSLATE_STATS_FILE` | `~/.cache/claude-translate/stats.tsv` | 统计文件（`0600`） |
| `TRANSLATE_DEBUG` | `0` | `1` 时向 stderr 输出诊断 |

`TRANSLATE_FORCE`（测试用）可强制翻译 ASCII 输入。

### 后端选择

`TRANSLATE_BACKEND=auto` 时：

1. 设置了 `ANTHROPIC_AUTH_TOKEN` / `ANTHROPIC_API_KEY` → `api`
2. 设置了 `TRANSLATE_GOOGLE_API_KEY`（或 `GOOGLE_TRANSLATE_API_KEY`）→ `google`
3. 设置了 `TRANSLATE_AZURE_KEY`（或 `AZURE_TRANSLATOR_KEY`）→ `azure`
4. `TRANSLATE_AMAZON_AUTO=1` 且存在 AWS 凭证 → `amazon`
5. 否则存在 `claude` CLI → `claude`
6. 否则 `none`（输出 `TRANSLATE_FAILED`）

`AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` 常因其他用途存在，因此 `amazon` 默认不参与 `auto`；请显式使用 `--backend amazon` 或设置 `TRANSLATE_AMAZON_AUTO=1`。

### `api` 后端

- 端点：`POST {ANTHROPIC_BASE_URL}/v1/messages`，默认 `https://api.anthropic.com`
- 默认模型：`claude-haiku-4-5`；`ANTHROPIC_DEFAULT_HAIKU_MODEL` 或 `TRANSLATE_MODEL` 可覆盖
- 鉴权：`ANTHROPIC_API_KEY` → `x-api-key`；`ANTHROPIC_AUTH_TOKEN` → `Bearer`（`sk-ant-` 开头按 key 处理）
- 请求体不发送 `temperature`，避免部分模型 400
- 响应拼接 `content[].text`；空响应视为失败

### `claude` 后端

```bash
timeout "$TRANSLATE_TIMEOUT" claude -p "$text" --tools "" --append-system-prompt "..."
```

`--tools ""` 禁用嵌套会话的全部工具，避免触及项目文件；该后端启动较慢并消耗会话额度，仅在无 API key 时使用。

### 状态检查

用 `translate.sh --status`（Codex 中可用 `$translate status`，Claude Code 中可用 `/translate status`）查看 Haiku/Anthropic、Google、Azure、Amazon 的配置和端点连通性：

```bash
bash scripts/translate.sh --status
```

输出示例：

```text
translate status
config file: /home/me/.config/claude-translate/config (missing)
target:      English
backend:     auto -> claude

api / haiku
  configured:   no
  endpoint:     https://api.anthropic.com/v1/messages
  model:        claude-haiku-4-5
  connectivity: reachable (HTTP 405, 0.18s)
...
```

- 状态检查只对端点做 GET 可达性探测，不发送提示词，也不产生翻译请求；
- 密钥只显示 `configured: yes/no`，不会输出明文；
- `HTTP 401/403` 表示网络可达，但凭据未配置或无权限；`unreachable (curl exit ...)` 才表示 DNS/TLS/连接失败；
- `TRANSLATE_STATUS_TIMEOUT` 控制每个探测的超时，默认 5 秒。

### `google` 后端

Google Cloud Translation（Basic/v2），API key 鉴权：

```bash
TRANSLATE_GOOGLE_API_KEY=... translate.sh --backend google "你好"
```

- 端点：`POST {TRANSLATE_GOOGLE_ENDPOINT}/language/translate/v2`，默认 `https://translation.googleapis.com`
- 鉴权：`x-goog-api-key` 请求头（`TRANSLATE_GOOGLE_API_KEY` 或 `GOOGLE_TRANSLATE_API_KEY`）
- 源语言自动检测；`TRANSLATE_TO` 会映射为 Google 语言码（`Chinese` → `zh-CN`，`Japanese` → `ja` 等）
- 自动解码 `translatedText` 中的 HTML 实体

### `azure` 后端

Microsoft Azure Translator（v3）：

```bash
TRANSLATE_AZURE_KEY=... TRANSLATE_AZURE_REGION=eastus translate.sh --backend azure "你好"
```

- 端点：`POST {TRANSLATE_AZURE_ENDPOINT}/translate?api-version=3.0&to=<code>`，默认 `https://api.cognitive.microsofttranslator.com`
- 鉴权：`Ocp-Apim-Subscription-Key`；设置 `TRANSLATE_AZURE_REGION` 时附加 `Ocp-Apim-Subscription-Region`（多服务资源必填，单服务 Translator 资源可省略）
- 别名：`AZURE_TRANSLATOR_KEY`、`AZURE_TRANSLATOR_REGION`
- 源语言自动检测；`Chinese` 映射为 `zh-Hans`

### `amazon` 后端

Amazon Translate，使用 AWS Signature Version 4（由 `openssl` 计算；LibreSSL/macOS 下回退到 `perl` 的 `Digest::SHA`）：

```bash
AWS_ACCESS_KEY_ID=... AWS_SECRET_ACCESS_KEY=... \
  translate.sh --backend amazon "你好"
```

- 端点：`POST https://translate.<region>.amazonaws.com/`，目标 `AWSShineFrontendService_20170701.TranslateText`
- 凭证：`AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY`，可选 `AWS_SESSION_TOKEN`
- 区域：`TRANSLATE_AMAZON_REGION`，其次 `AWS_REGION` / `AWS_DEFAULT_REGION`，默认 `us-east-1`
- `TRANSLATE_AMAZON_ENDPOINT` 可覆盖端点（自建网关或测试）
- `SourceLanguageCode` 固定为 `auto`
- 需要 `translate:TranslateText` IAM 权限
- 单次请求最多 5,000 字节；未设置 `TRANSLATE_MAX_BYTES` 时脚本按 4,500 字节分块（Google 29,000，Azure 49,000）

### 机器翻译后端的代码保护

`google`、`azure`、`amazon` 后端会在请求前把围栏代码块替换为 `[[CT_CODE_n]]` 占位符，返回后逐字节还原。若服务改写了占位符或代码块，质量护栏会判定为 `TRANSLATE_FAILED`，不会返回被破坏的代码。

### 质量护栏

任一远程后端（`api`、`claude`、`google`、`azure`、`amazon`）返回后都会校验：

- 围栏代码块的数量与内容必须与原文逐字节一致；
- 译文不得仍以大段源语言为主（专有名词、引用除外）。

不满足时视为失败，走 `TRANSLATE_FAILED` + `ORIGINAL` 降级路径，不缓存劣化译文。

## 5. 缓存

- 键：`sha256(protocol_version | backend | model | target | text)`，更换后端/模型不会命中旧译文；
- 目录 `0700`、文件 `0600`（提示词可能含敏感信息）；
- 默认 7 天过期，过期后自动删除并重新翻译；
- `--no-cache` 或 `TRANSLATE_CACHE=0` 完全绕过；
- 命中时 `TRANSLATE_META` 中标记 `cached=1`。

## 6. 统计

`TRANSLATE_STATS=1` 时，每次翻译（成功或失败，含缓存命中）追加一行 TSV 到
`TRANSLATE_STATS_FILE`：

```text
# ts	result	backend	model	lang	target	bytes	cached	ms	in_tokens	out_tokens
```

- 不记录提示词原文或译文，只记录元数据；
- `api` 后端从响应 `usage` 提取 token，其余后端为 0；
- 文件权限 `0600`，目录 `0700`；
- 汇总：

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

## 7. 实验特性：本地重写代理

`proxy/translate_proxy.py` 是唯一能在 Codex 上保证"**模型只看到译文**"的方式：
它在 HTTP 层改写请求体，而不是依赖宿主的扩展点。

**代理是为 Codex 准备的**：OpenCode（`prompt` / `context` 钩子）和 Pi
（`input` 事件的 `{ action: "transform" }`）都能在插件里原生改写，Claude Code
也能用 command 模板做到；只有 Codex 需要绕到网络层。

- 同时支持 `POST /v1/responses`（Codex）与 `POST /v1/messages`（Claude Code）；
- 改写**所有** `role: "user"` 文本，包括历史，避免对话重发时早先几轮的中文泄漏；
- 英文与结构化块（`<environment_context>`、工具输出）原样保留；
- SSE 流式响应逐块转发，不缓冲；
- 翻译失败时回退原文，不会中断会话。

```bash
# Codex：~/.codex/config.toml
# [model_providers.translate_proxy]
# name = "translate proxy"
# base_url = "http://127.0.0.1:8788/v1"
# wire_api = "responses"
# requires_openai_auth = true
# model_provider = "translate_proxy"

# Codex：在当前终端启动代理并跟随译文日志
scripts/translate-proxy.sh --codex
codex            # 另开一个终端

# Claude Code
scripts/translate-proxy.sh --claude
ANTHROPIC_BASE_URL=http://127.0.0.1:8788 claude
```

`scripts/translate-proxy.sh` 会启动代理，并把每次翻译滚动显示出来：你能看到模型
实际收到的英文，而模型仍然看不到原文。记录写入
`${XDG_CACHE_HOME:-~/.cache}/prompt-translate/proxy-en.log`（`0600`，只含英文）；
设 `TRANSLATE_PROXY_LOG=0` 可关闭，或指定其它路径。加 `--no-follow` 则不跟随日志。

配置项：`TRANSLATE_PROXY_LISTEN`、`TRANSLATE_PROXY_UPSTREAM`、
`TRANSLATE_PROXY_SCRIPT`、`TRANSLATE_PROXY_TIMEOUT`、
`TRANSLATE_PROXY_REWRITE_ALL`（默认 `1`；设 `0` 只改写最新一条用户消息）、
`TRANSLATE_PROXY_LOG`（默认
`${XDG_CACHE_HOME:-~/.cache}/prompt-translate/proxy-en.log`，设 `0` 关闭）、
`TRANSLATE_PROXY_ECHO`（设 `1` 让模型复述收到的英文）、`TRANSLATE_PROXY_DEBUG`。

隐私：日志只记录英文译文（`0600`），不记录原文；不需要时设 `TRANSLATE_PROXY_LOG=0`。

完整设计、行为与限制见 [docs/proxy.md](docs/proxy.md)。不要将代理暴露到公网。

## 9. 排障

| 现象 | 处理 |
|---|---|
| `TRANSLATE_FAILED: no translation backend available` | 配置 API key / 各服务凭证，安装 `claude` CLI，或设置 `TRANSLATE_DEBUG=1` 查看原因 |
| API 返回 401/403 | 检查 key 与 `ANTHROPIC_AUTH_TOKEN` 类型；部分订阅 OAuth 不能直接调 API，改用 key 或 `claude` 后端 |
| Google 返回 403 / `PERMISSION_DENIED` | 在项目中启用 Cloud Translation API，并使用有权调用它的 API key |
| Azure 返回 401 | 检查 `TRANSLATE_AZURE_KEY`；多服务资源还需设置 `TRANSLATE_AZURE_REGION` |
| Amazon 返回 403 | 检查 IAM 用户是否有 `translate:TranslateText`、区域是否正确，以及服务器时钟是否准确（SigV4 允许少量偏差） |
| API 返回 404 | 模型名不存在；用 `TRANSLATE_MODEL` 指定网关支持的模型 |
| `jq: error while loading shared libraries` | 系统 jq 不可用；脚本会自动回退到 python3，无需处理 |
| 英文提示词仍被翻译 | 检查是否触发了 10% 非拉丁字符阈值，或用 `--detect` 查看判定 |
| 纯拉丁外语（德语等）未翻译 | 设 `TRANSLATE_LATIN=always` |
| 占位符未被替换 / 命令无输出 | 确认会话已重启；若 `disableSkillShellExecution` 开启，命令无法预执行 |
| 想看详细过程 | `TRANSLATE_DEBUG=1 translate.sh "你好"` |

## 10. 测试

```bash
bash tests/test-translate.sh          # 单元/契约/安装器/mock 后端测试
bash tests/test-adapters.sh           # OpenCode/Codex/Pi 适配器与统一安装器
bash tests/test-translate.sh --live   # 额外调用真实后端（需要可用凭据）
```

测试覆盖：协议、语言检测矩阵、特殊字符与 heredoc、缓存键/TTL/权限、配置优先级、输入完整性、长输入分块、安装器随机分隔符与路径改写、卸载/`--purge`、跨平台（CRLF 检出、反斜杠路径拒绝、PowerShell 安装器）、本地 HTTP mock（正常/空/401/429/500/慢响应/非 JSON/质量护栏）、统计记录与汇总、自动翻译 hook、插件清单校验、代理改写（Messages/Responses 双协议、历史改写、SSE 透传、失败回退）。

静态检查与 CI：

```bash
shellcheck scripts/translate.sh scripts/on-prompt-submit.sh scripts/install-target.sh install.sh tests/test-translate.sh tests/test-adapters.sh
```

CI 配置见 `.github/workflows/ci.yml`：`lint` 任务在 Ubuntu 上跑 shellcheck + 语法检查 + 插件校验；
`test` 任务在 Ubuntu 与 macOS 上跑完整测试套件（macOS 覆盖 bash 3.2、无 `sha256sum`、LibreSSL 三条路径）；
`windows` 任务在 Git Bash 下跑语法检查、可移植行为子集，以及 bash 与 PowerShell 两个安装器的冒烟测试。


