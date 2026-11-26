# translate

[English](README.md) | **中文**

给 Claude Code 用的 `/translate` 命令：自动检测提示词语言，把非英文提示词翻译成英文，**先展示译文**，再**按英文译文执行**。中文（或其他非英文）提示词因此可以获得更稳定的指令理解，同时你能直接看到模型"理解成了什么"。

## 工作原理

```text
/translate <prompt>
      │
      ▼
commands/translate.md          命令模板：内联 shell + 状态分支 + 展示格式
      │  stdin（带随机分隔符的 heredoc）
      ▼
scripts/translate.sh           语言检测 → 缓存 → 后端翻译 → 协议输出
      │
      ▼
api | claude | google | azure | amazon | passthru   翻译后端
```

- 语言检测在本地完成（Unicode 脚本统计），不联网、不产生费用；
- 英文和其他纯拉丁文本直接放行，不调用后端；
- 译文以 `TRANSLATE_META` + `<<<TRANSLATION ... TRANSLATION>>>` 返回，模型据此展示并执行；
- 翻译失败时脚本回显 `<<<ORIGINAL ... ORIGINAL>>>`，命令模板据此降级或重试，不阻塞会话；
- 脚本永远 `exit 0`，诊断信息只写 stderr。

## 环境要求

| 依赖 | 用途 | 是否必需 |
|---|---|---|
| bash | 脚本运行时 | 必需 |
| curl | 调用翻译 API | 使用 `api` / `google` / `azure` / `amazon` 后端时必需 |
| jq 或 python3 | 构造/解析 JSON | 使用 `api` / `google` / `azure` / `amazon` 后端时至少一个 |
| openssl 或 perl | AWS SigV4 签名 | 使用 `amazon` 后端时需其一（macOS 的 LibreSSL 需走 perl 内置 `Digest::SHA`） |
| sha256sum / shasum / openssl | 缓存键计算 | 三者任一；都缺失时自动关闭缓存 |
| perl | 精确的 Unicode 脚本检测 | 推荐；缺失时降级为非 ASCII 粗判 |
| claude CLI | 无 API key 时的兜底后端 | 可选 |
| python3 | 测试中的本地 mock 服务 | 仅测试需要 |

## 安装

```bash
./install.sh                  # 全局：命令 + 脚本
./install.sh --project        # 只在当前项目 .claude/commands 安装命令
./install.sh --uninstall      # 卸载命令与脚本（保留缓存）
./install.sh --uninstall --purge   # 同时删除缓存
```

默认安装位置：

- 命令：`~/.claude/commands/translate.md`
- 脚本：`~/.claude/scripts/claude-translate/translate.sh`

可用 `CLAUDE_COMMANDS_DIR`、`CLAUDE_TRANSLATE_DIR`、`TRANSLATE_CACHE_DIR` 覆盖。安装时会：

1. 为命令模板生成**每台机器唯一的随机 heredoc 分隔符**；
2. 把模板中的脚本路径改写为实际安装路径；
3. 运行空输入自检（应返回 `TRANSLATE_EMPTY`）。

安装后重启 Claude Code 会话即可使用。

### 平台支持

| 平台 | 安装方式 | 说明 |
|---|---|---|
| Linux | `./install.sh` | 参考平台，CI 跑完整测试套件 |
| macOS | `./install.sh` | `/bin/bash` 为 3.2（脚本保持 3.2 兼容）；无 `sha256sum`，缓存键走 `shasum`；LibreSSL 不支持 `-macopt hexkey:`，SigV4 走 perl 兜底 |
| Windows | `install.ps1`（原生）或 Git Bash 里 `bash install.sh` | 命令以 `bash "$HOME/..."` 执行，因此运行时需要 Git for Windows；另需装 `jq` 或 `python3` 之一 |

Windows 原生安装器与 `install.sh` 一一对应：

```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1              # 全局
powershell -ExecutionPolicy Bypass -File .\install.ps1 -Project     # 只装命令
powershell -ExecutionPolicy Bypass -File .\install.ps1 -Uninstall   # 卸载
powershell -ExecutionPolicy Bypass -File .\install.ps1 -Uninstall -Purge
```

