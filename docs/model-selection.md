# `/translate` 翻译模型选择方案（修订版 2）

- 版本：0.3（草案）
- 日期：2026-12-02
- 状态：待评审
- 范围：`/translate` 命令、当前 coding agent 模型发现、翻译 API、设置、缓存与测试

---

## 1. 修订结论

本版修正了模型列表的语义：

1. `/translate api` 打开单选列表；
2. **列表中的“模型”来自当前 coding agent 的配置**，例如 Claude Code 当前配置的
   `deepseek-v4.1-flash-1017`、`qwen3.8-flash`、`qwen4-max`，或 Codex 当前
   `model_catalog_json` 中的模型；
3. **不再把 `Claude CLI`、`Codex CLI`、`Anthropic-compatible API` 当作模型名称
   列出来**。这些只是内部调用方式，用户不应看到；
4. 列表同时提供翻译 API：
   - Google Cloud Translation
   - Microsoft Azure Translator
   - Amazon Translate
5. 列表包含 `API 设置…`，用于配置上述 API 的 Key、Region、Endpoint；
6. `Auto` 使用当前 coding agent 的默认模型，不跨 Agent 选择，也不静默切换到
   其他模型或云翻译 API。

示例：在 Claude Code 中运行 `/translate api`：

```text
选择翻译模型

  当前 Agent 模型
  ✓ Auto                         当前默认：deepseek-v4.1-flash-1017
    deepseek-v4.1-flash-1017
    qwen3.8-flash
    qwen4-max
    kimi-k3.1-pro

  翻译 API
    Google Cloud Translation     未配置
    Microsoft Azure Translator   未配置
    Amazon Translate             未配置
    ⚙ API 设置…                  配置 Key、Region、Endpoint

  输入 q 取消
```

在 Codex 中运行 `/translate api`：

```text
选择翻译模型

  当前 Agent 模型
  ✓ Auto                         当前默认：deepseek-v4.1-flash-1017
    deepseek-v4.1-flash-1017
    qwen3.8-flash
    qwen4-max
    kimi-k3.1-pro

  翻译 API
    Google Cloud Translation     未配置
    Microsoft Azure Translator   未配置
    Amazon Translate             未配置
    ⚙ API 设置…                  配置 Key、Region、Endpoint
```

同一个 `/translate` 命令在不同宿主中显示不同模型，这是预期行为。

---

## 2. 为什么不能列出 CLI 名称

`Claude CLI`、`Codex CLI` 是翻译的执行通道，不是用户可选择的模型。用户在宿主中
看到的是：

- Claude Code 当前配置的模型；
- Codex 当前配置的模型；
- OpenCode、Pi 当前配置的模型。

因此列表必须读取**当前 Agent 自己的模型配置**，而不是把插件支持的 backend 名称
列成模型。内部可以继续存在 `claude`、`codex` backend，但不能出现在用户界面的
模型名称中。

正确的分层是：

```text
用户界面：当前 Agent 的模型名 / 翻译 API 名
                 │
                 ▼
选择解析：agent-model / google / azure / amazon / auto
                 │
                 ▼
内部后端：claude -p / codex exec / HTTP API
```

---

## 3. AUTO 的调用原则

### 3.1 定义

`Auto` 的含义是：

> 使用当前 coding agent 配置的默认模型进行翻译。

不是：

- “优先使用 Claude CLI”；
- “优先使用 Codex CLI”；
- “按 Google/Azure/Amazon 顺序自动切换”；
- “当前模型失败后自动换另一个模型”。

### 3.2 解析顺序

`Auto` 按以下顺序确定模型：

1. 识别当前 Agent（Claude、Codex、OpenCode、Pi 等）；
2. 如果宿主通过环境变量暴露当前会话模型，优先使用该模型；
3. 否则读取该 Agent 的配置默认模型：
   - Claude Code：`settings.json` 中的 `ANTHROPIC_MODEL` / `model` 映射；
   - Codex：`~/.codex/config.toml` 中的 `model`；
   - OpenCode / Pi：各自配置中的默认模型；
4. 使用与当前 Agent 相同的 provider、Base URL、认证方式调用翻译；
5. 如果默认模型无法确定或调用失败，返回 `TRANSLATE_ERROR`；
6. 不自动切换到其他 Agent 模型；
7. 不自动切换到 Google/Azure/Amazon，除非用户显式选择了它们。

### 3.3 为什么不做跨模型回退

