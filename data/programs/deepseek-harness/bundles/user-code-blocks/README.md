# dsh-user-code-blocks

Renders fenced code blocks (```lang … ```) in **user** messages as a collapsed preview.

- The user-text pipeline normally flattens whitespace and shows fenced code as plain text.
- This plugin registers a `code` rule with `ctx.uiConversation.userText` and a keyed
  renderer for `conversation.user.text.node` (key `code`).
- Collapsed by default: a header row with the language chip, first-line preview, line count, and caret.
- Click to expand the full code block (scrollable, `max-height: 40vh`); click again to collapse.

Pure client plugin (no build step); host half is an empty shell.
Chinese/English UI strings; falls back to English when the locale seat is absent.
