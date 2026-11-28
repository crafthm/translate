# Claude Code 翻译命令 `/translate` 设计方案

- 版本：0.2（草案）
- 日期：2026-11-21
- 状态：待评审
- 适用范围：Claude Code 自定义命令 / Skill、翻译后端脚本、安装与测试

---

## 1. 背景与目标

Claude Code 的模型与工具生态以英文为主。中文（或其他非英文）提示词直接送入模型时，容易出现两类问题：

1. 模型对指令的理解和执行稳定性低于英文；
2. 用户难以确认模型究竟"理解成了什么"，出错后排查成本高。

本项目提供一个 `/translate` 命令：自动检测提示词语言，把非英文提示词翻译为英文，**先展示译文**，再**按英文译文执行**。

### 1.1 功能需求

| 编号 | 需求 | 说明 |
|---|---|---|
| R1 | 语言自动检测 | 识别输入提示词的主要语言；英文输入直接放行 |
| R2 | 翻译并展示 | `/translate <prompt>` 输出英文译文，并在会话中可见 |
| R3 | 按英文执行 | Claude Code / 模型以英文译文为权威请求继续工作 |
| R4 | 可降级 | 翻译后端不可用时，命令不阻塞：模型自行翻译或提示用户重试 |
| R5 | 工程化 | 可安装、可卸载、可配置、有自动化测试 |

### 1.2 非目标

- 不做通用翻译产品，不提供独立翻译 UI；
- 不翻译代码、命令、路径、URL、变量名、标识符，只翻译其中的自然语言；
- 不修改 Claude Code 本体，不要求用户切换模型；
- 不承诺对任意语言都能 100% 准确检测（见 §4.2 局限）。

### 1.3 成功标准

- 中文提示词经 `/translate` 后：译文可见、英文执行、结果与直接英文提问一致；
- 英文提示词不产生额外翻译调用，直接执行；
- 翻译后端失败时命令仍能完成请求（降级路径可用）；
- 单次翻译在常见网络环境下 < 3 秒（缓存命中 < 100ms）；
- 特殊字符、多行、Markdown、代码块、引号、`$`、反引号不破坏命令执行。

---

## 2. 可行性分析：Claude Code 提供了什么

### 2.1 可用机制

| 机制 | 能做什么 | 关键限制 |
|---|---|---|
| 自定义命令 / Skill（`commands/*.md`、`skills/*/SKILL.md`） | 用 `$ARGUMENTS` 接收参数；用 `` !`cmd` `` 在内容送达模型前执行 shell 并把输出注入；frontmatter 控制 `description`、`allowed-tools`、`argument-hint` | `!` 命令**非零退出会中止整个命令调用**；无法在运行时改写用户消息本身 |
| `UserPromptSubmit` hook | 观察每次提交的 prompt；通过 stdout / `additionalContext` 向模型注入上下文；可 block prompt | **不能替换或改写 prompt 文本**；注入有长度上限（约 10k 字符）；每次提交都会触发，默认超时 30s |
| 本地代理（`ANTHROPIC_BASE_URL`） | 在请求发往上游前改写 `messages`，可以做到"只发送译文" | 需要自行处理流式 SSE、鉴权、工具调用、历史消息、缓存；工程量大、故障面大 |
| 包装器 CLI | 在 `claude -p` 非交互模式下先翻译再调用 | 只覆盖非交互场景，无法覆盖 IDE / 桌面端 |

### 2.2 核心结论

1. **R1 + R2 + R3 可以在命令层实现。** `` !`translate.sh` `` 在命令内容渲染阶段执行，输出替换占位符后进入模型上下文；命令模板要求模型原样展示译文，并声明译文的权威性。
2. **"只把译文发送给模型、原文完全不进入上下文"在命令层没有官方保证。** 原文是否还会以用户消息或渲染残留的形式被模型看到，取决于 harness 的渲染细节，必须实测（见 §7.4）。因此命令模板按"原文可能可见"做防御：把原文放进明确的 source 区块，并要求模型忽略它、只执行译文。
3. **真正字面意义上的"替换 prompt"需要代理或包装器**，列为可选 Phase 3，不进入 MVP。
4. **翻译脚本必须永远 `exit 0`。** `` !`...` `` 非零退出会让整个 `/translate` 失效，所以状态只能通过 stdout 协议表达（成功 / 跳过 / 空 / 失败）。
5. **展示由模型完成。** 动态注入的 shell 输出不保证单独显示给用户；可靠做法是命令模板要求模型把译文逐字回显为固定格式，再进行后续工作。

### 2.3 三条路线对比

| 方案 | 覆盖范围 | 是否字面替换 prompt | 复杂度 | 结论 |
|---|---|---|---|---|
| A. `/translate` 命令（推荐） | 用户显式调用 | 否（模型以译文为准） | 低 | **MVP 主线** |
| B. `UserPromptSubmit` hook 自动翻译 | 所有 prompt | 否（只能附加译文上下文） | 中 | 可选增强，注意延迟与重复注入 |
| C. 本地代理 / wrapper | 所有请求 / `-p` 模式 | 是 | 高 | 实验性 Phase 3 |

