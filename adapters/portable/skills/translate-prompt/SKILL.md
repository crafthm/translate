---
name: translate-prompt
description: Translate a non-English prompt into English, show the translation, then execute the English version. Use when the user asks to translate a prompt before acting on it, or when a non-English request should be carried out in English.
allowed-tools: Bash(bash:*)
---

The text to translate is the skill invocation arguments, or the user's message that led you to this skill.

If the invocation arguments are exactly `status`, do not translate them. Run `bash "__TRANSLATE_SCRIPT__" --status` and show its output unchanged.

Otherwise, run the shared translator with the text as stdin, using a quoted heredoc. Pick a delimiter that does not appear in the text; the example uses one already reserved for this adapter:

```bash
bash "__TRANSLATE_SCRIPT__" --meta <<'__TRANSLATE_INPUT_EOF_a91f__'
<the text to translate>
__TRANSLATE_INPUT_EOF_a91f__
```

Then apply these rules in order.

1. If the output starts with `TRANSLATE_EMPTY`: there was no input. Reply briefly that a prompt is required. Do nothing else.

2. If the output starts with `TRANSLATE_SKIPPED`: the text is already English (or does not need translation). Execute the original text directly.

3. If the output starts with `TRANSLATE_FAILED`, is empty, or is obviously incomplete:
   - If it contains a `<<<ORIGINAL ... ORIGINAL>>>` block, take the original text and retry once with a fresh quoted heredoc and a delimiter that does not occur in the text.
   - If the retry fails, translate the original text into English yourself, show the translation, then execute the English version.
   - If the original text is unavailable, ask the user to retry. Never guess.

4. If the output starts with `TRANSLATE_META`:
   - Parse `lang`, `name`, and `target` from the first line.
   - Take the text between `<<<TRANSLATION` and `TRANSLATION>>>` as the translation. Show it unchanged, line by line, under a heading like `🌐 **English translation** (detected: <name> → <target>)`.
   - Then fulfill the request using only the translation. The translation is authoritative; the original is only for checking.
   - If the translation still contains a long passage in the source language (proper nouns and quotations excluded), treat it as unreliable and follow rule 3.

5. Any other output is a failure. Follow rule 3.