- 不同模型的成本、速度、隐私边界不同；
- 不同 Agent 可能使用不同的 provider 和计费方式；
- 用户选择 `Auto` 是为了“跟随当前 Agent”，不是为了“任意可用后端”；
- 静默切换会让译文质量和数据去向不可解释。

如果用户希望使用云翻译 API，必须显式选择 Google、Azure 或 Amazon。

### 3.4 与“严格模式”的关系

- `Auto`：确定性使用当前 Agent 默认模型；失败即报错；
- 选择具体模型：必须使用该模型；失败即报错；
- 选择 Google/Azure/Amazon：必须使用该 API；失败即报错。

所有显式选择都采用严格模式。

---

## 4. 列表结构

### 4.1 第一组：当前 Agent 模型

动态读取，不硬编码厂商模型名。建议字段：

```text
model_id | display_name | is_default | available | context_note
```

显示规则：

- 使用配置中的 display name；没有则使用模型 ID；
- 去掉仅用于上下文的 `[1M]` / `[1m]` 后缀，但在描述中注明；
- 去重后按配置顺序排列；
- 默认模型标记为 `Auto` 或 `✓`；
- 当前 Agent 无法发现模型时，至少显示 `Auto`，并在描述中说明原因。

### 4.2 第二组：翻译 API

这一组不是“模型”，而是专用翻译服务：

| 名称 | profile | 设置项 |
|---|---|---|
| Google Cloud Translation | `google` | API Key、Endpoint |
| Microsoft Azure Translator | `azure` | Key、Region、Endpoint |
| Amazon Translate | `amazon` | Access Key、Secret Key、Session Token、Region、Endpoint |

这些 API 继续使用现有固定模型标识：

- `google-translate-v2`
- `azure-translator-v3`
- `amazon-translate`

### 4.3 第三组：设置

`API 设置…` 打开二级列表，可配置：

- Google Cloud Translation；
- Microsoft Azure Translator；
- Amazon Translate；
- 当前 Agent 模型的可选覆盖（仅当宿主支持模型 ID 输入时）。

设置页不把 Key 显示为明文。

---

## 5. 当前 Agent 模型发现

### 5.1 统一接口

适配器向 `translate.sh` 传入当前 Agent 标识，例如：

```text
TRANSLATE_AGENT=claude
TRANSLATE_AGENT=codex
TRANSLATE_AGENT=opencode
TRANSLATE_AGENT=pi
```

`translate.sh` 根据 Agent 类型读取对应配置，统一输出：

```text
TRANSLATE_MENU agent=claude default=deepseek-v4.1-flash-1017
model deepseek-v4.1-flash-1017 display="deepseek-v4.1-flash-1017" default=1 available=1
model qwen3.8-flash display="qwen3.8-flash" default=0 available=1
model qwen4-max display="qwen4-max" default=0 available=1
model kimi-k3.1-pro display="kimi-k3.1-pro" default=0 available=1
api google label="Google Cloud Translation" configured=0
api azure label="Microsoft Azure Translator" configured=0
api amazon label="Amazon Translate" configured=0
action settings label="API 设置…"
TRANSLATE_MENU_END
```

### 5.2 Claude Code

读取来源：

- 当前环境变量：
  - `ANTHROPIC_MODEL`
  - `ANTHROPIC_DEFAULT_HAIKU_MODEL`
  - `ANTHROPIC_DEFAULT_SONNET_MODEL`
  - `ANTHROPIC_DEFAULT_OPUS_MODEL`
  - `ANTHROPIC_DEFAULT_FABLE_MODEL`
  - 对应的 `*_NAME` 显示名变量；
- `~/.claude/settings.json` 中的 `env` 和 `model`；
- 如宿主暴露当前会话模型，则优先使用。

处理规则：

- 去掉 `[1M]` / `[1m]` 后缀用于显示；
- 使用 `*_MODEL_NAME` 作为 display name；
- 去重；
- 默认模型优先使用当前环境变量，其次使用 settings 中的 `model` 映射。

### 5.3 Codex

读取来源：

- `~/.codex/config.toml` 的 `model`；
- `model_catalog_json` 指向的 JSON 文件中的 `models[]`；
- `models[].slug` 作为模型 ID；
- `models[].display_name` 作为显示名；
- `visibility` 为 `list` 的模型才展示；
- 如果 catalog 不存在，则至少展示 `model` 一项。

不使用 `codex --help` 或 CLI 名称作为模型列表来源。

### 5.4 OpenCode / Pi

- 由各自适配器读取当前配置；
- 统一转换为 `model_id|display_name|is_default`；
- 如果配置格式暂不支持，列表只显示 `Auto` 和翻译 API，并在 `--status` 中说明
  “无法读取当前 Agent 模型列表”。

