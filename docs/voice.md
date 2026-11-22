# Voice messages in Telegram (`TG_VOICE`)
Speak to Claude instead of typing: a voice message, an audio file or a video note sent to the
project's topic is turned into text on this machine (Whisper) and reaches Claude as your message.
English only. Off by default. The transcription runs locally: the audio goes to no other service.

## Turn it on
```bash
devbox up --voice on           # or TG_VOICE=on in .devbox.conf; devbox restart --voice on for a container that exists
devbox tg restart              # downloads the weights, starts the engine in the Telegram container
```
`devbox tg up --voice on` and `devbox tg restart --voice on` save the setting too. `--voice off` (or
`TG_VOICE=off`) and `devbox tg restart` turn it off: Claude then gets the audio as an attachment.

The first start takes a while: the weights (1.5 GB with a GPU, 0.5 GB without one) go into
`~/.devbox/tg-models`, and the engine's env (3.4 GB) into `~/.devbox/tg-polish`. `devbox tg logs`
shows the progress, and `devbox doctor` has a `voice:` line once it is on.

## In the chat
- You send a voice message. The text goes to Claude, and comes back to you as
  `🎙 Heard, sent to Claude:` with 📋 Copy, to paste, edit and send again when it was heard wrong.
- A caption stays in front of the text.
- Silence sends nothing.
- With `/po` on too (`TG_POLISH=on`) nothing is sent yet: the text is polished and shown with
  ✅ Send, ↩️ Original (as heard), ✖️ Cancel and 📋 Copy, and you choose.
- A file over 20 MB (more than a bot may download), or a stopped engine, is said in the chat, and
  Claude gets the attachment.

## What it needs
- **Telegram set up** for the project (`devbox tg setup`) and its daemon container running
  (`TG_DAEMON` not `off`).
- **A GPU is optional.** With one, Whisper is `distil-large-v3` and takes about 2.3 GB of VRAM while
  loaded; it is freed after an idle hour. When no GPU has room it runs on the CPU and the text comes
  slower (`⚠️ … ran on the CPU` before it). A machine without a GPU gets the smaller `small.en`.
- **huggingface.co reachable from the host** for the first download; each file's SHA-256 is checked.
- With `TG_POLISH=on` and neither `TG_POLISH_MODELS` nor `TG_POLISH_URL`, devbox downloads a `/po`
  model for this machine's GPU as well (2.5 to 14.4 GB).

## More
- Not working: [FAQ](faq.md) (*A voice message reaches Claude as an attachment*).
- How it is built, the models per GPU size and the VRAM they take:
  [telegram/README.md](../telegram/README.md#voice-messages-as-text-tg_voice).