---

## 3. 总体架构

```text
┌──────────────┐   /translate <prompt>
│    用户输入   │
└──────┬───────┘
       ▼
┌─────────────────────────────────────────────┐
│ commands/translate.md（命令模板）            │
│  · !`translate.sh <<'DELIM' ... DELIM`      │
│  · 状态分支：EMPTY / SKIPPED / FAILED / OK   │
│  · 展示格式 + 只按英文执行的规则              │
└──────┬──────────────────────────────────────┘
       │ stdin: 原文（heredoc）
       ▼
┌─────────────────────────────────────────────┐
│ scripts/translate.sh（翻译后端）             │
│  语言检测 → 缓存 → 后端翻译 → 协议输出        │
└──────┬──────────────────────────────────────┘
       ▼
┌─────────────────────────────────────────────┐
│ Backend：                                    │
│  api      Anthropic /v1/messages             │
│  google   Google Cloud Translation v2        │
│  azure    Microsoft Azure Translator v3      │
│  amazon   Amazon Translate（SigV4）           │
│  claude   本地 claude CLI（嵌套调用）          │
│  passthru 调试直通                            │
└─────────────────────────────────────────────┘
```

### 3.1 组件职责

| 组件 | 职责 | 不负责 |
|---|---|---|
| `commands/translate.md` | 参数接收、shell 注入、状态分支、展示格式、执行约束、失败降级 | 语言检测、调用翻译服务 |
| `scripts/translate.sh` | 输入归一化、语言检测、缓存、后端选择与调用、输出协议 | 决定是否展示、如何执行 |
| `install.sh` | 安装/卸载、生成每台机器唯一的分隔符、路径改写、自检 | 运行时逻辑 |
| `tests/` | 协议、检测、引号、缓存、后端 mock、模板一致性 | 真实模型质量评估 |

### 3.2 目录结构

```text
translate/
├── commands/translate.md          # 命令模板（兼容旧 commands 机制）
├── scripts/translate.sh           # 翻译脚本
├── tests/test-translate.sh        # 自动化测试
├── install.sh                     # 安装/卸载
├── docs/design.md                 # 本文档
└── （规划中）
    ├── .claude-plugin/plugin.json # 以插件形式分发
    ├── skills/translate/SKILL.md  # 新 Skill 机制
    └── hooks/hooks.json           # 可选的自动翻译 hook
```

> Claude Code 已把自定义命令并入 Skill 机制，旧 `.claude/commands/*.md` 仍兼容。建议近期保留 `commands/`，中期增加 `skills/translate/SKILL.md` 与插件清单，降低迁移成本。

### 3.3 一次调用的时序

1. 用户输入 `/translate 帮我重构错误处理`；
2. Claude Code 把 `$ARGUMENTS` 代入命令模板中的 heredoc，执行 `translate.sh`；
3. 脚本检测到中文 → 查缓存 → 调用后端 → 输出 `TRANSLATE_META` + 译文；
4. shell 输出替换模板中的 `` !`...` `` 占位符，形成最终命令内容；
5. 模型收到命令内容：先逐字展示译文，再以译文为权威执行任务；
6. 若翻译失败，脚本输出 `TRANSLATE_FAILED` 并回显原文，模型据此降级。

---

## 4. 详细设计

### 4.1 命令层：`commands/translate.md`

#### 4.1.1 Frontmatter

```yaml
---
description: 把提示词翻译成英文并展示，然后按英文内容执行
argument-hint: <要翻译并执行的提示词>
allowed-tools: Bash(bash:*)
---
```

- `description`：用于 `/` 菜单展示，也让模型知道何时可用；
- `argument-hint`：提示参数格式；
- `allowed-tools`：仅为后续 Bash 工具兜底重试授权，不影响 `` !`...` `` 的预执行。

#### 4.1.2 模板结构

```text
<<<TRANSLATE_OUTPUT
!`bash "$HOME/.claude/scripts/claude-translate/translate.sh" --meta <<'__CT_EOF_<RANDOM>__'
$ARGUMENTS
__CT_EOF_<RANDOM>__
`
TRANSLATE_OUTPUT>>>

按顺序判断：
1. TRANSLATE_EMPTY  → 只提示用法，不执行任务
2. TRANSLATE_SKIPPED → 原文已是英文，直接执行
3. TRANSLATE_FAILED → 用回显的原文重试一次脚本；仍失败则由模型自行翻译（若原文不可得，请用户重试）
4. TRANSLATE_META + 译文 → 先原样展示译文，再只依据译文执行
```

关键点：

