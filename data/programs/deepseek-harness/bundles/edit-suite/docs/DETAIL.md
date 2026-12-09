# Edit suite

Edit any message in place, and edit the system prompt every session runs with.

## Message editing

- Every assistant reply gets an edit action in its action strip; every user message gets an edit entry on its row (user messages have no official action slot, so the entry lives on the DOM row).
- Saving replaces the message in place: the turn stays where it is, later turns are untouched, and the append-only session log grows by one small record. The log is never rewritten.
- Reply edits take the replay splice - the path this host exposes - so the turns after the edit are replayed against the corrected text.
- An edit marker text (configurable on the plugin page) is written into the log, so the plugin's own writes stay recognisable.
- With the confirm option on, saving asks for a second confirmation first.

## System prompt suite

- Save named prompts and pick one as the default; the default is inserted as its own section at the end of every session's system prompt.
- For one session at a time, inspect the prompt in effect: each section is shown with the source it came from, individual sections can be overridden in place, overrides can be cleared, and a session-only extra block can be appended after everything else.
- Above the chat, in the session header, a label carries the name of the system-prompt configuration the session runs (the global default, the built-in `Default`, or a named prompt) - the same row that carries the agent preset. Hover states the name, its length in characters once the chat has started, and why it is fixed. It is not a control: a chat that is running has no preset choice left to make, so the header reports and does not offer.
- The name refreshes itself: the binding appears at the first message and only the server sees that moment, so an unbound session is re-read every few seconds (only while the tab is visible) and the label renames itself the moment the chat binds.
- On the new-session row, where a chat can still be started, the control is a preset selector and an Edit button that opens that chat's preset, sections and extra block in the window you are already in.
- The preset is bound at the session's first assembly - the moment its first message is sent - to the name and the text it appended. Switching a running chat is refused (409): the host's prompt admissions only append, so a switch would leave the model obeying the old text and the new one at once, cleaned up only by a compaction rebuild. Clearing all edits of a session is the one way to decide its prompt again. Section overrides and the extra block stay editable in a running chat, because a text change under a stable section name is the case the host announces with a replacement notice.
- `Default` is not a stored prompt. It is the prompt this session would carry with nothing appended, read live from the current client defaults, so it follows every change to the client's own preset. It cannot be edited or deleted: copying it saves its text as a new named prompt you can edit.
- Every editable field has a Cancel button that puts the field back to its own default - the stored prompt text, the host's section text, the saved extra block, the shipped setting - without saving anything. Closing is a separate button.
- Prompt text is inserted literally: `{{...}}` inside it never throws an assembly.

## Limits

- Loopback only: the plugin's routes serve 127.0.0.1 and refuse other hosts, so editing works while the DSH web GUI is reachable from this machine.
- An edited message that carried attachments loses them, unless the deployment mounts an attachment store that can keep them.
- The session picker lists live sessions only; a session that is not open needs its id typed in manually.
- A single prompt or message stays under 200000 characters.
 - A named prompt is a template, not a live document: editing it changes the chats that start from now on, never a chat that already bound it. The suite card's Copy on a bound session forks the text that chat was born with into a new name.
 - Sessions that existed before this plugin version bind at their first assembly after the host restarts, on the text they are running with then.
 - Every session stores its binding, so `prompts.json` grows by one prompt copy per started session (each bounded by the 200000-character limit).
 - Opening the prompt view never binds a session: the preview assembles read-only, so only sending a message decides a chat's prompt.
 - The in-chat prompt panel keeps itself inside the window: it opens into the room available on its side, flips to the other side when that side is too short, and scrolls its body, so on a short window the head and the tabs stay reachable. The suite page is the roomy view of the same data.
