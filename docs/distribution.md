# 分发与安装：command、hook、skill 如何给不同 Agent 使用

本文回答四个问题，并给出本项目实际支持的通用安装方式：

1. 本项目的 `/translate` command 能否给 Codex、Pi、OpenCode 等其它 coding agent 使用？
2. 把 command 封装成 skill 是否合适？能否同时用 command 和 skill 调用？
3. 在 Windows 上开发时，`scripts/translate.sh` 这类 shell 如何执行？
4. 安装到 Windows 后，插件或 hook 里的 shell 又如何执行？

## 结论

可以复用，但**不能只复制 `commands/translate.md`**。不同 Agent 的模板变量、内联 shell、
skill 目录和 hook 协议都不一样。本项目的做法是：

- 只保留一份翻译实现：`scripts/translate.sh`；
- 为每个 Agent 提供很薄的 command / prompt / skill 适配器；
- 适配器只负责把用户文本通过带引号的 heredoc 交给脚本，再按输出协议展示译文并执行；
- 安装入口优先使用宿主自己的插件市场，不再依赖 `install.sh`。

## 通用安装方式

按通用性和维护成本排序，本项目支持以下方式。

| 方式 | 适用 Agent | 入口 | 是否推荐 |
|---|---|---|---|
| 插件市场（plugin marketplace） | Claude Code、Codex | `claude plugin ...` / `codex plugin ...` | **首选** |
| 插件目录开发模式 | Claude Code、Codex | `claude --plugin-dir .`；Codex 添加本地 marketplace | 开发调试 |
| 裸目录安装 | 全部 | `scripts/install-target.sh --target ...` | 兜底 / OpenCode / Pi |
| Hook 配置合并 | Claude Code、Codex | `UserPromptSubmit` + `bash on-prompt-submit.sh` | 可选增强 |
| Skill 目录复制 | Codex、OpenCode、Pi | `skills/translate-prompt/SKILL.md`（Codex 安装为 `skills/translate/`） | 与裸目录安装配合 |
| 共享后端 + 环境变量 | 全部 | `TRANSLATE_SCRIPT`、`TRANSLATE_INSTALL_DIR` | 集成 / 自定义 |
| 直接脚本调用 | 任意脚本、CI | `bash scripts/translate.sh` | 调试 / 自动化 |

### 1. 插件市场（推荐）

插件把 skill、hook 和后端脚本打包在一起，安装时不需要改写路径。

Claude Code：

```bash
claude plugin marketplace add crafthm/translate
claude plugin install prompt@turbosnail-translate
```

会话内等价写法：

```text
/plugin marketplace add crafthm/translate
/plugin install prompt@turbosnail-translate
```

插件名是 `prompt`，所以命名空间命令是 `/prompt:translate`。Claude 插件组件必须命名空间化，
因此插件还会在首次会话通过 `SessionStart` hook 自动写入 `~/.claude/commands/translate.md`，
让用户可以直接使用裸 `/translate`；该 hook 不会覆盖已有文件。

Codex CLI（已在 `codex-cli 0.172.0` 实测）：

```bash
codex plugin marketplace add crafthm/translate
codex plugin add prompt@turbosnail-translate
codex plugin list
```

注意：Codex 的子命令是 `plugin add`，不是 `plugin install`；`plugin install` 只存在于
Claude Code。

### 2. 插件目录开发模式

不发布 marketplace，也可以直接加载本地目录：

```bash
claude --plugin-dir .
```

Codex 则把仓库根目录作为本地 marketplace：

```bash
codex plugin marketplace add ./path/to/translate
codex plugin add prompt@turbosnail-translate
```

### 3. 裸目录安装

适合没有插件市场的 OpenCode、Pi，或需要把文件直接放进配置目录的场景：

```bash
bash scripts/install-target.sh --target claude
bash scripts/install-target.sh --target opencode
bash scripts/install-target.sh --target codex
bash scripts/install-target.sh --target pi
bash scripts/install-target.sh --target all
```

常用选项：

```text
--project        安装到当前项目目录
--uninstall      卸载对应适配器
--legacy-prompt  Codex 额外安装旧的 prompts 模板
--with-hook      安装 UserPromptSubmit hook 模板
```

默认位置：

| Agent | Command / Prompt | Skill |
|---|---|---|
| Claude | `~/.claude/commands/translate.md` | `~/.claude/skills/translate-prompt/SKILL.md` |
| OpenCode | `~/.config/opencode/commands/translate.md` | `~/.config/opencode/skills/translate-prompt/SKILL.md` |
| Codex | `~/.codex/prompts/translate.md`（仅 `--legacy-prompt`） | `~/.codex/skills/translate/SKILL.md` |
| Pi | `~/.pi/agent/prompts/translate.md` | `~/.agents/skills/translate-prompt/SKILL.md` |

