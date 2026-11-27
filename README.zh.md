# translate

[English](README.md) | **中文**

## 项目简介

面向 Claude Code、Codex、OpenCode、Pi 的提示词翻译插件。它会自动检测提示词语言并翻译提示词，并将翻译后的提示发给大模型。


### 工作原理

```text
/translate <prompt>
      │
      ▼
command / skill / hook 适配器  薄封装：内联 shell、状态分支、展示格式
      │  stdin（带随机分隔符的 heredoc）
      ▼
scripts/translate.sh           语言检测 → 缓存 → 后端翻译 → 协议输出
      │
      ▼
api | claude | google | azure | amazon | passthru   翻译后端
```

## 使用

### 命令

```text
/translate 帮我给这个函数加错误处理
/translate refactor this function   # 英文直接执行，不翻译
```

插件安装也会在首次会话时自动生成裸命令 `/translate <提示词>`
（`~/.claude/commands/translate.md`）。裸目录安装和 OpenCode 直接使用 `/translate`。


### Hook

插件自带 `UserPromptSubmit` hook（`hooks/hooks.json`），**默认关闭**：

- 启用：环境变量 `TRANSLATE_AUTO=1`，或配置文件写 `TRANSLATE_AUTO=1`；
- 行为：检测到需要翻译时，通过 `hookSpecificOutput.additionalContext` 注入英文译文。`UserPromptSubmit` 不能替换原文，模型仍会看到原始提示词；
- 静默跳过：斜杠命令、英文提示词、检测失败、翻译失败；
- 延迟开关：`TRANSLATE_AUTO_TIMEOUT`（默认 5 秒，检测与翻译各一次），hook 总超时 15 秒；
- 注入内容最多 4000 字符；启用后每次提交都会触发一次本地检测。

OpenCode 与 Pi 的 hook 需要各自的插件/扩展宿主；共享脚本位于
`${XDG_DATA_HOME:-$HOME/.local/share}/prompt-translate/on-prompt-submit.sh`。

### Skill 用法

通用 skill 名称是 `translate-prompt`。当宿主不能用内联 shell 执行命令时使用它：

- Claude Code 插件：调用 `/prompt:translate`；插件 skill 设置了
  `disable-model-invocation: true`，只在你显式请求时运行；
- Codex 插件：让模型使用 `translate-prompt` skill；模型会定位插件根目录，并通过 shell 工具执行
  `scripts/translate.sh`；
- 裸目录或通用安装：`~/.claude/skills/translate-prompt/SKILL.md`、
  `~/.codex/skills/translate-prompt/SKILL.md`、
  `~/.config/opencode/skills/translate-prompt/SKILL.md` 或
  `~/.agents/skills/translate-prompt/SKILL.md`。

Skill 不能在模型看到提示词之前预执行。在 Codex 与 Pi 上，翻译发生在模型调用 shell 工具时；
如果需要在执行前拿到译文，请使用 command 或 hook。

### 输出协议

| 输出 | 含义 |
|---|---|
| `<译文>` | 成功（默认模式） |
| `TRANSLATE_META lang=zh name=Chinese target=English engine=api cached=0` + `<<<TRANSLATION ... TRANSLATION>>>` | 成功（`--meta`） |
| `TRANSLATE_SKIPPED\n<原文>` | 无需翻译，直接执行 |
| `TRANSLATE_EMPTY: <hint>` | 没有输入 |
| `TRANSLATE_FAILED: <hint>` + `<<<ORIGINAL ... ORIGINAL>>>` | 翻译失败，回显原文供降级 |

所有路径均 `exit 0`；失败信息不会以非零退出码中断 `/translate`。



## 安装

推荐用宿主 agent 的插件市场安装。插件已经把 skill、hook 和 `scripts/translate.sh` 打包在一起，
不需要先运行 `install.sh`，也不需要在安装期改写脚本路径。

### Claude Code

```text
/plugin marketplace add crafthm/translate
/plugin install prompt@turbosnail-translate
```

或在 shell 中：

```bash
claude plugin marketplace add crafthm/translate
claude plugin install prompt@turbosnail-translate
```

安装后可用 `/prompt:translate`。`UserPromptSubmit` hook 默认关闭，需要时在环境变量或
`~/.config/claude-translate/config` 中设置 `TRANSLATE_AUTO=1` 开启。更新用
`claude plugin update prompt@turbosnail-translate`。

首次会话时，`SessionStart` hook 会自动写入裸命令 `~/.claude/commands/translate.md`，
不会覆盖已存在的同名文件；如果只想用带命名空间的 `/prompt:translate`，删除该文件即可。

### Codex CLI

```bash
codex plugin marketplace add /translate
codex plugin add prompt@turbosnail-translate
```

`codex plugin list` 可查看已安装插件，`codex plugin remove
prompt@turbosnail-translate` 可卸载。插件包含 `translate-prompt` skill 和同一个可选 hook。
Codex 没有 command 内联 shell 的预执行能力，因此 skill 会要求模型通过 shell 工具调用翻译脚本。

### OpenCode 与 Pi

OpenCode 和 Pi 目前没有本项目的插件市场入口，直接安装薄适配器：

```bash
bash scripts/install-target.sh --target opencode
bash scripts/install-target.sh --target pi
```


### 脚本安装

如果不想用插件市场，需要把命令文件直接放到目录里：

```bash
bash scripts/install-target.sh --target claude   # ~/.claude/commands + ~/.claude/skills
bash scripts/install-target.sh --target all      # 所有适配器
bash scripts/install-target.sh --target all --uninstall
```
。


## 支持的翻译接口与调用方式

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

测试覆盖：协议、语言检测矩阵、特殊字符与 heredoc、缓存键/TTL/权限、配置优先级、输入完整性、长输入分块、安装器随机分隔符与路径改写、卸载/`--purge`、跨平台（CRLF 检出、反斜杠路径拒绝、PowerShell 安装器）、本地 HTTP mock（正常/空/401/429/500/慢响应/非 JSON/质量护栏）、统计记录与汇总、自动翻译 hook、插件清单校验、代理改写。

静态检查与 CI：

```bash
shellcheck scripts/translate.sh scripts/on-prompt-submit.sh scripts/install-target.sh install.sh tests/test-translate.sh tests/test-adapters.sh
```

CI 配置见 `.github/workflows/ci.yml`：`lint` 任务在 Ubuntu 上跑 shellcheck + 语法检查 + 插件校验；
`test` 任务在 Ubuntu 与 macOS 上跑完整测试套件（macOS 覆盖 bash 3.2、无 `sha256sum`、LibreSSL 三条路径）；
`windows` 任务在 Git Bash 下跑语法检查、可移植行为子集，以及 bash 与 PowerShell 两个安装器的冒烟测试。