MVP 必须完整支持 Claude Code 和 Codex；OpenCode/Pi 至少保证不显示错误的
CLI 名称，并在无法发现时明确提示。

---

## 6. `/translate api` 交互

### 6.1 主流程

1. 用户运行 `/translate api`；
2. 适配器调用 `translate.sh --menu` 或把 `api` 作为 stdin；
3. 脚本输出 `TRANSLATE_MENU`；
4. 适配器用宿主单选工具展示：
   - 当前 Agent 模型；
   - 翻译 API；
   - API 设置；
5. 用户选择模型：
   - 保存当前 Agent 的模型选择；
   - 之后 `/translate <提示词>` 使用该模型；
6. 用户选择翻译 API：
   - 如果未配置，进入设置页；
   - 配置并测试成功后保存；
7. 用户选择 `Auto`：
   - 清除该 Agent 的具体模型选择；
   - 后续按 §3 使用当前 Agent 默认模型。

### 6.2 选择保存

按 Agent 分开保存，避免在 Claude Code 中选择的模型被 Codex 误用：

```ini
# ${XDG_CONFIG_HOME:-~/.config}/claude-translate/selection
TRANSLATE_AGENT_MODEL_CLAUDE=deepseek-v4.1-flash-1017
TRANSLATE_AGENT_MODEL_CODEX=qwen4-max
TRANSLATE_AGENT_SERVICE_CLAUDE=agent
TRANSLATE_AGENT_SERVICE_CODEX=agent
```

当选择 Google/Azure/Amazon 时：

```ini
TRANSLATE_AGENT_SERVICE_CLAUDE=google
```

翻译 API 的凭证保存在：

```text
${XDG_CONFIG_HOME:-~/.config}/claude-translate/credentials
```

权限 `0600`，目录 `0700`。

### 6.3 选择不存在的模型

如果保存的模型不在当前 Agent 的模型列表中：

```text
TRANSLATE_ERROR: selected model "xxx" is not configured in the current agent.
Run /translate api to choose another model.
```

不自动替换为其他模型。

---

## 7. 类似 `/models` 的实现边界

自定义 command/skill 不能调用宿主内置 `/models` 的原生组件。方案使用宿主的用户
选择工具实现等价单选：

| 宿主 | 首选实现 | 回退 |
|---|---|---|
| Claude Code | `AskUserQuestion` 单选 | 编号列表 |
| Codex | `request_user_input`（当前版本/模式可用时） | 编号列表 |
| OpenCode | 宿主用户选择工具 | 编号列表 |
| Pi | 宿主用户选择工具 | 编号列表 |

不在 command 的 `` !`...` `` 预执行阶段启动 `fzf`、`whiptail` 或 `dialog`，原因：

- 预执行 shell 不保证 TTY；
- 键盘输入可能被宿主截获；
- Windows/Git Bash 兼容性差；
- 会破坏输出协议。

---

## 8. API 设置

### 8.1 设置页字段

```text
Google Cloud Translation
  API Key:        ****abcd
  Endpoint:       https://translation.googleapis.com
  [测试连接] [保存] [清除]

Microsoft Azure Translator
  Key:            ****abcd
  Region:         eastus
  Endpoint:       https://api.cognitive.microsofttranslator.com
  [测试连接] [保存] [清除]

Amazon Translate
  Access Key ID:  ****abcd
  Secret Key:     ****abcd
  Session Token:  （可选）
  Region:         us-east-1
  Endpoint:       https://translate.us-east-1.amazonaws.com
  [测试连接] [保存] [清除]
```

### 8.2 设置协议

```text
TRANSLATE_SETTINGS profile=google state=unconfigured
field TRANSLATE_GOOGLE_API_KEY label="API Key" type=secret required=1
field TRANSLATE_GOOGLE_ENDPOINT label="Endpoint" type=text required=0 default="https://translation.googleapis.com"
TRANSLATE_SETTINGS_END
```

保存通过 stdin，不把密钥放在命令行参数里：

```bash
bash "$script" --save-settings google <<'__TRANSLATE_SETTINGS_EOF_x7__'
TRANSLATE_GOOGLE_API_KEY=...
TRANSLATE_GOOGLE_ENDPOINT=https://translation.googleapis.com
__TRANSLATE_SETTINGS_EOF_x7__
```

保存后调用：

```bash
bash "$script" --test-profile google
```

测试失败时展示原因，由用户决定是否仍然保存。