共享后端默认安装到：

```text
${XDG_DATA_HOME:-$HOME/.local/share}/prompt-translate/translate.sh
```

### 4. Hook 配置合并

Hook 是可选增强，默认关闭；开启条件是 `TRANSLATE_AUTO=1`。它适合“用户忘记输入
`/translate`，但仍希望模型看到英文提示词”的场景。

Claude Code 和 Codex 都使用 `UserPromptSubmit`，但路径变量不同：

```json
{
  "hooks": {
    "UserPromptSubmit": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "bash \"${CLAUDE_PLUGIN_ROOT}/scripts/on-prompt-submit.sh\"",
            "timeout": 15
          }
        ]
      }
    ]
  }
}
```

Codex 插件内使用 `${PLUGIN_ROOT}`，并提供 `commandWindows`：

```json
{
  "hooks": {
    "UserPromptSubmit": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "bash \"${PLUGIN_ROOT}/scripts/on-prompt-submit.sh\"",
            "commandWindows": "bash \"${PLUGIN_ROOT}/scripts/on-prompt-submit.sh\"",
            "timeout": 15
          }
        ]
      }
    ]
  }
}
```

重要限制：

- `UserPromptSubmit` 只能追加 context，**不能替换原始提示词**；
- hook 输出有长度上限，脚本会把超长译文截断到 4000 字符；
- OpenCode 与 Pi 需要各自的插件/扩展宿主，不能直接复用 Claude/Codex 的 `hooks.json`。

### 5. Skill 目录复制

Skill 本质上是带 frontmatter 的 `SKILL.md`，可以复制到各 Agent 的 skills 目录：

```text
adapters/portable/skills/translate-prompt/SKILL.md
```

安装器会把 `__TRANSLATE_SCRIPT__` 替换为共享脚本的绝对路径。Codex 插件内则直接使用
`plugins/codex/skills/translate/SKILL.md`，脚本通过插件的 `scripts/` 目录定位。

### 6. 共享后端 + 环境变量

所有适配器最终都调用同一个脚本。自定义集成可以不安装适配器，只设置：

```bash
export TRANSLATE_SCRIPT=/absolute/path/to/translate.sh
```

或：

```bash
export TRANSLATE_INSTALL_DIR=/custom/path
```

Hook 脚本会优先使用 `TRANSLATE_SCRIPT`，其次使用插件根目录，最后使用同目录脚本。

### 7. 直接脚本调用

CI、脚本或其它工具可以直接调用：

```bash
bash scripts/translate.sh "你好"
bash scripts/translate.sh --meta "你好"
printf '多行文本' | bash scripts/translate.sh
```

输出协议保持不变：

```text
TRANSLATE_META ... <<<TRANSLATION ... TRANSLATION>>>
TRANSLATE_SKIPPED ...
TRANSLATE_EMPTY: ...
TRANSLATE_FAILED: ... <<<ORIGINAL ... ORIGINAL>>>
```

脚本始终 `exit 0`，失败通过输出协议表达。

## command 能给其它 Agent 用吗？

能复用**思路**，不能直接复用文件。差异如下：

| Agent | 模板变量 | 内联 shell | 能否预执行 |
|---|---|---|---|
| Claude Code | `$ARGUMENTS` | 支持 `` !`command` `` | command 可以 |
| OpenCode | `$ARGUMENTS`、`$1...` | 支持 `` !`command` `` | command 可以 |
| Codex | `$ARGUMENTS`（旧 prompts） | 不支持 | 只能由模型调用 shell |
| Pi | `$ARGUMENTS` | 不支持 | 只能由模型调用 shell |

因此本项目拆成：

- `adapters/opencode/commands/translate.md`：带内联 shell，真正的执行前翻译；
- `adapters/claude/commands/translate.md`：裸目录安装用，同样带内联 shell；
- `adapters/codex/prompts/translate.md`：旧版兜底，不含内联 shell；
- `adapters/pi/prompts/translate.md`：纯 Markdown prompt；
- `adapters/portable/skills/translate-prompt/SKILL.md`：Claude、OpenCode、Pi 共用；Codex 安装时会改写 frontmatter 为 `name: translate`。

## 封装成 skill 合适吗？

合适，但要处理好命名和调用方式。

- Skill 能携带完整说明、示例和失败降级规则，比单个 command 更适合跨 Agent 复用；
- Skill 本身不能执行 shell，只能指示模型调用 Bash/Shell 工具，因此**不能保证执行前翻译**；
- 同一个 Agent 内不要让 command 和 skill 同名。

本项目采用：

- Command 名：`translate`，例如 OpenCode 的 `/translate`；
- Skill 名：Codex 用 `translate`（`$translate`）；其余宿主用 `translate-prompt`，避免与 `/translate` 命令重名；
- Claude 插件的命名空间入口是 `/prompt:translate`（skill 形式，用户显式调用）；
- Claude 插件首次会话会自动生成裸 `/translate` 命令；
- Codex 插件入口是 skill `translate`，调用形式 `$translate`。

