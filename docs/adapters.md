# 多 Agent 适配说明：command、skill 与 hook

本文回答三个问题：

1. 本项目的 `/translate` command 能否给 Codex、Pi、OpenCode 等其它 coding agent 使用；
2. 把 command 同时封装成 skill 是否合适，怎样用 command 和 skill 两种方式调用；
3. 在 Windows 上（开发时或安装后）`scripts/translate.sh` 这类 shell 脚本如何执行。

## 结论

可以复用，但不能只复制 `commands/translate.md`。不同 agent 的模板变量、内联 shell、skill 目录和 hook 协议并不相同。正确做法是：

- 保留 `scripts/translate.sh` 作为**唯一翻译实现**；
- 为每个 agent 增加一层很薄的 command / prompt / skill 适配器；
- 所有适配器只负责把用户文本通过带引号的 heredoc 交给同一个脚本，然后按脚本输出协议展示译文并执行；
- 不让任何适配器复制语言检测、缓存或后端逻辑。

Claude Code 与 Codex 走插件市场（`claude plugin ...` / `codex plugin ...`），OpenCode、Pi 与裸目录场景
使用 `scripts/install-target.sh` 安装同一套适配器。全部安装方式见 [distribution.md](distribution.md)。

## 能力矩阵

| Agent | Command | Skill | Hook | 能否在模型执行前拿到译文 |
|---|---|---|---|---|
| Claude Code | `.claude/commands/*.md` | `skills/<name>/SKILL.md` | `UserPromptSubmit` | command 可以；skill 不行 |
| OpenCode | `.opencode/commands/*.md` | `.opencode/skills/<id>/SKILL.md` | 需要 OpenCode 插件 | command 通过 `` !`command` `` 可以 |
| Codex CLI | `~/.codex/prompts/*.md`（已不推荐） | `~/.codex/skills/<name>/SKILL.md` | `UserPromptSubmit` | 不行，需要模型主动调用 shell 工具 |
| Pi | `~/.pi/agent/prompts/*.md` | `~/.agents/skills` 或 `.pi/skills` | 需要 Pi extension | 不行，需要模型主动调用 shell 工具 |

关键结论：

- **只有 command 的内联 shell，或宿主真正支持的“提交前 hook”，才能在模型开始执行前完成翻译。**
- skill 和普通 prompt 模板本身不能执行 shell；它们只能指示模型调用 Bash/Shell 工具。
- `UserPromptSubmit` hook 只能追加 context，**不能替换原始提示词**。因此 hook 注入译文后，模型仍然会看到原文。
- Claude 的 `hooks.json` 不能直接给 OpenCode 或 Pi 使用；它们需要各自的 plugin / extension 宿主。

## command 与 skill 的封装

封装成 skill 是合适的，因为 skill 可以携带完整说明、示例和输出协议，并且能被多个 agent 复用。但要注意命名冲突：

> 同一个 agent 里，不要让 command 和 skill 使用完全相同的名字。

因此本项目采用：

- command 名称：`translate`，即 `/translate`；
- 通用 skill 名称：`translate-prompt`，安装目录如 `~/.codex/skills/translate-prompt/SKILL.md`；
- Claude 插件本身仍然只暴露 skill `translate`，插件清单中的 `commands` 为空，避免同名冲突。

两种调用方式：

- command 方式：`/translate 帮我重构这个函数`，适合 Claude、OpenCode 等支持命令模板的宿主；
- skill 方式：让 agent 使用 `translate-prompt` skill，适合 Codex、Pi 以及支持 skills 的其它宿主。

skill 的正文只写“如何调用脚本、如何解析输出、失败时如何降级”，不复制翻译逻辑。这样脚本升级后所有 agent 自动受益。

Claude 插件的 skill 设置了 `disable-model-invocation: true`，避免模型自动触发这个“翻译后立即执行”的副作用操作；用户仍可通过斜杠命令显式调用。

## 各 Agent 的差异

### Claude Code

- command 模板支持 `$ARGUMENTS` 和 `` !`command` `` 内联 shell；
- plugin 内通过 `${CLAUDE_PLUGIN_ROOT}` 定位脚本；
- `UserPromptSubmit` hook 输出 `hookSpecificOutput.additionalContext`；
- 插件的 `skills/translate/SKILL.md` 是入口，`commands` 留空以避免和旧命令模板重名；
- 推荐安装方式是 `claude plugin marketplace add ...` + `claude plugin install ...`；
- 裸安装（`scripts/install-target.sh --target claude`）仍然安装 command，保持 `/translate` 的行为。

### OpenCode

- command 支持 `$ARGUMENTS`、`$1...`，以及 `` !`command` `` 内联 shell；
- frontmatter 只识别 `description`、`agent`、`model`、`subtask`；
- 因此 OpenCode 适配器使用内联 shell，能实现真正的执行前翻译；
- OpenCode 的 hook 不能复用 Claude 的 `hooks.json`，需要单独的 OpenCode 插件；
- 用户文本里如果包含反引号，可能破坏内联 shell 的解析，这是命令模板层面的固有限制。

### Codex CLI

- prompt 支持 `$ARGUMENTS`，但**不支持内联 shell**；
- prompt 目录 `~/.codex/prompts` 已属于兼容路径，优先使用 skill；
- Codex skill 位于 `~/.codex/skills/<name>/SKILL.md`；
- skill 只能提示模型调用 shell 工具，不能在提交阶段自动执行；
- Codex hook 的输出结构与 Claude 类似，也使用 `hookSpecificOutput.additionalContext`，并支持 `commandWindows` 字段；
- 本项目的 Codex 适配默认安装 skill；旧 prompt 仅在显式 `--legacy-prompt` 时安装。

