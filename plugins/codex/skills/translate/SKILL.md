---
name: translate
description: Translate a non-English prompt into English, show the translation, then carry out the English version. Use when the user writes in a non-English language and expects the work to be done in English, or explicitly asks to translate the prompt before acting on it.
allowed-tools: Bash(bash:*)
disable-model-invocation: true
---

The translator is this plugin's `scripts/translate.sh`. Resolve the plugin root before running it:

- If `PLUGIN_ROOT` or `CODEX_PLUGIN_ROOT` is set in the environment, use it.
- Otherwise this file is `<plugin-root>/skills/translate-prompt/SKILL.md`, so the plugin root is two directories above this file. Use the absolute path of this SKILL.md that the client gave you.

If the user's invocation arguments are exactly `status`, do not translate it. Run the translator's status command and show its output unchanged:

```bash
bash "$plugin_root/scripts/translate.sh" --status
```

Otherwise, run the shared translator with the user's text on stdin and a quoted heredoc. Pick a delimiter that does not appear in the text; the example uses one reserved for this adapter:

```bash
plugin_root="${PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-}}"
# If plugin_root is empty, replace the next line with the absolute plugin root.
[ -n "$plugin_root" ] || plugin_root="/absolute/path/to/prompt-translate"

bash "$plugin_root/scripts/translate.sh" --meta <<'__TRANSLATE_INPUT_EOF_a91f__'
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