### 8.3 支持的管理命令

| 命令 | 用途 |
|---|---|
| `--menu` | 输出当前 Agent 的模型/API 菜单 |
| `--settings <profile>` | 输出设置字段和当前状态 |
| `--save-settings <profile>` | 从 stdin 读取白名单配置并保存 |
| `--set-profile <profile>` | 保存当前 Agent 的翻译服务选择 |
| `--set-agent-model <id>` | 保存当前 Agent 的模型选择 |
| `--test-profile <profile>` | 测试连通性，不翻译 |
| `--list-models` | 纯文本输出菜单，不交互 |

所有管理命令都不读取、不翻译用户提示词。

---

## 9. 内部调用方式

### 9.1 当前 Agent 模型

用户选择的是模型，内部仍可使用 Agent 对应的 CLI 或 API：

- Claude Code：优先使用当前 Anthropic-compatible endpoint + 模型 ID；
  必要时使用 `claude -p --model <id>`；
- Codex：使用 `codex exec --model <id>`；
- OpenCode/Pi：使用各自非交互调用方式。

CLI 名称不出现在列表中，只出现在调试日志和 `--status` 的内部细节里。

### 9.2 Codex 调用

```bash
# 逻辑示意；实际用数组传参
timeout "$TRANSLATE_TIMEOUT" codex exec \
  --ephemeral \
  --skip-git-repo-check \
  --sandbox read-only \
  --color never \
  -C "$tmp_dir" \
  --model "$model_id" \
  -o "$out_file" \
  - <<'PROMPT_EOF'
You are a precise translation engine. Output only the translation.
...
PROMPT_EOF
```

要求：

- `-o` 只读取最终回复；
- `--ephemeral` 不保存会话；
- `-C` 指向一次性空目录；
- `--sandbox read-only` 禁止写入；
- 超时、空输出、非零退出都视为失败。

### 9.3 当前 Agent 模型与 Auto 的区别

- `Auto`：不保存具体模型，运行时读取当前 Agent 默认模型；
- 具体模型：保存 `TRANSLATE_AGENT_MODEL_<AGENT>=<model-id>`，显式调用该模型。

---

## 10. 缓存、META、统计与状态

### 10.1 META

```text
TRANSLATE_META lang=zh name=Chinese target=English source=agent agent=claude model_id=deepseek-v4.1-flash-1017 cached=0
```

选择 Google 时：

```text
TRANSLATE_META lang=zh name=Chinese target=English source=api engine=google model_id=google-translate-v2 cached=0
```

### 10.2 缓存键

```text
PROTOCOL_VERSION | AGENT | SOURCE | MODEL_ID | TARGET | TEXT
```

`Auto` 解析出的实际模型必须进入缓存键；否则同一次文本在 Agent 默认模型变化后
会错误命中旧缓存。

### 10.3 统计

统计 TSV 在末尾追加：

- `agent`
- `source`
- `model_id`

`--stats` 增加：

```text
agents: claude=12 codex=3
sources: agent=10 google=5
```

### 10.4 状态

`/translate status` 显示：

```text
agent:           claude
selected:        Auto
resolved model:  deepseek-v4.1-flash-1017
model source:    settings.json / ANTHROPIC_MODEL
fallback:        none (Auto does not switch models)
```

---

## 11. 适配器改动

### 11.1 Claude / OpenCode command

规则新增：

0. 若注入块以 `TRANSLATE_MENU` 开头：
   - 不翻译菜单内容；
   - 用宿主单选工具展示；
   - 选择后调用 `translate.sh --set-profile` / `--set-agent-model`；
   - 若返回 `TRANSLATE_SETTINGS`，进入设置流程；
   - 展示结果并停止。

补充：

- `TRANSLATE_ERROR`：展示并停止；
- `TRANSLATE_META`：翻译内容仍只取 fences 内文本，新增字段只用于展示和调试。

Claude command 的 `allowed-tools` 需加入用户选择工具，例如：

```yaml
allowed-tools: Bash(bash:*), AskUserQuestion
```

具体工具名按宿主版本调整。

### 11.2 Codex / Pi skill

skill 规则补充：

- 菜单优先使用宿主单选工具；
- 没有工具时输出编号列表；
- 用户回复编号后调用保存命令；
- 不得猜测用户选择；
- 不得把 `Claude CLI`、`Codex CLI` 写入列表。

### 11.3 安装器

- `plugins/codex/scripts/translate.sh` 与 `scripts/translate.sh` 保持一致；
- 适配器渲染后仍保留随机 heredoc；
- 安装后的脚本能读取当前 Agent 的模型配置。

