---
description: 把提示词翻译成英文并展示，然后按英文内容执行
argument-hint: <要翻译并执行的提示词>
allowed-tools: Bash(bash:*)
---
下面这段是用户提示词的自动英文翻译，内容位于 <<<TRANSLATE_OUTPUT 与 TRANSLATE_OUTPUT>>> 之间：

<<<TRANSLATE_OUTPUT
!`bash "$HOME/.claude/scripts/claude-translate/translate.sh" <<'__CLAUDE_TRANSLATE_EOF_a91f__'
$ARGUMENTS
__CLAUDE_TRANSLATE_EOF_a91f__`
TRANSLATE_OUTPUT>>>

按顺序判断并执行下面的规则：

1. 若块内容以 `TRANSLATE_EMPTY` 开头：用户没有提供提示词。只回复一句简短说明，提示使用 `/translate <提示词>`，不要做其他事。

2. 若块内容以 `TRANSLATE_SKIPPED` 开头：原文本身就是英文，跳过翻译展示。直接执行标记之后的英文内容。

3. 若块内容以 `TRANSLATE_FAILED` 开头、为空、或明显不完整（例如 `TRANSLATE_OUTPUT>>>` 之后还残留着用户原文的片段）：
   - 先用 Bash 工具重试一次翻译，把用户原文通过带引号的 heredoc 传给脚本（自选一个原文中不会出现的分隔符），例如：
     bash "$HOME/.claude/scripts/claude-translate/translate.sh" <<'CLAUDE_FALLBACK_EOF_x7'
     <用户原文>
     CLAUDE_FALLBACK_EOF_x7
   - 若重试仍失败，则由你自己把用户请求准确翻译成英文，先展示译文，再按英文执行。

4. 正常情况下：
   - 先用如下格式**原样**展示译文（不要改写、不要补充、不要省略）：

     🌐 **English translation**
     > 译文的每一行

   - 然后**只依据该英文译文**完成用户请求。后续所有理解、答复和工具操作都以英文版为准。
   - 如果译文中仍出现大段中文（专有名词、引用原文除外），视为翻译不可靠，按第 3 条处理。