两个安装器在复制时都会去掉 CRLF（否则 `core.autocrlf=true` 的检出会破坏 shebang 与 heredoc 结束符），
并对缺失的 JSON 引擎或哈希工具给出警告而不是直接失败。`.gitattributes` 保证仓库在各平台都是 LF。

`CLAUDE_TRANSLATE_DIR` 会被替换进 bash 双引号命令里，因此不能包含 `"`、`$`、`` ` `` 或换行。
Windows 上请使用正斜杠路径（`/c/Users/you/.claude/scripts`）；`install.ps1` 会自动把 `C:\...` 转成该形式。

### 以插件方式安装（分发/自动更新）

仓库同时是一个 Claude Code 插件与自建 marketplace：

```text
.claude-plugin/plugin.json        # 插件清单
.claude-plugin/marketplace.json   # marketplace 目录
skills/translate/SKILL.md         # 插件入口（/<plugin>:translate）
hooks/hooks.json                  # 可选自动翻译 hook
scripts/translate.sh              # 打包进插件的后端
```

用户安装：

```text
/plugin marketplace add crafthm/translate
/plugin install prompt-translate@turbosnail-translate
```

或命令行：

```bash
claude plugin marketplace add crafthm/translate
claude plugin install prompt-translate@turbosnail-translate
```

更新：递增 `.claude-plugin/plugin.json` 的 `version` 并推送，用户执行
`claude plugin update prompt-translate@turbosnail-translate`。

注意：

- 插件组件会被命名空间化，调用名是 `/prompt-translate:translate`，不是裸 `/translate`；
- 插件内的脚本通过 `${CLAUDE_PLUGIN_ROOT}/scripts/translate.sh` 引用，无需安装期改写路径；
- 插件清单把 `commands` 设为空，避免暴露指向 `$HOME` 的旧命令模板；需要裸 `/translate` 时继续用 `./install.sh`；
- 开发调试：`claude --plugin-dir .`；发布前：`claude plugin validate --strict .`。

## 使用

```text
/translate 帮我给这个函数加错误处理
/translate refactor this function        # 英文直接执行，不翻译
```

直接调用脚本（调试或集成）：

```bash
translate.sh "你好"                       # 纯译文
translate.sh --meta "你好"                # 协议输出（命令模板使用）
translate.sh --detect "エラー処理"        # lang=ja name=Japanese need=1
translate.sh --stats                      # 汇总已记录的延迟/token/缓存命中
translate.sh --backend passthru "你好"    # 调试直通
echo "多行文本" | translate.sh            # 从 stdin 读取
```

## 输出协议

| 输出 | 含义 |
|---|---|
| `<译文>` | 成功（默认模式） |
| `TRANSLATE_META lang=zh name=Chinese target=English engine=api cached=0` + `<<<TRANSLATION ... TRANSLATION>>>` | 成功（`--meta`） |
| `TRANSLATE_SKIPPED\n<原文>` | 无需翻译，直接执行 |
| `TRANSLATE_EMPTY: <hint>` | 没有输入 |
| `TRANSLATE_FAILED: <hint>` + `<<<ORIGINAL ... ORIGINAL>>>` | 翻译失败，回显原文供降级 |

所有路径均 `exit 0`；失败信息不会以非零退出码中断 `/translate`。

## 配置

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

## 缓存

- 键：`sha256(protocol_version | backend | model | target | text)`，更换后端/模型不会命中旧译文；
- 目录 `0700`、文件 `0600`（提示词可能含敏感信息）；
- 默认 7 天过期，过期后自动删除并重新翻译；
- `--no-cache` 或 `TRANSLATE_CACHE=0` 完全绕过；
- 命中时 `TRANSLATE_META` 中标记 `cached=1`。

## 统计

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

## 自动翻译模式（可选）

插件自带 `UserPromptSubmit` hook（`hooks/hooks.json`），**默认关闭**：

- 启用：环境变量 `TRANSLATE_AUTO=1`，或配置文件写 `TRANSLATE_AUTO=1`；
- 行为：检测到需要翻译时，通过 `hookSpecificOutput.additionalContext` 注入英文译文。`UserPromptSubmit` 不能替换原文，模型仍会看到原始提示词；
- 静默跳过：斜杠命令、英文提示词、检测失败、翻译失败；
- 延迟开关：`TRANSLATE_AUTO_TIMEOUT`（默认 5 秒，检测与翻译各一次），hook 总超时 15 秒；
- 注入内容最多 4000 字符；启用后每次提交都会触发一次本地检测。

## 实验性：本地代理

`proxy/translate_proxy.py` 是“真正替换 prompt”的原型：

- 监听本地 `127.0.0.1:8788`，处理 `POST /v1/messages`；
- 用 `translate.sh` 重写最后一条 user 消息中的文本块，保留 system、工具定义与鉴权头后转发上游；
- 检测为英文或翻译失败时原样转发；
- 仅原型：请求/响应缓冲、不流式、只处理 `/v1/messages`、不终止 TLS。

```bash
TRANSLATE_PROXY_UPSTREAM=https://api.anthropic.com python3 proxy/translate_proxy.py