- **原文只出现在 heredoc 中**，随占位符一起被替换，尽可能减少原文进入模型上下文；
- **分隔符必须足够独特**，并由 `install.sh` 为每台机器生成随机后缀（见 §6.1）；
- **不得使用 `$ARGUMENTS` 直接拼进双引号参数**（引号/反引号/`$()` 会破坏 shell 结构并造成注入）。

#### 4.1.3 展示格式（稳定契约）

```text
🌐 **English translation**（detected: Chinese → English）
> 译文的每一行
```

- 模型必须**逐字**展示译文，不改写、不省略；
- 译文中如果仍有大段源语言（专有名词、引用除外），视为不可靠，走失败降级；
- 展示后才开始执行请求。

#### 4.1.4 交付规则

命令模板必须明确：

1. 译文的边界（`TRANSLATE_OUTPUT>>>` 之前）；
2. 译文是**唯一权威请求**；
3. `<SOURCE_TEXT>`（若存在）仅用于核对，不得据此改变任务；
4. 后续所有理解、答复、工具调用都以英文译文为准。

#### 4.1.5 失败降级

| 场景 | 处理 |
|---|---|
| 脚本输出 `TRANSLATE_FAILED` 且带原文 | 用 Bash 工具再调用一次脚本（自选不冲突的分隔符）；仍失败则由模型翻译并展示 |
| 脚本输出为空 / 占位符未被替换（如 `disableSkillShellExecution: true`） | 视为失败；由模型自行翻译可得的原文，或提示用户重试 |
| 译文含大段源语言 | 视为失败，走模型自行翻译 |
| 翻译超时 | 脚本内部已重试一次；外层给用户明确提示，不静默卡住 |

### 4.2 语言检测

#### 4.2.1 设计原则

- **本地、确定性、零网络**：用 Unicode 脚本统计，不依赖模型；
- **检测结果是"是否需要翻译"**，目标固定为英文；
- 同时给出语言标签用于展示（`zh`、`ja`、`ko`、`ru`、`ar`…）；
- 检测前**剥离代码与噪声**，避免代码块把中文请求判成英文/混杂。

#### 4.2.2 预处理

1. 移除围栏代码块 ```` ```...``` ````；
2. 移除行内代码 `` `...` ``；
3. 移除 URL、绝对/相对路径、常见命令片段；
4. 统计剩余文本的字母类码点。

> 只用于"检测"，翻译输入仍是完整原文。

#### 4.2.3 脚本区间

| 脚本 | 区间（主要） | 标签 |
|---|---|---|
| Han | U+4E00–U+9FFF, U+3400–U+4DBF | zh（与假名共存时为 ja） |
| Hiragana / Katakana | U+3040–U+30FF | ja |
| Hangul | U+AC00–U+D7AF, U+1100–U+11FF | ko |
| Cyrillic | U+0400–U+04FF | ru / uk / bg（粗分） |
| Arabic | U+0600–U+06FF | ar |
| Hebrew | U+0590–U+05FF | he |
| Devanagari | U+0900–U+097F | hi |
| Thai | U+0E00–U+0E7F | th |
| Greek | U+0370–U+03FF | el |
| Latin（含变音） | U+0041–U+005A, U+0061–U+007A, U+00C0–U+024F | en / 其他拉丁语（见局限） |

#### 4.2.4 判定规则

```text
letters = 预处理后的字母总数
non_latin = 非拉丁字母数

if letters == 0:                      → unknown（跳过翻译，按原样执行）
if non_latin / letters >= 0.10:       → 需要翻译，lang = 非拉丁脚本中占比最大者
if 存在假名:                          → ja
if 存在 Hangul:                       → ko
if 存在 Cyrillic/Arabic/...:          → 对应语言
if 纯拉丁:
    - 默认视为英文 → TRANSLATE_SKIPPED（可配置）
    - 可选 Phase 2：停用词打分识别 es/fr/de/pt/it，置信度足够才翻译
```

阈值说明：

- 中文夹少量英文术语（如 "帮我 review 这个 PR"）应触发翻译；
- 英文中夹少量中文引用（如 `translate "你好"`）视比例决定；低于 10% 时跳过，避免把英文请求整体改写。

#### 4.2.5 输出

```text
TRANSLATE_META lang=zh name=Chinese target=English engine=api cached=0
译文……
```

#### 4.2.6 已知局限

- 纯 ASCII 的其他拉丁语（德语 `Wie geht es dir`）无法靠脚本统计识别；默认按英文放行，可通过 `TRANSLATE_LATIN=always` 强制翻译或用停用词检测增强；
- 汉字-only 的日文可能被判为中文（标签误差，不影响翻译为英文）；
- 代码占比极高的请求可能被判为 `unknown`，此时直接执行，不翻译。

### 4.3 翻译后端

#### 4.3.1 接口

```text
translate(text, target) -> translated_text
```

统一由脚本封装；命令层不感知后端。

#### 4.3.2 后端与选择顺序

`TRANSLATE_BACKEND=auto` 时：

