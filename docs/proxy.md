# 本地重写代理：让模型只看到译文

`proxy/translate_proxy.py` 是 `docs/design.md` 中 Phase 3 / 路径 C 的实现。
它不依赖宿主的扩展点，而是在 HTTP 层改写请求体：**用户在客户端输入中文，
发往模型的请求里只有英文**。

## 适用范围

**代理是为 Codex 准备的，其它宿主不需要它：**

| 宿主 | 用代理吗 | 应该怎么做 |
|---|---|---|
| Codex | **必须** | 没有请求前改写钩子，只能走代理 |
| Claude Code | 可选 | 平时用 command（内联 shell）；只有在需要"字面替换"时才用代理 |
| OpenCode | 不需要 | 插件 `prompt` / `context` 钩子直接改消息 |
| Pi | 不需要 | `input` 事件 `{ action: "transform" }` 直接改文本 |

下面保留 `--claude` 只是为了 Claude Code 的严格模式；OpenCode / Pi 的适配应该写在各自的插件里，不要绕到网络层。

## 为什么 Codex 需要它

| 宿主 | 能否在请求发出前改写提示词 | 原因 |
|---|---|---|
| Claude Code | 部分可以 | command 模板支持 `` !`cmd` ``，在渲染阶段执行 |
| OpenCode | 可以 | 插件钩子暴露可变的 prompt / 请求 messages |
| Pi | 可以 | `input` 事件支持 `{ action: "transform", text }` |
| Codex | **不能** | 命令模板不执行内联 shell；hook 只能追加 context；skill 在模型读完之后才运行 |

Codex 的缺口不在"能不能跑 shell"，而在**没有"请求发出前改写用户消息"的钩子**。
所以这一层只能放到 Codex 之外——也就是网络出口。

## 启动

推荐用启动脚本，它同时启动代理并跟随译文日志：

```bash
scripts/translate-proxy.sh --codex    # 主路径：Codex，上游 https://api.openai.com
scripts/translate-proxy.sh --claude   # 可选：Claude Code 需要严格替换时，上游 https://api.anthropic.com
```

Ctrl-C 会同时停掉代理和 `tail`。不想跟随日志就加 `--no-follow`。也可以直接跑：

```bash
TRANSLATE_PROXY_UPSTREAM=https://api.openai.com python3 proxy/translate_proxy.py
```

健康检查：

```bash
curl -s http://127.0.0.1:8788/healthz   # ok
```

## Codex CLI 配置

写入 `~/.codex/config.toml`：

```toml
model_provider = "translate_proxy"

[model_providers.translate_proxy]
name = "translate proxy"
base_url = "http://127.0.0.1:8788/v1"
wire_api = "responses"

# 继续使用 ChatGPT 登录态（推荐）
requires_openai_auth = true

# 或者改用 API key：
# env_key = "OPENAI_API_KEY"
```

然后正常启动 `codex`。所有 `/v1/responses` 请求都会经过代理：

- `input` 字符串 → 直接翻译；
- `input` 数组 → 翻译其中**所有** `role: "user"` 的 `input_text`（历史也翻译，
  否则早先几轮的中文仍会随历史重发而泄漏）；
- `instructions`、`tools`、图片、`function_call_output` 一律不动；
- `<environment_context>` 等结构化块跳过。

流式响应（SSE）逐块转发，不缓冲。

## Claude Code 配置

```bash
TRANSLATE_PROXY_UPSTREAM=https://api.anthropic.com python3 proxy/translate_proxy.py
```

```bash
ANTHROPIC_BASE_URL=http://127.0.0.1:8788 claude
```

代理同时兼容 `POST /v1/messages`：改写 `messages[].content` 中的 `text` 块。

## 配置项

| 变量 | 默认 | 说明 |
|---|---|---|
| `TRANSLATE_PROXY_LISTEN` | `127.0.0.1:8788` | 监听地址 |
| `TRANSLATE_PROXY_UPSTREAM` | `https://api.anthropic.com` | 上游，`scheme://host[:port][/base]` |
| `TRANSLATE_PROXY_SCRIPT` | `../scripts/translate.sh` | 翻译脚本 |
| `TRANSLATE_PROXY_TIMEOUT` | `25` | 单次翻译超时（秒） |
| `TRANSLATE_PROXY_REWRITE_ALL` | `1` | `0` 时只改写最后一条用户消息 |
| `TRANSLATE_PROXY_ECHO` | `0` | `1` 时要求模型在回复开头复述它收到的英文 |
| `TRANSLATE_PROXY_LOG` | `$XDG_CACHE_HOME/prompt-translate/proxy-en.log` | 追加英文译文的路径（每行一条，不写原文）；`0` 关闭 |
| `TRANSLATE_PROXY_DEBUG` | `0` | `1` 时输出改写/转发日志（不含正文） |