两种调用方式可以同时存在：

```text
/translate 帮我重构这个函数        # command 方式（支持内联 shell 的宿主）
使用 $translate ...                # Codex skill 方式
```

## 各 Agent 的具体形态

### Claude Code

```text
.claude-plugin/plugin.json        # 插件清单
.claude-plugin/marketplace.json   # Claude marketplace
skills/translate/SKILL.md         # 插件入口 /prompt:translate
hooks/hooks.json                  # SessionStart 裸命令安装 + 可选 UserPromptSubmit
scripts/translate.sh              # 后端
```

安装：

```bash
claude plugin marketplace add crafthm/translate
claude plugin install prompt@turbosnail-translate
```

发布前验证：

```bash
claude plugin validate --strict .
```

### Codex CLI

```text
plugins/codex/.codex-plugin/plugin.json   # Codex 插件清单
plugins/codex/skills/translate/           # skill（Codex 用 $translate）
plugins/codex/hooks/hooks.json            # 可选 hook
plugins/codex/scripts/                    # 后端与 hook 脚本副本
.agents/plugins/marketplace.json          # Codex marketplace
```

安装：

```bash
codex plugin marketplace add crafthm/translate
codex plugin add prompt@turbosnail-translate
```

Codex 没有 command 内联 shell，因此 skill 会要求模型：

1. 先确定插件根目录（`PLUGIN_ROOT` / `CODEX_PLUGIN_ROOT`，或 SKILL.md 上两级）；
2. 用带引号的 heredoc 调用 `scripts/translate.sh`；
3. 按输出协议展示译文并执行英文版。

### OpenCode

```bash
bash scripts/install-target.sh --target opencode
```

安装到：

```text
~/.config/opencode/commands/translate.md
~/.config/opencode/skills/translate-prompt/SKILL.md
```

OpenCode 的 command 支持内联 shell，因此 `/translate` 可以在模型执行前完成翻译。

### Pi

```bash
bash scripts/install-target.sh --target pi
```

安装到：

```text
~/.pi/agent/prompts/translate.md
~/.agents/skills/translate-prompt/SKILL.md
```

Pi 没有 command 内联 shell，skill/prompt 只能要求模型主动调用 shell。

## Windows：shell 如何执行

### 开发时

- 用 Git Bash（Git for Windows）或 WSL 运行：

  ```bash
  bash scripts/translate.sh "你好"
  ```

- 不要依赖 shebang（`#!/usr/bin/env bash`）或文件的可执行位；NTFS 上这两者都不可靠；
- 所有 `.sh` 保持 LF，`.gitattributes` 已设置 `*.sh text eol=lf`；
- 路径加引号，因为 `C:\Users\...` 或含空格的路径很常见；
- 在 Git Bash 中使用 POSIX 路径（`/c/Users/you/...`）。

### 安装后

Claude 插件与 Codex 插件里的 hook 都显式调用 bash：

```json
"command": "bash \"${CLAUDE_PLUGIN_ROOT}/scripts/on-prompt-submit.sh\""
```

```json
"commandWindows": "bash \"${PLUGIN_ROOT}/scripts/on-prompt-submit.sh\""
```

因此：

- Windows 必须安装 Git for Windows，并把 `bash.exe` 加入 `PATH`；
- 不能写成 `"command": "${PLUGIN_ROOT}/scripts/on-prompt-submit.sh"`，否则 Windows 不会执行；
- 脚本内部同样用 `bash "$SCRIPT"` 调用后端，而不是直接执行 `.sh`；
- 路径中出现 `"`、`$`、反引号、反斜杠或换行时，安装器会拒绝渲染，避免 shell 注入。

## 维护约定

- `scripts/translate.sh` 是唯一翻译实现，插件和适配器不得复制翻译逻辑；
- `plugins/codex/scripts/translate.sh` 与 `scripts/translate.sh` 必须逐字节一致，CI 用 `cmp` 校验；
- `plugins/codex/scripts/on-prompt-submit.sh` 同理；
- 发布新版本时递增 `.claude-plugin/plugin.json`、`plugins/codex/.codex-plugin/plugin.json`
  和 `.agents/plugins/marketplace.json` 中的 `version`；
- 修改根脚本后执行：

  ```bash
  cp scripts/translate.sh plugins/codex/scripts/translate.sh
  cp scripts/on-prompt-submit.sh plugins/codex/scripts/on-prompt-submit.sh
  ```

- 发布前运行：

  ```bash
  bash tests/test-translate.sh
  bash tests/test-adapters.sh
  git diff --check
  claude plugin validate --strict .
  ```