1. 存在 `ANTHROPIC_AUTH_TOKEN` / `ANTHROPIC_API_KEY` → `api`
2. 存在 `TRANSLATE_GOOGLE_API_KEY` / `GOOGLE_TRANSLATE_API_KEY` → `google`
3. 存在 `TRANSLATE_AZURE_KEY` / `AZURE_TRANSLATOR_KEY` → `azure`
4. `TRANSLATE_AMAZON_AUTO=1` 且存在 AWS 凭证 → `amazon`
5. 否则存在 `claude` CLI → `claude`
6. 否则 `none`（输出 `TRANSLATE_FAILED`）

AWS 凭证（`AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY`）常因其他用途存在，因此 `amazon` 默认不参与 auto，需显式指定 `--backend amazon` 或设置 `TRANSLATE_AMAZON_AUTO=1`。

#### 4.3.3 `api` 后端（首选）

- 端点：`POST {ANTHROPIC_BASE_URL}/v1/messages`
- 默认模型：**`claude-haiku-4-5`**（快、便宜；输入 $1 / 输出 $5 每百万 token）
- 不要使用 `claude-haiku-5-5`（不在模型目录中，会 404）
- 最小请求体：

```json
{
  "model": "claude-haiku-4-5",
  "max_tokens": 4096,
  "system": "You are a precise translation engine...",
  "messages": [{ "role": "user", "content": "<原文>" }]
}
```

- **不要发送 `temperature`。** Haiku 4.5 接受它，但如果 `ANTHROPIC_MODEL` 指向 Opus 4.7/4.8，`temperature` 会直接 400；统一省略最稳。
- 鉴权：
  - `ANTHROPIC_API_KEY` → `x-api-key`
  - `ANTHROPIC_AUTH_TOKEN` → `Authorization: Bearer`（`sk-ant-` 开头可按 key 处理）
  - `anthropic-version: 2023-06-01` 必带
- 超时 25s、失败重试 1 次、指数退避；
- 响应解析：拼接 `content[].text`，空结果视为失败。

#### 4.3.4 `claude` 后端（无 API key 时兜底）

```bash
timeout 25 claude -p "$text" --append-system-prompt "$(system_prompt)"
```

风险与约束：

- 嵌套 Claude Code 有启动开销（通常数秒），且会消耗会话额度；
- `-p` 默认仍可能带工具/项目上下文，需在实现时用 CLI 的工具限制参数收紧（以 `claude --help` 为准）；
- 输出可能包含模型寒暄，需要提示词强约束 + 后处理（仅取译文）；
- 已检测到处于交互式 Claude Code 会话中时，可优先 `api`，避免递归体验下降。

#### 4.3.5 译文质量护栏（所有后端）

- 译文必须保留原文的代码围栏数量与行数；
- 代码块内容必须逐字节相同；
- 不得新增前言、解释或结尾总结；
- 译文不得大段残留源语言（专有名词、引用除外）；
- 不满足时不静默采用劣化译文，而是返回 `TRANSLATE_FAILED`，由命令层降级处理。

`google` / `azure` / `amazon` 是机器翻译 API，不理解「不要翻译代码」的提示词，因此脚本在请求前用 `[[CT_CODE_n]]` 占位符替换围栏代码块并保存原文，返回后逐字节还原。占位符或代码块被服务改写时，上述围栏校验失败，按 `TRANSLATE_FAILED` 处理。

#### 4.3.6 翻译提示词（system）

```text
You are a precise translation engine. Translate the user's text into English.

Rules:
- Output ONLY the translation. No preamble, no explanations, no surrounding quotes.
- Preserve Markdown structure, code blocks, inline code, file paths, URLs, shell
  commands, identifiers and placeholders exactly as written. Never translate code.
- Keep line breaks and ordering.
- If the text is already entirely in English, return it unchanged.
```

补充约束（v0.2）：

- 混合文本只翻译自然语言部分；
- 不添加原文没有的信息；
- 列表符号、标题层级、引用块保持原样；
- 输出不得包裹在 ``` 中。

#### 4.3.7 长输入

- 设置 `TRANSLATE_MAX_BYTES`（默认 128 KiB）；
- 超过上限时按 Markdown 结构分块（标题/空行边界）翻译后拼接；
- 不做静默截断；超限且无法分块时返回 `TRANSLATE_FAILED` 并说明原因。

#### 4.3.8 云翻译后端（google / azure / amazon）

统一接口仍为 `translate(text, target) -> translated_text`；三者都需要 `curl` 与 `jq`/`python3` 之一，`amazon` 还需要 `openssl`（或 `perl` 的 `Digest::SHA`）做 SigV4 签名。

| 后端 | 端点 | 鉴权 | 响应解析 |
|---|---|---|---|
| `google` | `POST {TRANSLATE_GOOGLE_ENDPOINT}/language/translate/v2` | `x-goog-api-key` | `data.translations[0].translatedText`（HTML 实体需解码） |
| `azure` | `POST {TRANSLATE_AZURE_ENDPOINT}/translate?api-version=3.0&to=<code>` | `Ocp-Apim-Subscription-Key` + 可选 `Ocp-Apim-Subscription-Region` | `[0].translations[0].text` |
| `amazon` | `POST https://translate.<region>.amazonaws.com/` | AWS SigV4（`AWS_ACCESS_KEY_ID`/`AWS_SECRET_ACCESS_KEY`/可选 `AWS_SESSION_TOKEN`） | `TranslatedText` |