## 既展示译文，又只发英文

默认的代理模式是"透明"的：模型只收到英文，但你也看不到译文。
想同时满足"人看得见、模型只看英文"，有三种做法：

### 方式 1：让模型复述（一步，推荐）

```bash
TRANSLATE_PROXY_ECHO=1 TRANSLATE_PROXY_UPSTREAM=https://api.openai.com \
  python3 proxy/translate_proxy.py
```

代理会在 `instructions` 末尾追加一条指令，要求模型回复的第一行是：

```text
🌐 Add error handling to this function
```

于是你看到的就是模型实际收到的英文。中文仍然没有进入请求。
代价：每次回复多一行输出和少量 token；模型偶尔可能改写措辞，不能当作逐字校验。

### 方式 2：旁路日志（默认，零模型成本）

译文日志默认开启，直接启动即可：

```bash
scripts/translate-proxy.sh --codex
```

脚本会启动代理并在当前终端跟随日志，每次翻译输出一行：

```text
2026-11-28T12:43:54	Add error handling to this function
```

日志写入 `${XDG_CACHE_HOME:-~/.cache}/prompt-translate/proxy-en.log`（`0600`，
只写英文译文，不写原文）。TUI 不受影响，也没有额外的模型调用。
想换位置就设 `TRANSLATE_PROXY_LOG=/path/to/file`，想关掉就设 `TRANSLATE_PROXY_LOG=0`。
也可以自己分屏：

```bash
tail -f ~/.cache/prompt-translate/proxy-en.log
```

### 方式 3：`!` + 剪贴板（两步，不用代理）

```bash
!bash scripts/translate.sh < <(xclip -o -selection clipboard)
```

译文作为 shell cell 显示在会话里，且**命令行不含中文**（否则命令串本身会把中文带进历史）。
看到译文后再发一句 `Execute the English translation above.`

### 对比

| 方式 | 展示位置 | 中文进模型 | 步数 | 额外成本 |
|---|---|---|---|---|
| 代理 + `LOG`（默认） | 旁路终端 | ❌ | 1 | 无 |
| 代理 + `ECHO` | 模型回复首行 | ❌ | 1 | 少量 token |
| 代理（`LOG=0`） | 无 | ❌ | 1 | 无 |
| `!` + 剪贴板 | 会话 shell cell | ❌ | 2 | 无 |

## 行为与降级

- 先跑 `translate.sh --detect`，`need=0` 的文本原样保留，避免无谓调用；
- 翻译失败、超时、脚本缺失 → **保留原文转发**，只记 stderr，绝不让会话失败；
- 进程内 LRU 缓存（512 条）+ `translate.sh` 自带磁盘缓存，历史重译基本零成本；
- 默认把英文译文追加到私有日志（`0600`），便于核对模型输入；`TRANSLATE_PROXY_LOG=0` 可关闭；
- 请求体支持 `identity` / `gzip` / `deflate`；未知编码直接透传不改写；
- 上游非 2xx、连接失败 → 原样返回或 502，不吞错误。

## 限制

- 只改写**用户文本**。`instructions`、system prompt、工具描述不翻译；
- 无法翻译图片里的文字；
- 若客户端把历史压缩成摘要（compaction），摘要来自已翻译的英文，属于预期行为；
- 代理是本地开发工具：默认只监听回环地址，不做过期时间的 TLS，**不要直接暴露到公网**；
- 需要自行处理上游鉴权头透传（默认原样转发，不落盘、不记录）。

## 验证

```bash
bash tests/test-proxy.sh
```

覆盖：Messages/Responses 改写、英文与结构化块跳过、历史改写与 `REWRITE_ALL=0`、
SSE 逐块转发、Authorization 透传、翻译失败回退原文。
