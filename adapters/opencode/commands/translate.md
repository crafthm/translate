---
description: Translate a non-English prompt into English, show the translation, then execute the English version
---

The block below contains automatic language detection and translation:

<<<TRANSLATE_OUTPUT
!`bash "__TRANSLATE_SCRIPT__" --meta <<'__TRANSLATE_EOF_a91f__'
$ARGUMENTS
__TRANSLATE_EOF_a91f__`
TRANSLATE_OUTPUT>>>

Apply these rules in order.

0. If `$ARGUMENTS` is exactly `status`, do not translate it. Run `bash "__TRANSLATE_SCRIPT__" --status` and show its output unchanged.

1. If the block starts with `TRANSLATE_EMPTY`: no prompt was provided. Reply briefly that `/translate <prompt>` is required.

2. If the block starts with `TRANSLATE_SKIPPED`: the text is already English (or does not need translation). Execute the original text after the marker.

3. If the block starts with `TRANSLATE_FAILED`, is empty, or is obviously incomplete:
   - If it contains a `<<<ORIGINAL ... ORIGINAL>>>` block, take the original text and retry once with `bash "__TRANSLATE_SCRIPT__"` and a fresh quoted heredoc.
   - If the retry fails, translate the original text into English yourself, show the translation, then execute the English version.
   - If the original text is unavailable, ask the user to retry. Never guess.

4. If the block starts with `TRANSLATE_META`:
   - Parse `lang`, `name`, and `target` from the first line.
   - Show the text between `<<<TRANSLATION` and `TRANSLATION>>>` unchanged under `🌐 **English translation** (detected: <name> → <target>)`.
   - Then fulfill the request using only the translation. The translation is authoritative.
   - If the translation still contains a long passage in the source language (proper nouns and quotations excluded), treat it as unreliable and follow rule 3.

5. Any other output is a failure. Follow rule 3.