要点：

- 目标语言由 `TRANSLATE_TO` 映射：通用码经 `target_code` 转换为各服务方言（`zh` → Google `zh-CN`、Azure `zh-Hans`、Amazon `zh`；`zh-tw` → `zh-TW` / `zh-Hant`）；
- 源语言均交给服务自动检测（Amazon 固定 `SourceLanguageCode=auto`）；
- Amazon 请求头 `X-Amz-Target: AWSShineFrontendService_20170701.TranslateText`，`Content-Type: application/x-amz-json-1.1`；
- SigV4 的规范化请求、签名密钥链与 `Authorization` 头由脚本用 `openssl` 计算，端点可用 `TRANSLATE_*_ENDPOINT` 覆盖（自建网关/测试）；
- 三者均属机器翻译，代码块采用 §4.3.5 的占位符保护；
- 各服务单次请求上限远低于默认 128 KiB：未显式设置 `TRANSLATE_MAX_BYTES` 时按 amazon 4,500 字节、google 29,000 字节、azure 49,000 字节分块（字节数是字符数的上界）；
- 失败重试、超时、缓存键（后端 + 模型标签 + 目标语言 + 文本）与 `api` 后端一致。

### 4.4 输出协议

#### 4.4.1 v0.1（现状，保持兼容）

| 输出 | 含义 |
|---|---|
| `<译文>` | 成功 |
| `TRANSLATE_SKIPPED\n<原文>` | 已是英文，直接执行 |
| `TRANSLATE_EMPTY: <hint>` | 无输入 |
| `TRANSLATE_FAILED: <hint>` | 无可用后端/翻译失败 |

#### 4.4.2 v0.2（命令层使用 `--meta`）

```text
TRANSLATE_META lang=zh name=Chinese target=English engine=api cached=0
<<<TRANSLATION
译文……
TRANSLATION>>>
```

失败时回显原文，保证模型在原文未进入上下文时仍可降级：

```text
TRANSLATE_FAILED: backend "api" returned 401 (see TRANSLATE_DEBUG=1)
<<<ORIGINAL
原文……
ORIGINAL>>>
```

- 无 `--meta` 时保持 v0.1 纯文本输出，旧调用与测试不受影响；
- 所有路径 `exit 0`；
- 诊断信息只写 stderr（`TRANSLATE_DEBUG=1`）。

### 4.5 缓存

- 键：`sha256(protocol_version | backend | model | target | text)`；避免换后端/模型后命中旧译文；
- 目录：`${XDG_CACHE_HOME:-~/.cache}/claude-translate`；
- 权限：目录 `0700`、文件 `0600`（prompt 可能含敏感信息）；
- TTL：默认 7 天，过期删除；
- `--no-cache` / `TRANSLATE_CACHE=0` 完全绕过；
- 缓存命中同样是"成功"，在 `TRANSLATE_META` 中标记 `cached=1`。

### 4.6 展示与交付

- 展示：由模型逐字回显译文（见 §4.1.3）；这是唯一可靠可见的通道；
- 执行：模型只依据译文完成任务；
- 原文处理：
  - 正常路径下原文只存在于被替换的 heredoc 中；
  - 若实测发现原文仍可见，模板要求忽略 `<SOURCE_TEXT>`；
  - 失败路径由脚本回显 `ORIGINAL` 区块，保证可恢复；
- 英文输入：`TRANSLATE_SKIPPED`，不展示译文，不额外调用后端。

### 4.7 配置