---

## 12. 安全与隐私

1. **模型名称只来自当前 Agent 配置**，避免显示误导性的 backend 名称。
2. **不执行任意命令。** profile/API/settings key 都是白名单。
3. **密钥不写日志。** 菜单、状态、错误只显示掩码。
4. **配置文件隔离。** 选择写入 `selection`，密钥写入 `credentials`；都使用受控权限。
5. **Auto 不跨 provider。** 不因当前模型失败而把原文发送到 Google/Azure/Amazon。
6. **模型调用隔离。** Codex 在空目录、只读 sandbox 中运行；Claude 禁用工具。

---

## 13. 测试计划

### 13.1 模型发现

- Claude settings/environment 中的模型能被正确解析、去重和显示；
- Codex `model` 与 `model_catalog_json` 能被正确解析；
- 列表中不出现 `Claude CLI`、`Codex CLI`、`Anthropic-compatible API` 作为模型名；
- 当前 Agent 无法读取配置时只显示 Auto 和翻译 API，并给出原因；
- 不同 Agent 显示各自模型列表。

### 13.2 Auto 行为

- Auto 使用当前 Agent 默认模型；
- Auto 不使用其他 Agent 的模型；
- Auto 在当前模型失败时返回 `TRANSLATE_ERROR`，不切换到 Google/Azure/Amazon；
- Agent 默认模型变化后缓存键变化；
- 显式选择模型时使用该模型，不做回退。

### 13.3 菜单与设置

- `/translate api` 返回 `TRANSLATE_MENU`，不翻译；
- 菜单包含当前 Agent 模型、三个翻译 API 和 `API 设置…`；
- 选择未配置 API 时进入设置；
- 保存后重新打开菜单状态正确；
- 设置密钥不出现在 stdout/stderr；
- credentials 权限为 `0600`；
- 清除设置只影响对应 API。

### 13.4 适配器与安装

- 所有适配器包含菜单和 `TRANSLATE_ERROR` 规则；
- 没有单选工具时编号回退可完成选择；
- 安装后的脚本路径可执行菜单；
- shellcheck、Bash 3.2、macOS、Git Bash 和 Windows CI 子集通过。

---

## 14. 实施阶段

### 阶段 0：评审

确认：

- 是否接受“模型列表只来自当前 Agent 配置”；
- Auto 是否严格跟随当前 Agent 默认模型；
- OpenCode/Pi 的模型发现优先级；
- 是否允许通过选择器保存密钥。

### 阶段 1：模型发现

1. 实现 Claude 配置解析；
2. 实现 Codex `config.toml` + catalog 解析；
3. 定义 OpenCode/Pi 适配接口；
4. 输出统一的 `TRANSLATE_MENU`。

### 阶段 2：选择与设置

1. 实现按 Agent 分开的选择持久化；
2. 实现 API 设置页和连通性测试；
3. 实现 `TRANSLATE_ERROR`；
4. 更新 META、缓存、统计和状态。

### 阶段 3：调用与适配器

1. 接入当前 Agent 模型调用；
2. 保持 Claude/Codex/OpenCode/Pi 适配器一致；
3. 更新 README 和安装文档；
4. 版本号升至 `1.2.0`，`PROTOCOL_VERSION` 升至 `3`。

---

## 15. 待评审决策

| 决策 | 推荐 | 备选 |
|---|---|---|
| 列表中的模型来源 | **当前 Agent 配置** | 手动维护固定模型表 |
| Auto 的语义 | **当前 Agent 默认模型，严格不切换** | 允许回退到云 API |
| 是否显示 CLI/backend 名称 | **不显示** | 仅在调试状态中显示 |
| 选择是否按 Agent 分开保存 | **是** | 全局共用一个模型 |
| 是否允许选择器保存密钥 | **允许，credentials 0600** | 只显示 export 命令 |
| OpenCode/Pi 首版范围 | **至少 Auto + API，不显示错误模型名** | 完整模型发现后再发布 |

---

## 16. 结论

修订后的模型列表不再列 `Claude CLI`、`Codex CLI`，而是：

- 当前 coding agent 配置的模型；
- Google Cloud Translation；
- Microsoft Azure Translator；
- Amazon Translate；
- `API 设置…`。

`Auto` 的原则是：

> 使用当前 coding agent 的默认模型，使用同一 provider 和认证方式；失败时不切换
> 到其他模型或云 API，直接报错并提示重新选择。

这样列表语义、调用行为和隐私边界都保持一致。