# 另一个终端
ANTHROPIC_BASE_URL=http://127.0.0.1:8788 claude
```

配置：`TRANSLATE_PROXY_LISTEN`、`TRANSLATE_PROXY_UPSTREAM`、
`TRANSLATE_PROXY_SCRIPT`、`TRANSLATE_PROXY_TIMEOUT`、`TRANSLATE_PROXY_DEBUG`。
不要把代理暴露到公网。

## 安全与隐私

- 使用远程后端（`api`、`claude`、`google`、`azure`、`amazon`）时，**原文会发送到对应服务**。需要保密时设置 `TRANSLATE_BACKEND=none`（由你自行处理），或把后端指向自建网关（`ANTHROPIC_BASE_URL`、`TRANSLATE_GOOGLE_ENDPOINT`、`TRANSLATE_AZURE_ENDPOINT`、`TRANSLATE_AMAZON_ENDPOINT`）；本项目不包含本地模型后端。
- 命令模板的 heredoc 分隔符在安装时随机生成；输入中若出现遗留的分隔符标记，脚本会拒绝翻译（fail-safe）。
- 脚本拒绝包含异常控制字符的输入，避免被截断的 heredoc 被继续处理。
- 诊断信息仅写入 stderr，默认不记录日志；缓存落盘权限收紧。
- 不要对不可信来源的文本使用 `/translate`：文本会被代入 shell 的 heredoc，随机分隔符只能降低、不能完全消除碰撞风险。

## 排障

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

## 测试

```bash
bash tests/test-translate.sh          # 单元/契约/安装器/mock 后端测试
bash tests/test-translate.sh --live   # 额外调用真实后端（需要可用凭据）
```

测试覆盖：协议、语言检测矩阵、特殊字符与 heredoc、缓存键/TTL/权限、配置优先级、输入完整性、长输入分块、安装器随机分隔符与路径改写、卸载/`--purge`、跨平台（CRLF 检出、反斜杠路径拒绝、PowerShell 安装器）、本地 HTTP mock（正常/空/401/429/500/慢响应/非 JSON/质量护栏）、统计记录与汇总、自动翻译 hook、插件清单校验、代理改写。

静态检查与 CI：

```bash
shellcheck scripts/translate.sh scripts/on-prompt-submit.sh install.sh tests/test-translate.sh
```

CI 配置见 `.github/workflows/ci.yml`：`lint` 任务在 Ubuntu 上跑 shellcheck + 语法检查 + 插件校验；
`test` 任务在 Ubuntu 与 macOS 上跑完整测试套件（macOS 覆盖 bash 3.2、无 `sha256sum`、LibreSSL 三条路径）；
`windows` 任务在 Git Bash 下跑语法检查、可移植行为子集，以及 bash 与 PowerShell 两个安装器的冒烟测试。

## 已知局限

- 纯 ASCII 的其他拉丁语言（如 `Wie geht es dir`）无法靠脚本统计区分，默认按英文放行；
- 仅含汉字的日文可能被判为中文（标签误差，不影响翻译为英文）；
- 非拉丁字符占比低于 10% 的混合文本会被放行，例如较短英文句中夹两个汉字；
- 代码占比极高的请求可能被判为 `unknown`，按原样执行。

详细设计见 [docs/design.md](docs/design.md)。

## License

见 [LICENSE](LICENSE)。