| 环境变量 | 默认值 | 说明 |
|---|---|---|
| `TRANSLATE_BACKEND` | `auto` | `api \| claude \| google \| azure \| amazon \| passthru \| none \| auto` |
| `TRANSLATE_TO` | `English` | 目标语言（名称或语言码） |
| `TRANSLATE_MODEL` | 空 | 覆盖 API 模型 |
| `TRANSLATE_GOOGLE_API_KEY` | 空 | Google Cloud Translation API key（别名 `GOOGLE_TRANSLATE_API_KEY`） |
| `TRANSLATE_AZURE_KEY` | 空 | Azure Translator 订阅 key（别名 `AZURE_TRANSLATOR_KEY`） |
| `TRANSLATE_AZURE_REGION` | 空 | Azure 订阅区域（别名 `AZURE_TRANSLATOR_REGION`） |
| `TRANSLATE_AMAZON_REGION` | `AWS_REGION`/`us-east-1` | Amazon Translate 区域 |
| `TRANSLATE_AMAZON_AUTO` | `0` | 允许 auto 选择 amazon |
| `TRANSLATE_GOOGLE_ENDPOINT` / `TRANSLATE_AZURE_ENDPOINT` / `TRANSLATE_AMAZON_ENDPOINT` | 官方端点 | 端点覆盖（自建网关/测试） |
| `TRANSLATE_TIMEOUT` | `25` | 秒 |
| `TRANSLATE_MAX_TOKENS` | `4096` | 译文长度上限 |
| `TRANSLATE_MAX_BYTES` | `131072` | 输入上限 |
| `TRANSLATE_CACHE` | `1` | 是否启用缓存 |
| `TRANSLATE_CACHE_DIR` | `~/.cache/claude-translate` | 缓存目录 |
| `TRANSLATE_SKIP_ASCII` | `1` | 纯 ASCII 视为英文 |
| `TRANSLATE_LATIN` | `auto` | `auto \| always \| never`（拉丁语系处理） |
| `TRANSLATE_DEBUG` | `0` | stderr 诊断 |

可选配置文件 `~/.config/claude-translate/config`（`KEY=VALUE`），优先级：命令行 > 环境变量 > 配置文件 > 默认值。

### 4.8 安装与分发

- `install.sh` 默认安装到 `~/.claude/commands/translate.md` 与 `~/.claude/scripts/claude-translate/translate.sh`；
- `--project` 安装命令到 `./.claude/commands`（脚本仍全局）；
- **安装时生成随机 heredoc 分隔符**，替换模板中的 `__CT_EOF_<RANDOM>__`；
- 安装后自检：空输入应返回 `TRANSLATE_EMPTY`；
- 中期提供插件分发：`.claude-plugin/plugin.json` + `skills/translate/SKILL.md`，支持 `/plugin` 安装；
- 卸载：删除命令与脚本目录，不动缓存（或提供 `--purge`）。

---

## 5. 错误处理与降级

| 场景 | 脚本行为 | 命令/模型行为 |
|---|---|---|
| 空输入 | `TRANSLATE_EMPTY` | 提示用法，不执行 |
| 已是英文 | `TRANSLATE_SKIPPED` + 原文 | 直接执行 |
| 无后端 | `TRANSLATE_FAILED` + `ORIGINAL` | 模型自行翻译或提示配置 |
| API 401/403 | 同上（含 hint） | 提示检查 key / 切后端 |
| API 429/5xx | 重试 1 次后失败 | 同上；提示稍后重试 |
| 超时 | 同上 | 不阻塞会话，给出明确原因 |
| 输出为空 | 视为失败 | 同上 |
| shell 执行被禁用 | 占位符原样出现 | 模板识别为失败，走降级 |
| 原文含分隔符 | heredoc 截断（见 §6.1） | 随机分隔符降低概率；脚本收到残缺输入时 fail-safe |
| 超长输入 | 分块或失败 | 说明原因 |

原则：**翻译失败不阻断用户请求**；能降级就降级，不能降级就明确告知。

---

## 6. 安全与隐私

### 6.1 命令注入（heredoc 分隔符）

风险：`$ARGUMENTS` 被代入 shell 命令；若原文包含与分隔符完全一致的行，heredoc 会提前结束，剩余文本可能被当作 shell 命令执行。

缓解：

1. 分隔符使用长随机串（安装时生成，每台机器不同）；
2. 模板中不 `eval`，脚本只读 stdin；
3. 脚本对输入做完整性检查（如出现异常 NUL/控制字符时拒绝）；
4. 文档明确：不要对不可信来源的文本使用 `/translate`。

### 6.2 数据流向

- 使用 `api` / `claude` / `google` / `azure` / `amazon` 后端时，prompt 原文会发送到对应服务；
- 需要保密的场景：设置 `TRANSLATE_BACKEND=none` 禁用自动翻译（由用户自行处理），或把各后端指向自建网关（`ANTHROPIC_BASE_URL`、`TRANSLATE_GOOGLE_ENDPOINT`、`TRANSLATE_AZURE_ENDPOINT`、`TRANSLATE_AMAZON_ENDPOINT`）；本方案不包含本地模型后端。
- 默认不记录日志；诊断仅在 `TRANSLATE_DEBUG=1` 时写 stderr；
- 缓存落盘，权限收紧到 `0600`；共享机器可 `TRANSLATE_CACHE=0`。

### 6.3 后端安全

- `claude` 后端嵌套调用可能带入项目上下文与工具；实现时必须收紧工具权限；
- 不把 API key 写入命令模板、缓存或日志；
- `passthru` 仅用于测试，文档标注不要在生产使用。

---

## 7. 测试方案

### 7.1 单元测试矩阵