### Pi

- prompt 模板是纯 Markdown，**不执行 shell**；
- 支持 `$ARGUMENTS`、`$1`、`${1:-default}`；
- 自动化需要 TypeScript extension 调用 `pi.registerCommand()`；
- 本项目的 Pi 适配安装 prompt 和 `translate-prompt` skill，两者都通过模型可用的 shell 工具执行脚本；
- Pi 的 skill 目录在不同版本中可能是 `~/.agents/skills` 或 `.pi/skills`，安装器默认使用 `~/.agents/skills`，可用 `PI_SKILLS_DIR` 覆盖。

## Hook 封装

项目提供三个 hook 相关文件：

- `hooks/hooks.json`：Claude 插件使用，命令改为 `bash "${CLAUDE_PLUGIN_ROOT}/scripts/on-prompt-submit.sh"`；
- `hooks/claude-hooks.json`：裸安装模板，使用绝对 hook 路径；
- `hooks/codex-hooks.json`：Codex 模板，同时给出 `command` 和 `commandWindows`。

hook 脚本默认关闭，只有 `TRANSLATE_AUTO=1` 才工作。它先读取 stdin JSON，提取 `prompt`，检测语言，再调用 `translate.sh --meta`，最后输出 `additionalContext`。任何错误都静默 `exit 0`，不会阻塞会话。

启用方式：

```bash
export TRANSLATE_AUTO=1
```

或在配置文件中写入：

```text
TRANSLATE_AUTO=1
```

注意：hook 不会替换原提示词，只会追加英文译文。

## Windows 上的 shell 执行

### 开发时

`.sh` 文件在 Windows 原生 `cmd.exe` / PowerShell 中不会因为 shebang 自动执行。必须通过 Git for Windows 提供的 bash：

```bat
bash scripts\translate.sh
```

或使用完整路径：

```bat
"C:\Program Files\Git\bin\bash.exe" scripts\translate.sh
```

在 Git Bash 中可以直接运行：

```bash
bash scripts/translate.sh
```

### 安装后

安装后的 command / skill / hook 都必须用 `bash "<路径>"` 调用，不能只写脚本路径，也不能依赖可执行位：

```bash
bash "$HOME/.claude/scripts/claude-translate/translate.sh" --meta
```

原因：

- NTFS 上的可执行位不可靠；
- `cmd.exe` 和 PowerShell 不识别 shebang；
- 路径中可能包含空格，所以必须加引号。

### 换行与路径

- 所有 `.sh` 必须保持 LF；`.gitattributes` 已设置 `*.sh text eol=lf`；
- CRLF 会破坏 shebang 和 heredoc 终止符；
- 安装器在复制时用 `tr -d '\r'` 去除 CRLF；
- 在 Git Bash 中使用 POSIX 路径，如 `/c/Users/you/...`；`install.ps1` 会把 `C:\...` 转成该形式；
- 路径中如果包含 `"`、`$`、反引号或换行，安装器会拒绝渲染，避免 shell 注入。

## 安装

Claude Code 与 Codex 推荐使用插件市场：

```bash
claude plugin marketplace add crafthm/translate
claude plugin install prompt@turbosnail-translate

codex plugin marketplace add crafthm/translate
codex plugin add prompt@turbosnail-translate
```

Claude 插件组件会被命名空间化为 `/prompt:translate`；插件会在首次会话通过 `SessionStart`
自动写入 `~/.claude/commands/translate.md`，同时提供裸 `/translate`。

OpenCode、Pi 以及需要裸目录安装的场景使用统一适配器：

```bash
bash scripts/install-target.sh --target claude
bash scripts/install-target.sh --target opencode
bash scripts/install-target.sh --target codex
bash scripts/install-target.sh --target pi
bash scripts/install-target.sh --target all
```

常用选项：

```text
--project        安装到当前项目目录，而不是用户目录
--uninstall      卸载对应适配器
--legacy-prompt  Codex 额外安装旧的 prompts 模板
--with-hook      安装 hook 模板
```

默认安装位置：

| Agent | Command / Prompt | Skill |
|---|---|---|
| Claude | `~/.claude/commands/translate.md` | `~/.claude/skills/translate-prompt/SKILL.md` |
| OpenCode | `~/.config/opencode/commands/translate.md` | `~/.config/opencode/skills/translate-prompt/SKILL.md` |
| Codex | `~/.codex/prompts/translate.md`（仅 `--legacy-prompt`） | `~/.codex/skills/translate-prompt/SKILL.md` |
| Pi | `~/.pi/agent/prompts/translate.md` | `~/.agents/skills/translate-prompt/SKILL.md` |

共享脚本默认安装到：

```text
${XDG_DATA_HOME:-$HOME/.local/share}/prompt-translate/translate.sh
```

可用 `TRANSLATE_INSTALL_DIR` 覆盖。

## 已知限制

- Codex prompt 已不推荐，skill 是更稳定的入口；
- Codex 和 Pi 的 skill/prompt 不能保证在模型执行前翻译，只能依赖模型主动调用 shell；
- OpenCode 和 Pi 的 hook 需要各自的插件/扩展宿主，本项目只提供脚本和模板；
- 内联 shell 仍会展开 `$ARGUMENTS`；随机 heredoc 分隔符只能降低碰撞概率，不能处理所有恶意或含反引号的输入；
- hook 注入的 context 有长度上限，脚本会把超长译文截断到 4000 字符；
- 所有适配器共享同一个 `translate.sh`，因此后端配置、缓存和统计行为完全一致。
