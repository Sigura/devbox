---
initiative: 000-run
repositories:
  - smile2impress/ml2claude-devbox
---

# Specification 001: Telegram bot on Bot API 10.5

## Objective

The Telegram bot (telegram/) uses the Bot API features that another bot (salve) already runs in
production and that fit a Claude Code session:

1. Rich messages: Claude can reply and edit in Markdown that Telegram renders itself.
2. Reply and quote context: Claude sees what a message replies to or quotes.
3. The status as a draft: in private chats, with a ⏹ button that interrupts Claude.
4. Command menu and topic links: set once by the daemon. The admin's commands are shown only to the
   admin, and a deep link leads to a project's topic.

## Context

- Claude Code answers with one `reply` call per answer. There is no token stream, so "streaming" here
  means the turn's status message (chat-core.ts), which is edited every 3 s.
- Before this change the bot sends text, MarkdownV2 or HTML, split at 4096 characters. Inbound
  messages carry no reply or quote context. The status is a message in every chat type. Each session
  calls `setMyCommands` with the admin's commands included.
- grammy 1.41 (types 3.25) has no types for rich messages. `bot.api.raw` calls any method.
- Bot API facts used, checked against https://core.telegram.org/bots/api on 2026-12-13
  (Bot API 10.5):
  - `sendRichMessage` and `editMessageText.rich_message` take `InputRichMessage {markdown}`, capped
    at 32768 "UTF-8 characters".
  - `Message.rich_message` holds blocks, and a rich message has no text.
  - `TextQuote.text` may be empty for a rich message. `TextQuote.rich_texts` was added in 10.4.
  - `sendMessageDraft` works in private chats only. A draft lasts 30 s, and `can_stop` sends the
    update `stopped_message_generation {chat, message_thread_id, draft_id}` (10.3).
  - `setMyCommands` takes a scope.
  - Topic links have the form `https://t.me/<bot>/<thread>` (10.4).
  - A deep link's `start` parameter may use `A-Za-z0-9_-`, up to 64 characters.

## Constraints

- The AGENTS.md invariants hold. `ours.ts` changes stay small, and chat-independent code goes in
  `chat-core.ts`. Telegram-specific pure helpers go in a new module, `rich.ts`, which `tg-patch.sh`
  and `lib/tg.sh` install like the other modules.
- Existing behaviour stays as it was: the `text`, `markdownv2` and `html` formats, groups' status
  messages, and the plain chat when topics are off.
- No new dependencies. Logs carry ids and sizes, never message text.
- Out of scope: 👍/👎 reactions as ratings, and the Remove, Continue, Other view and translate buttons.

## Acceptance criteria

1. `reply` and `edit_message` accept `format: "markdown"` and send it with `sendRichMessage` or
   `editMessageText` `rich_message.markdown`.
   - A reply over 32,000 UTF-8 bytes is split on paragraphs, never inside a fenced code block or a
     `<details>` block.
   - A code block bigger than one message closes and reopens its fence.
   - A reply with a single code block of 256 characters or fewer gets the 📋 Copy button.
   - The instructions to Claude prefer markdown.
2. A message that replies to or quotes another reaches Claude with `<replying_to message_id author>`
   after its text, and with the meta field `reply_to_message_id`.
   - The quote is used when there is one (`text`, else `rich_texts`). Otherwise the replied-to
     message's text, caption or rich blocks are used.
   - The text is cut at 1,500 characters. The bot's own messages are `author="you"`.
   - Replies to a topic's creation message are skipped.
   - `/po` in reply to a rich message reads its text.
3. In a private chat, the turn's status is a `sendMessageDraft` with one `draft_id` per turn.
   - The draft is refreshed at least every 15 s. A reply ends the draft, and the next update shows
     it again.
   - The final line is sent as a silent message. When Claude sent no reply, the turn summary carries
     it instead.
   - With Claude Code in tmux the draft has `can_stop`. The update is routed by the daemon by chat
     and topic. Its `draft_id` must match the current turn: the bot then sends Esc to Claude's pane
     and ends the turn with "⏹ Stopped after …".
   - Groups keep the edited status message.
   - A status that fails to send is retried at the edit pace, not in a tight loop.
4. The daemon sets the command menu, which sessions send in their hello.
   - It is set once per change: for `all_private_chats`, and for the admin's chat with `/projects`
     and `/devbox` added.
   - The session list and `/projects` show each topic's link.
   - `/start NAME` outside topics answers with the link to that project's topic, or says that the
     project has none yet.
5. `make check` passes. `tests/test_telegram.sh` covers 1–4 with the fake Bot API and tmux, and the
   module install tests include `rich.ts`.

## References

- https://core.telegram.org/bots/api (sendRichMessage, editMessageText, sendMessageDraft,
  MessageGenerationStopped, TextQuote, setMyCommands, createForumTopic)
- https://core.telegram.org/bots/api-changelog (9.3–10.5)
- https://core.telegram.org/bots/features#deep-linking
- telegram/README.md, "Changes against the original patch"
