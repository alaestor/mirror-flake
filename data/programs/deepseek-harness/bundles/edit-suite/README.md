# dsh-edit-suite

A DeepSeek Harness bundle: in-place message editing plus a system-prompt suite.

The message-editing half is adapted from
[dsh-edit-turn](https://github.com/DDDMUC/dsh-edit-turn) 0.6.6 (MIT,
(c) 2026 DDDMUC) with the in-place patch projection, the replay-mode
compatibility switches, and the schemastery Config surface removed; this build
depends on nothing outside Node's own modules and the services DSH mounts.
Reply edits therefore always take the replay splice - the only path this host
exposes. On top of it, the bundle adds the system-prompt suite: named global
prompts with a selectable default, per-session section overrides, and a
session-only extra block, edited and displayed through the
`system-prompt/assemble` waterfall.
The session you are typing into owns its prompt from the start. Above the chat,
in the header row that carries the agent preset, a label names the system-prompt
configuration this chat runs - the global default, the built-in `Default`, or a
named prompt. It is a read-out, not a control, because a chat's preset binds
when its first message is sent: hover states the name, its length in characters,
and that a new chat is needed to change it. On the new-session row, where a chat
can still be started, the control is a selector plus an Edit button for that
chat's preset, sections and extra block.
Once a chat has started, its preset is bound to the text it was born with: the
host's prompt admissions only append, so switching a running chat would leave
the model obeying the old prompt and the new one at once. Section overrides and
the extra block stay editable in a running chat.
`Default` is derived from the current client defaults and is never editable - it
can only be copied to a new named prompt - which is why it is also what every
field's Cancel button resets to.

## Install

Install this bundle directory through the Plugin Manager, then open the
bundle's page to manage prompts, session overrides, and editor settings.
Message editing appears as an edit action on assistant replies and as an edit
entry on user message rows.
The prompt label sits in the session header, beside the agent-preset label; the
selector and Edit sit on the new-session row - the place where a chat can still
be started.

## Layout

- `index.js` - the node half: loopback-only routes, the edit service, the prompt store.
- `client.js` - the browser half: edit actions, the in-place editor, the suite card, the composer preset selector, panel, and the bound-preset label.
- `cordis.patch.yml` - inserts the plugin row into the profile roster.

## License

MIT. The message-editing half derives from dsh-edit-turn (MIT, (c) 2026 DDDMUC).
