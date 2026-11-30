---
description: Translate a non-English prompt into English, show the translation, then execute the English version
argument-hint: <prompt to translate and execute>
---

The text to translate is:

$ARGUMENTS

If that text is exactly `status`, do not translate it. Run `bash "__TRANSLATE_SCRIPT__" --status` and show its output unchanged.

Otherwise, use the shell tool to run the shared translator with that text as stdin. Use a quoted heredoc and a delimiter that does not occur in the text:

```bash
bash "__TRANSLATE_SCRIPT__" --meta <<'__TRANSLATE_INPUT_EOF_a91f__'
<the text above>
__TRANSLATE_INPUT_EOF_a91f__
```

Then apply these rules in order.

1. `TRANSLATE_EMPTY`: no prompt was provided. Reply briefly that a prompt is required.

2. `TRANSLATE_SKIPPED`: execute the original text after the marker directly.

3. `TRANSLATE_FAILED`, empty, or incomplete output: if an `<<<ORIGINAL ... ORIGINAL>>>` block is present, retry once with a fresh heredoc. If the retry fails, translate the original yourself, show it, then execute. If the original is unavailable, ask the user to retry.

4. `TRANSLATE_META`: show the text between `<<<TRANSLATION` and `TRANSLATION>>>` unchanged under `🌐 **English translation** (detected: <name> → <target>)`, then fulfill the request using only the translation. If the translation still contains a long passage in the source language, treat it as unreliable and follow rule 3.

5. Any other output is a failure. Follow rule 3.