| 用例 | 输入 | 期望 |
|---|---|---|
| 空输入 | `""` | `TRANSLATE_EMPTY` |
| 英文 | `hello world` | `TRANSLATE_SKIPPED` |
| 中文 | `帮我重构错误处理` | 触发翻译，lang=zh |
| 日文 | `エラー処理を直して` | lang=ja |
| 韩文 | `오류 처리를 수정해줘` | lang=ko |
| 俄文 | `исправь обработку ошибок` | lang=ru |
| 中英混合 | `帮我 review 这个 PR` | 触发翻译 |
| 英文夹中文引用 | `say "你好" in Chinese` | 阈值内跳过 |
| 纯代码块 | ```` ```go ...``` ```` | unknown / 跳过 |
| 代码 + 中文 | 中文说明 + 大段代码 | 触发翻译，代码原样保留 |
| Emoji | `🚀 帮我修一下` | 触发翻译，emoji 保留 |
| 多行 + 引号 | 混合 `"'`、`$HOME`、`$(id)`、反斜杠 | 原样传递，不执行 |
| 分隔符碰撞 | 原文包含分隔符行 | fail-safe，不执行注入内容 |
| 缓存 | 同文本两次 | 第二次命中，`cached=1` |
| `--no-cache` | 同上 | 不读写缓存 |
| 后端失败 | mock 返回 500 | `TRANSLATE_FAILED` + `ORIGINAL` |
| 超时 | mock 延迟 > timeout | 失败，不挂起 |

### 7.2 后端 mock

用本地 HTTP 服务模拟 `/v1/messages`，覆盖：

- 正常响应（`content[].text` 拼接）；
- 空 content；
- 401 / 429 / 500；
- 慢响应；
- 非 JSON 响应。

避免测试依赖真实 API。

### 7.3 命令模板一致性

- 断言模板使用带引号 heredoc；
- 断言分隔符被随机化；
- 断言四种状态均有处理分支；
- 断言展示格式与执行规则存在；
- 用假脚本替换真实脚本，模拟命令渲染后的最终文本。

### 7.4 端到端验证（人工）

1. 安装后重启 Claude Code；
2. `/translate 帮我给这个函数加错误处理` → 观察译文是否先展示、任务是否按英文执行；
3. `/translate refactor this function` → 观察是否跳过翻译；
4. 断开网络 / 清空 key → 观察降级；
5. 输入含引号、反引号、`$()`、代码块的长文本 → 观察 shell 不被破坏；
6. **关键实测**：让模型回答"你看到的用户请求原文是什么"，确认原文是否进入上下文，据此微调模板。

### 7.5 静态检查

- `shellcheck scripts/translate.sh install.sh tests/test-translate.sh`；
- 测试脚本不依赖 GNU 特有选项（或显式声明 Linux）；
- CI：单元测试 + shellcheck + 模板检查。

---

## 8. 现状与差距（v0.1）

| # | 问题 | 影响 | 修复 |
|---|---|---|---|
| 1 | 默认模型 `claude-haiku-5-5` 不存在 | API 404，翻译不可用 | 改为 `claude-haiku-4-5` |
| 2 | 请求体固定 `temperature: 0` | 当模型回退到 Opus 4.7/4.8 时 400 | 移除该字段 |
| 3 | 仅用 `has_non_ascii` 判断 | 不区分语言、无法展示 detected、纯 ASCII 外语漏检 | 实现 §4.2 检测器 |
| 4 | 缓存键不含后端/模型/提示词版本 | 换后端后命中旧结果 | 纳入键计算 |
| 5 | 缓存文件权限默认 | 可能被同机其他用户读取 | `0700/0600` |
| 6 | 固定 heredoc 分隔符 | 碰撞时可能命令注入 | 安装时随机化 |
| 7 | 失败分支假设模型能看到原文 | 降级不可靠 | 脚本回显 `ORIGINAL` |
| 8 | 无输入上限/分块 | 超长文本超时或截断 | 增加上限与分块 |
| 9 | `claude` 后端未限制工具 | 嵌套调用可能执行工具 | 收紧权限 |
| 10 | README 几乎为空 | 用户不知道如何配置 | 补安装、配置、排障文档 |

---

## 9. 里程碑

### M1：协议与检测（v0.2）

- [ ] Unicode 脚本检测器 + 语言标签
- [ ] `--meta` 协议与 `ORIGINAL` 回显
- [ ] 修正模型 ID、移除 `temperature`
- [ ] 展示格式加入 detected 信息
- [ ] 单元测试覆盖检测矩阵

**退出标准**：检测/协议测试全绿；中文、日文、韩文、俄文、英文、混合文本行为符合预期。

### M2：健壮性与工程化（v0.3）

- [ ] 随机分隔符安装
- [ ] 缓存键/权限/TTL
- [ ] 输入上限与分块
- [ ] 后端 mock 测试、CI + shellcheck
- [ ] README 完整文档、`--purge` 卸载

**退出标准**：断网、401、429、超时、超长输入均能优雅降级；无命令注入路径。

### M3：分发与自动模式（v1.0）

