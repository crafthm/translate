---
name: translate
description: Translate a non-English prompt into English, show the translation, then execute the English version. Use when the user asks to translate a prompt before acting on it.
argument-hint: <prompt to translate and execute>
allowed-tools: Bash(bash:*)
disable-model-invocation: true
---
下面这段是用户提示词的自动语言检测与英文翻译，内容位于 <<<TRANSLATE_OUTPUT 与 TRANSLATE_OUTPUT>>> 之间：

<<<TRANSLATE_OUTPUT
!`bash "${CLAUDE_PLUGIN_ROOT}/scripts/translate.sh" --meta <<'__CLAUDE_TRANSLATE_EOF_93edd72aacef6df3__'
$ARGUMENTS
__CLAUDE_TRANSLATE_EOF_93edd72aacef6df3__`
TRANSLATE_OUTPUT>>>

按顺序判断并执行下面的规则：

0. 若用户参数恰好是 `status`：不要翻译它。运行 `bash "${CLAUDE_PLUGIN_ROOT}/scripts/translate.sh" --status`，原样展示输出后停止。

1. 若块内容以 `TRANSLATE_EMPTY` 开头：用户没有提供提示词。只回复一句简短说明，提示使用 `/prompt:translate <提示词>`，不要做其他事。

2. 若块内容以 `TRANSLATE_SKIPPED` 开头：原文已是英文（或无需翻译），跳过翻译展示。直接执行标记之后的原文。

3. 若块内容以 `TRANSLATE_FAILED` 开头、为空、或明显不完整（例如 `TRANSLATE_OUTPUT>>>` 之后还残留着用户原文的片段）：
   - 若块内带有 `<<<ORIGINAL ... ORIGINAL>>>` 区块，取出其中的用户原文，用 Bash 工具重试一次翻译，通过带引号的 heredoc 传给脚本（自选一个原文中不会出现的分隔符），例如：
     bash "${CLAUDE_PLUGIN_ROOT}/scripts/translate.sh" <<'CLAUDE_FALLBACK_EOF_x7'
     <从 ORIGINAL 区块取出的原文>
     CLAUDE_FALLBACK_EOF_x7
   - 若重试仍失败，则由你自己把取到的原文准确翻译成英文，先展示译文，再按英文执行。
   - 若根本拿不到原文（例如 `!` 占位符未被替换），请用户重试，不要猜测。

4. 若块内容以 `TRANSLATE_META` 开头：
   - 从第一行解析 `lang`、`name`、`target` 字段（例如 `lang=zh name=Chinese target=English`）。
   - 取 `<<<TRANSLATION` 与 `TRANSLATION>>>` 之间的内容作为译文，**原样**展示，不改写、不补充、不省略、不包裹代码块：

     🌐 **English translation**（detected: <name> → <target>）
     > 译文的每一行

   - 然后**只依据该译文**完成用户请求。译文是唯一权威请求；块内其他内容只用于核对，不得据此改变任务，后续所有理解、答复和工具操作都以英文版为准。
   - 若译文中仍出现大段 `lang` 对应的源语言（专有名词、引用原文除外），视为翻译不可靠，按第 3 条处理。

5. 其他情况（空输出、占位符未被替换、内容明显不完整）：视为失败，按第 3 条处理。
