# `/translate` 命令方案（B + C）

## 1. 目标

在 Claude Code 中输入：

```
/translate 帮我重构这个函数的错误处理
```

期望行为：

1. 先把提示词翻译成英文；
2. 把英文译文展示给用户；
3. 再让 LLM 按英文内容执行。

## 2. 可行性分析

| 扩展点 | 能力 | 是否采用 |
|---|---|---|
| Slash Command（`.claude/commands/*.md`） | 提供 `$ARGUMENTS`、`argument-hint`、`allowed-tools` | ✅ 载体 |
| Command 内联 shell `` !`cmd` `` | 命令展开时先执行脚本，输出直接进入发给模型的提示词 | ✅ 主路径（方案 B） |
| `UserPromptSubmit` Hook | 只能追加 context 或 block，**不能改写用户提示词** | ❌ |
| Skill | 与 Command 同源，但无参数位置语义 | ❌ |

关键结论：只有内联 shell 能做到「中文原文不进入模型上下文」——命令展开后，模型收到的只有模板正文 + 脚本输出的英文。

### 2.1 从 CLI 二进制中确认的解析规则

- 内联 shell 的匹配规则为 `` (?<=^|\s)!`[^`]+` ``，因此：
  - `!` 必须位于行首或空白之后；
  - 反引号之间的正文**可以跨行**；
  - 正文**不能包含反引号**，否则会被提前截断。
- `$ARGUMENTS` 替换发生在内联 shell 执行之前，且**不做 shell 转义**。
  → 直接写 `bash script.sh "$ARGUMENTS"` 存在命令注入 / 语法破坏风险。

## 3. 方案对比

### 方案 A：纯命令模板（模型自译）
- ✅ 零依赖
- ❌ 中文原文仍进入模型上下文，不满足「只把英文发给 LLM」

### 方案 B：命令 + 内联 shell 预执行翻译脚本（主路径）
- ✅ 模型只看到英文
- ✅ 翻译可走独立后端（API / `claude -p` / ollama）
- ✅ 支持缓存、超时、失败回退
- ⚠️ 受 `$ARGUMENTS` 不转义、反引号截断的限制

### 方案 C：命令指示模型自己调用脚本（回退路径）
- ✅ 无 shell 注入风险（文本经带引号 heredoc 传入）
- ❌ 中文原文已在上下文中（作为 B 的兜底可接受）

**最终实现：B 为主路径，C 为回退路径。**

## 4. 实现设计

### 4.1 文件结构

```
translate/
├── commands/translate.md          # /translate 命令模板（B + C 规则）
├── scripts/translate.sh           # 翻译脚本（多后端 + 缓存 + 超时）
├── tests/test-translate.sh        # 脚本与内联 shell 引用的测试
├── install.sh                     # 安装 / 卸载
├── docs/PLAN.md                   # 本方案
└── README.md
```

### 4.2 命令模板（B）

```markdown
---
description: 把提示词翻译成英文并展示，然后按英文内容执行
argument-hint: <要翻译并执行的提示词>
allowed-tools: Bash(bash:*)
---
<<<TRANSLATE_OUTPUT
!`bash "$HOME/.claude/scripts/claude-translate/translate.sh" <<'__CLAUDE_TRANSLATE_EOF_a91f__'
$ARGUMENTS
__CLAUDE_TRANSLATE_EOF_a91f__`
TRANSLATE_OUTPUT>>>
```

要点：

- 使用**带引号的 heredoc**（`<<'DELIM'`）：`"`、`'`、`$`、`\`、`$(...)` 全部按字面量传入，不会被 shell 展开。
- 模板正文**不直接引用 `$ARGUMENTS`**，因此中文原文不会进入模型上下文。
- 分隔符使用不易出现的随机串，降低「用户原文恰好包含终止行」的概率。

### 4.3 回退规则（C）

模板按顺序判断脚本输出：

| 脚本输出 | 处理 |
|---|---|
| `TRANSLATE_EMPTY:` | 提示用户使用 `/translate <提示词>` |
| `TRANSLATE_SKIPPED` | 原文已是英文，跳过展示直接执行 |
| `TRANSLATE_FAILED:` / 空 / 明显不完整（如 `TRANSLATE_OUTPUT>>>` 后残留原文） | ① 用 Bash 工具 + 带引号 heredoc 重试一次；② 仍失败则由模型自行翻译并展示 |
| 正常译文 | 以 `🌐 **English translation**` 引用块原样展示，之后只按英文执行 |

如果译文中仍残留大段中文，同样按失败处理。

### 4.4 翻译脚本

输出契约（stdout，始终退出码 0）：

```
<译文>                        成功
TRANSLATE_SKIPPED\n<原文>     纯 ASCII 快速跳过
TRANSLATE_EMPTY: <提示>       无输入
TRANSLATE_FAILED: <原因>      后端失败
```

- **输入**：参数或 stdin（`/translate` 走 stdin）。
- **快速路径**：纯 ASCII 视为英文，零成本跳过（`TRANSLATE_SKIP_ASCII=0` 可关闭）。
- **缓存**：`${XDG_CACHE_HOME:-~/.cache}/claude-translate/<sha256>.txt`，`--no-cache` 可绕过。
- **后端**（`TRANSLATE_BACKEND=auto|api|claude|ollama|passthru|none`）：
  - `api`（默认）：直连 Anthropic 兼容 `/v1/messages`，走 `ANTHROPIC_BASE_URL` + `ANTHROPIC_AUTH_TOKEN`/`ANTHROPIC_API_KEY`；
  - `claude`：`claude -p --append-system-prompt ...`；
  - `ollama`：本地 `/api/generate`；
  - `passthru`：测试用。
- **超时**：默认 25s；API 失败重试 1 次。
- **系统提示词**：只输出译文；保留 Markdown、代码块、路径、命令、标识符；已是目标语言则原样返回。

### 4.5 安装

```bash
./install.sh              # 全局：~/.claude/commands/translate.md + ~/.claude/scripts/claude-translate/
./install.sh --project    # 命令装到 ./.claude/commands（脚本仍为全局）
./install.sh --uninstall  # 卸载
```

## 5. 已知限制

| 限制 | 说明 | 缓解 |
|---|---|---|
| 提示词含反引号 | 内联 shell 到下一个反引号即截断，命令可能不完整 | 模板的 C 回退规则会重试/自译 |
| 提示词含分隔符行 | heredoc 提前结束，后续文本会被当作 shell 执行 | 使用长随机分隔符；不要粘贴不可信文本 |
| `$ARGUMENTS` 不转义 | 直接加引号写法会破坏命令 | 统一用带引号 heredoc |
| 纯 ASCII 的其他语言 | 如无重音的西班牙语会被当作英文跳过 | 设置 `TRANSLATE_SKIP_ASCII=0` |
| 隐私 | 文本会发送给翻译后端（默认与主模型同一 provider） | 可切换到本地 ollama 或 `TRANSLATE_BACKEND=none` |

## 6. 测试

```bash
./tests/test-translate.sh          # 离线：契约、特殊字符、缓存、heredoc 引用、模板结构
./tests/test-translate.sh --live   # 额外调用真实后端翻译一句中文
```

覆盖点：空输入、ASCII 跳过、引号/美元符/反引号/多行/代码块原样传递、缓存命中、`--no-cache`、内联 shell heredoc 与模板一致、模板标记完整性。

## 7. 后续可选项

- 支持 `--to <language>` 反向/多语翻译（脚本已支持，命令模板可加参数）；
- 为命令增加可选的 `model` 前置声明；
- 将脚本发布为插件，随插件分发命令与脚本。