- [ ] 插件化（`.claude-plugin` + Skill）
- [ ] 可选 `UserPromptSubmit` hook：自动检测 + 注入译文上下文
- [x] （实验）本地代理原型：真正替换 prompt（`proxy/translate_proxy.py`，见 `docs/proxy.md`）
- [ ] 性能与成本统计（延迟、token、缓存命中率）

**退出标准**：插件可一键安装；自动模式有明确的延迟/成本开关，且不破坏正常英文交互。

---

## 10. 风险与开放问题

| 风险 | 说明 | 应对 |
|---|---|---|
| 原文残留 | 命令层无法保证只发送译文 | 权威译文 + source 区块 + 实测微调；代理作为终极方案 |
| 展示延迟 | 译文展示依赖模型先回一轮 | 可接受；不在模型前强行输出到终端 |
| 拉丁语系检测 | 纯 ASCII 外语无法区分 | 默认放行 + 可选停用词/模型检测 |
| 嵌套 `claude` | 启动慢、消耗额度、可能带工具 | 默认优先 API；限制工具；超时 |
| 订阅鉴权 | 部分订阅 OAuth 不能直接调 API | 文档说明：用 API key / 网关 / `claude` 后端 |
| 命令注入 | 文本代入 shell 的固有风险 | 随机分隔符 + 不 eval + 文档警示 |
| 超长 prompt | 翻译上下文与延迟 | 上限 + 分块 |
| 多翻译一次的成本 | 每条非英文 prompt 多一次小模型调用 | Haiku + 缓存 + 可关闭 |

开放问题：

1. 是否需要"翻译后自动在译文中补充术语表"（如项目名、API 名）？
2. 自动模式（hook）是否应默认开启，还是必须显式 opt-in？
3. 是否支持双向（英文 → 中文）？当前只做 → English，`TRANSLATE_TO` 预留。
4. 终端宽度限制下，长译文的展示是否需要折叠/分页？

---

## 11. 验收清单

- [ ] `/translate 中文请求`：先展示英文译文，再按英文执行
- [ ] `/translate 英文请求`：跳过翻译，直接执行
- [ ] 译文中的代码块、路径、命令保持原样
- [ ] 特殊字符（引号、反引号、`$`、换行）不破坏 shell
- [ ] 翻译失败时可降级，不阻塞会话
- [ ] 缓存命中可观测，权限正确
- [ ] 安装/卸载脚本可用，自检通过
- [ ] 自动化测试与 shellcheck 全绿
- [ ] README 覆盖安装、配置、后端选择、排障

---

## 附录 A：最小 API 请求示例

```bash
curl -sS https://api.anthropic.com/v1/messages \
  -H 'content-type: application/json' \
  -H "x-api-key: $ANTHROPIC_API_KEY" \
  -H 'anthropic-version: 2023-06-01' \
  -d '{
    "model": "claude-haiku-4-5",
    "max_tokens": 4096,
    "system": "You are a precise translation engine. Translate the user text into English. Output only the translation; preserve code, paths, URLs and formatting.",
    "messages": [{"role": "user", "content": "<原文>"}]
  }' | jq -r '[.content[] | select(.type=="text") | .text] | join("")'
```

## 附录 B：命令模板草案（v0.2）

````markdown
---
description: 把提示词翻译成英文并展示，然后按英文内容执行
argument-hint: <要翻译并执行的提示词>
allowed-tools: Bash(bash:*)
---
下面块内是用户提示词的自动翻译结果：

<<<TRANSLATE_OUTPUT
!`bash "$HOME/.claude/scripts/claude-translate/translate.sh" --meta <<'__CT_EOF_RANDOM__'
$ARGUMENTS
__CT_EOF_RANDOM__`
TRANSLATE_OUTPUT>>>

按顺序执行：

1. 以 `TRANSLATE_EMPTY` 开头：只提示 `/translate <提示词>` 用法，不执行任务。

2. 以 `TRANSLATE_SKIPPED` 开头：原文即英文，直接执行标记后的内容，不展示译文。

3. 以 `TRANSLATE_FAILED` 开头：
   - 若块内带 `<<<ORIGINAL ... ORIGINAL>>>`，用它重试一次脚本（自选分隔符）；
   - 仍失败则由你把原文准确翻译成英文，先展示译文，再按英文执行；
   - 若拿不到原文，请用户重试，不要猜测。

4. 以 `TRANSLATE_META` 开头：
   - 读取 `lang` / `name` / `target`；
   - **原样**展示 `<<<TRANSLATION` 与 `TRANSLATION>>>` 之间的译文：

     🌐 **English translation**（detected: <name> → English）
     > 译文的每一行

   - 然后**只依据该英文译文**完成用户请求；后续理解、答复和工具操作都以英文版为准。
   - 若译文中仍出现大段源语言（专有名词、引用除外），视为翻译不可靠，按第 3 条处理。

5. 其他情况（空输出、占位符未被替换、内容明显不完整）：视为失败，按第 3 条处理。
````